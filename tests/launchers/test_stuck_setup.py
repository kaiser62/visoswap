"""A Colab setup that stops making progress must be visible and recoverable from the dashboard.

Live incident: the dependency step printed nothing for ~27 minutes, Cancel had no process to kill, Stop was
greyed out because the card said "down", and the only way out (restarting the container) left the GPU billing.
"""
import io
import os
import signal
import time
from contextlib import redirect_stdout

import pytest

from .test_launchers import C, CL, L, SESS, _colab, _webui, _wait, vs_remote  # noqa: E402


def _dash(c, H, refresh=0, tries=100):
    for _ in range(tries):
        d = c.get(f"/api/dashboard?refresh={refresh}", headers=H).json()
        if not d["pending"]:
            return d
        time.sleep(0.1)
    raise AssertionError("dashboard stayed pending")


def _until(fn, tries=100):
    for _ in range(tries):
        v = fn()
        if v:
            return v
        time.sleep(0.1)
    raise AssertionError("condition never became true")


def _alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


# ---------------------------------------------------------------- launcher: dependency step
def _render(script, **extra):
    cfg = dict(repo_dir="/r", token_file="/t", ref="m", repo_url="u", subset="default", restart=False, profile=None,
               concurrency=None, wait=1, which=[], lines=1, poll=1, start=True, kill=False)
    cfg.update(extra)
    return vs_remote.render(script, **cfg)


def test_deps_runs_as_a_detached_vm_job_with_a_readable_log():
    src = _render(vs_remote.DEPS)
    compile(src, "DEPS", "exec")
    for needle in ("start_new_session=True", "/content/deps.log", "VS_PENDING deps", "DEPS_OK", "DEPS_FAIL"):
        assert needle in src, needle
    head = src[:src.index("# --- job control")]
    ns = {}
    exec(head, ns)
    compile(ns["JOB_CODE"], "deps_job", "exec")
    assert '"-q"' not in ns["JOB_CODE"]          # quiet pip is why a slow install looked like a dead one


def _script(co, monkeypatch, replies):
    """co.remote returns the next reply each time; records (name, cfg)."""
    seen, it = [], iter(replies)

    def remote(name, script, timeout, **cfg):
        seen.append((name, cfg, timeout))
        r = next(it)
        co.sleep(30)
        return r
    monkeypatch.setattr(co, "remote", remote)
    return seen


def test_deps_polls_and_reports_progress_until_done(tmp_path, monkeypatch, capsys):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=SESS)
    seen = _script(co, monkeypatch, ["VS_PENDING deps 2 Collecting kornia", "VS_PENDING deps 5 Downloading onnxruntime_gpu", "VS_OK deps"])
    co.deps()
    assert [cfg["start"] for _, cfg, _ in seen] == [True, False, False]   # started once, then only watched
    assert all(t <= 200 for _, _, t in seen)                              # short execs, never one 30-minute call
    out = capsys.readouterr().out
    assert "Downloading onnxruntime_gpu" in out and "deps:" in out


def test_deps_that_stops_printing_fails_early_and_kills_the_vm_job(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=SESS)
    seen = _script(co, monkeypatch, ["VS_PENDING deps 100 pip", "VS_PENDING deps 700 pip", "VS_FAIL deps killed"])
    with pytest.raises(C.LaunchError, match="no output for 11 min"):
        co.deps()
    assert seen[-1][1]["kill"] is True


def test_deps_has_an_overall_deadline(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=SESS)
    _script(co, monkeypatch, ["VS_PENDING deps 1 pip"] * 500)
    with pytest.raises(C.LaunchError, match="still running after"):
        co.deps()
    assert clk.t < 50 * 60


def test_deps_survives_a_few_dropped_execs_and_still_starts_the_job(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=SESS)
    seen = _script(co, monkeypatch, ["[colab] Connection was lost.", "VS_PENDING deps 1 pip", "[colab] Connection was lost.", "VS_OK deps"])
    co.deps()
    assert [cfg["start"] for _, cfg, _ in seen] == [True, True, False, False]


def test_losing_the_runtime_ends_the_poll_with_a_clear_error(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=SESS)
    _script(co, monkeypatch, ["[colab] Connection was lost."] * 10)
    with pytest.raises(C.LaunchError, match="lost contact"):
        co.deps()


def test_models_poll_survives_a_dropped_exec(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=SESS)
    _script(co, monkeypatch, ["VS_PENDING models 10%", "[colab] Connection was lost.", "VS_OK models"])
    co.models()


def test_a_blocking_step_prints_a_heartbeat(tmp_path, monkeypatch, capsys):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=SESS)
    co.heartbeat_s = 0.05

    def slow(name, script, timeout, **cfg):
        time.sleep(0.18)
        return "VS_OK repo"
    monkeypatch.setattr(co, "remote", slow)
    co.step("repo", vs_remote.REPO_STEP, 900)
    assert capsys.readouterr().out.count("repo: still waiting for the VM") >= 2


def test_refused_assignment_is_explained(tmp_path, monkeypatch, capsys):
    co, clk, d = _colab(tmp_path, monkeypatch)
    monkeypatch.setenv("FAKE_NEW_PRECONDITION", "1")
    with pytest.raises(C.LaunchError, match="no L4 became available"):
        co.ensure_session(40)
    out = capsys.readouterr().out
    assert "too many active sessions" in out and "TooManyAssignmentsError:" not in out


def test_a_failure_after_the_session_exists_says_the_gpu_is_still_billing(tmp_path, monkeypatch):
    note = CL.billing_note(CL.LaunchError("remote step 'deps' failed", "re-run"), session="l4")
    assert "l4" in note and "compute units" in note and "Stop" in note and note.startswith("re-run")
    assert CL.billing_note(CL.LaunchError("no L4", "retry"), session=None) == "retry"


def test_deps_log_is_a_remote_log_source():
    sys_path_webui = str(L / "webui")
    import sys
    sys.path.insert(0, sys_path_webui)
    import argspec
    assert "deps" in argspec.LOG_SOURCES["colab"]
    assert CL.build_parser().parse_args(["--logs", "deps"]).logs == "deps"


# ---------------------------------------------------------------- dashboard
def test_a_session_without_a_backend_is_stranded_not_down():
    import sys
    sys.path.insert(0, str(L / "webui"))
    import dashboard as D
    card = D.compose_target("colab", {"ok": True, "state": "SESSION_ONLY", "healthy": False, "settings": {}}, None, {}, None, 1e6)
    assert card["state"] == "stranded" and "stranded" in D.STATES and "compute units" in D.STATE_HELP["stranded"]
    assert any("Stop" in w for w in card["warnings"])
    retrying = D.compose_target("colab", {"ok": True, "state": "SESSION_ONLY", "settings": {}}, None, {}, "start", 1e6)
    assert retrying["state"] == "starting" and retrying["warnings"] == []      # no "press Start" while it is starting


def test_cancel_kills_a_silent_start_job_and_its_children(tmp_path, monkeypatch):
    monkeypatch.setenv("FAKE_HANG", "1")
    A, c, H = _webui(tmp_path, monkeypatch)
    jid = c.post("/api/targets/colab/start", headers=H, json={}).json()["job"]
    pidfile = tmp_path / "fake_child_colab.pid"
    child = int(_until(lambda: pidfile.exists() and pidfile.read_text()))
    assert _alive(child)
    try:
        assert c.post(f"/api/jobs/{jid}/cancel", headers=H).status_code == 200
        j = _wait(c, H, jid, ("done", "failed"))
        assert j["state"] == "failed" and j["result"]["error"] == "cancelled"
        _until(lambda: not _alive(child))                 # the `colab exec` stand-in must not survive
        _until(lambda: A.state().busy == {})              # Stop can run now
    finally:
        if _alive(child):
            os.kill(child, signal.SIGKILL)


def test_a_silent_launcher_is_ended_by_the_job_timeout(tmp_path, monkeypatch):
    monkeypatch.setenv("FAKE_HANG", "1")
    A, c, H = _webui(tmp_path, monkeypatch)
    t0 = time.time()
    res = A.run_launcher("colab", "start", {}, timeout=1.5)
    assert res == {"ok": False, "error": "timed out"} and time.time() - t0 < 20


def test_dashboard_shows_the_running_job_so_any_client_can_attach(tmp_path, monkeypatch):
    monkeypatch.setenv("FAKE_HANG", "1")
    A, c, H = _webui(tmp_path, monkeypatch)
    jid = c.post("/api/targets/colab/start", headers=H, json={}).json()["job"]
    try:
        job = _until(lambda: (lambda j: j if j and j["last_line"] else None)(c.get("/api/dashboard", headers=H).json()["targets"]["colab"].get("job")))
        assert job["id"] == jid and job["action"] == "start" and job["state"] == "running"
        assert job["elapsed_s"] >= 0 and job["quiet_s"] >= 0 and job["stalled"] is False
        assert job["step"] == "Provision: waiting (fake hang)" and "eyJ" not in job["last_line"]
        A.state().jobs[jid]["last_at"] -= 600
        job = c.get("/api/dashboard", headers=H).json()["targets"]["colab"]["job"]
        assert job["stalled"] is True and job["quiet_s"] >= 600
    finally:
        c.post(f"/api/jobs/{jid}/cancel", headers=H)
        _wait(c, H, jid, ("done", "failed"))
    assert _dash(c, H)["targets"]["colab"]["job"] is None


def test_a_job_cut_off_by_a_dashboard_restart_is_reported(tmp_path, monkeypatch):
    monkeypatch.setenv("FAKE_HANG", "1")
    A, c, H = _webui(tmp_path, monkeypatch)
    jid = c.post("/api/targets/colab/start", headers=H, json={}).json()["job"]
    _until(lambda: (tmp_path / "fake_child_colab.pid").exists())
    old = A.state()
    assert old.store.get("colab")["active_job"]["action"] == "start"
    monkeypatch.delenv("FAKE_HANG")
    monkeypatch.setenv("FAKE_FORCE_STATE", "session_only")
    A2, c2, H2 = _webui(tmp_path, monkeypatch)             # the restarted container: same files, empty memory
    try:
        card = _dash(c2, H2)["targets"]["colab"]
        assert card["state"] == "stranded"
        assert card["incident"]["kind"] == "interrupted" and card["incident"]["action"] == "start"
        assert "restarted" in card["incident"]["message"]
        assert "active_job" not in A2.state().store.get("colab")
        lines = c2.get("/api/logs/colab/job", headers=H2).json()["lines"]
        assert any(l.startswith("INTERRUPTED") for l in lines)
        # a successful Stop closes the incident
        assert _wait(c2, H2, c2.post("/api/targets/colab/stop", headers=H2, json={"confirm": True}).json()["job"], ("done", "failed"))["state"] == "done"
        assert A2.state().store.get("colab").get("incident") is None
    finally:
        old.jobs[jid]["cancelled"] = True
        A._kill(old.jobs[jid].get("proc"))


def test_a_failed_launch_stays_on_the_card_until_something_succeeds(tmp_path, monkeypatch):
    monkeypatch.setenv("FAKE_LAUNCH_FAIL", "1")
    A, c, H = _webui(tmp_path, monkeypatch)
    jid = c.post("/api/targets/colab/start", headers=H, json={}).json()["job"]
    _wait(c, H, jid, ("failed",))
    inc = _until(lambda: _dash(c, H, refresh=1)["targets"]["colab"]["incident"])
    assert inc["kind"] == "failed" and "fake launch failure" in inc["message"] and inc["at"] > 0
    monkeypatch.delenv("FAKE_LAUNCH_FAIL")
    _wait(c, H, c.post("/api/targets/colab/start", headers=H, json={}).json()["job"], ("done",))
    assert _dash(c, H, refresh=1)["targets"]["colab"]["incident"] is None


def test_both_web_shells_handle_a_stuck_setup():
    for name in ("app.js", "mobile.js"):
        js = (L / "webui" / "static" / name).read_text()
        for needle in ("stranded", "incident", "quiet_s", "attachRunningJob", '"deps"', "Release GPU"):
            assert needle in js, (name, needle)
        assert ".innerHTML" not in js, name
    for name in ("app.css", "mobile.css"):
        assert ".s-stranded" in (L / "webui" / "static" / name).read_text(), name
