"""A `colab sessions` that failed must never read as "no sessions" (Part 1).

A listing that crashed, timed out or answered garbage used to parse as `[]`: `launch` then asked for a second
GPU, `--status` said NO_SESSION and `--down` said there was nothing to stop, while a GPU billed.
"""
import json
import os
import subprocess
import sys
import time
from pathlib import Path
import pytest

L = Path(__file__).resolve().parents[2] / "tools" / "launchers"
sys.path.insert(0, str(L))
import vs_common as C, colab_launch as CL, vs_remote  # noqa: E402

FAKES = Path(__file__).parent / "fakes"
ROW = "[t4] gpu-t4-fake | Hardware: T4 | Shape: Standard | Variant: GPU\n"
ARGS = ["--yes", "--no-clipboard"]


class Clock:
    t = 0.0
    def __call__(self): return self.t
    def sleep(self, s): self.t += s


def calls(d):
    p = d / "calls.log"
    return p.read_text().splitlines() if p.exists() else []


def _colab(tmp_path, monkeypatch, sessions="", **env):
    monkeypatch.setenv("FAKE_DIR", str(tmp_path))
    if sessions:
        (tmp_path / "sessions.txt").write_text(sessions)
    for k, v in env.items():
        monkeypatch.setenv(k, v)
    rep = C.Reporter()
    run = C.Runner(rep)
    clk = Clock()
    co = CL.Colab({"COLAB_BIN": str(FAKES / "fake_colab.py")}, rep, run, sleep=clk.sleep, clock=clk,
                  health=lambda u: True)
    return co, clk, tmp_path


# ---------- what counts as a listing
@pytest.mark.parametrize("rc,out,ok", [
    (0, ROW, True),
    (0, "[colab] No active sessions found on server.", True),
    (0, "[colab] No active sessions found on server.\n[colab] Pruned 1 stale local session(s).", True),
    (1, "Error: failed to reach the Colab server", False),          # a crash is not "no sessions"
    (0, "Traceback (most recent call last):\nRuntimeError: x", False),
    (0, "", False),
    (124, "", False),                                               # a timeout
])
def test_listing_valid(rc, out, ok):
    assert CL.listing_valid(rc, out) is ok


# ---------- sessions() retries, then raises
def test_a_failed_listing_is_retried_then_raises(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW, FAKE_SESSIONS_FAIL="exit1")
    with pytest.raises(C.LaunchError, match="could not list Colab sessions"):
        co.sessions()
    assert sum(1 for c in calls(d) if c.startswith("sessions")) == CL.LISTING_TRIES
    assert clk.t >= CL.LISTING_GAP_S * (CL.LISTING_TRIES - 1)        # 5 s apart
    assert not any(c.startswith("new") for c in calls(d))


def test_garbage_with_exit_0_is_not_an_empty_listing(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, FAKE_SESSIONS_FAIL="garbage")
    with pytest.raises(C.LaunchError, match="could not list Colab sessions"):
        co.sessions()
    assert sum(1 for c in calls(d) if c.startswith("sessions")) == CL.LISTING_TRIES


def test_one_bad_listing_then_a_good_one_succeeds(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW, FAKE_SESSIONS_FAIL="exit1", FAKE_SESSIONS_FAIL_TIMES="1")
    assert co.sessions() == [{"name": "t4", "id": "gpu-t4-fake", "hardware": "T4"}]
    assert sum(1 for c in calls(d) if c.startswith("sessions")) == 2
    assert clk.t == CL.LISTING_GAP_S


def test_a_logged_out_cli_keeps_its_own_error(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch)
    (tmp_path / "sessions.txt").write_text("")
    monkeypatch.setattr(co, "c", lambda *a, **k: (_ for _ in ()).throw(
        C.LaunchError("Colab CLI is not logged in", "log in")))
    with pytest.raises(C.LaunchError, match="not logged in"):
        co.sessions()


# ---------- launch never asks for a GPU on an unknown list
def test_launch_never_requests_a_gpu_on_a_bad_listing(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, FAKE_SESSIONS_FAIL="exit1")
    monkeypatch.setenv("VISOSWAP_HOME", str(tmp_path / "home"))
    args = CL.build_parser().parse_args(ARGS)
    with pytest.raises(C.LaunchError, match="could not list Colab sessions"):
        CL.launch(args, {"VISOSWAP_HOSTNAME": "h.example.org", "CF_TUNNEL_TOKEN": "tok"}, co.rep, co.run, co,
                  home=tmp_path / "home")
    assert not any(c.startswith(("new", "exec", "upload", "stop")) for c in calls(d))


# ---------- an unknown list is never reported as "no session"
def test_status_does_not_report_no_session(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, FAKE_SESSIONS_FAIL="exit1")
    args = CL.build_parser().parse_args(["--status"])
    with pytest.raises(C.LaunchError, match="could not list Colab sessions"):
        CL.status(args, {}, co.rep, co.run, co)


def test_down_does_not_claim_there_is_nothing_to_stop(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, FAKE_SESSIONS_FAIL="garbage")
    args = CL.build_parser().parse_args(["--down"] + ARGS)
    with pytest.raises(C.LaunchError, match="could not list Colab sessions"):
        CL.down(args, {}, co.rep, co.run, co)
    assert not any(c.startswith("stop") for c in calls(d))


def test_restart_and_logs_surface_the_error_too(tmp_path, monkeypatch):
    for fn in (CL.restart, CL.logs):
        co, clk, d = _colab(tmp_path, monkeypatch, FAKE_SESSIONS_FAIL="exit1")
        args = CL.build_parser().parse_args([])
        with pytest.raises(C.LaunchError, match="could not list Colab sessions"):
            fn(args, {}, co.rep, co.run, co) if fn is CL.restart else fn(args, co)
        assert not any(c.startswith(("new", "exec", "upload", "stop")) for c in calls(d))


# ---------- the wait loop keeps waiting, it does not end
def test_the_loop_waits_through_unknown_listings_and_never_repeats_new(tmp_path, monkeypatch):
    """After a `new`, an unreadable list is not "assigned" and is not a reason for a second `new`."""
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    # empty, empty (so `new` runs), then two unreadable lists, then our own row: one `new`, two waits.
    seq = [[], [], None, None, [{"name": "l4", "id": "gpu-l4-fake", "hardware": "L4"}]]

    def sessions():
        nxt = seq.pop(0)
        if nxt is None:
            raise CL.SessionListingError(CL.LISTING_UNKNOWN + "network reset", CL.LISTING_NEXT)
        return nxt
    co.sessions = sessions
    assert co.ensure_session(300) == "l4"
    assert sum(1 for c in calls(d) if c.startswith("new")) == 1     # exactly one GPU request
    assert clk.t >= 2 * CL.RETRY_INTERVAL_S                        # it waited rather than ending


def test_the_max_wait_still_applies_to_an_unknown_listing(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)

    def sessions():
        raise CL.SessionListingError(CL.LISTING_UNKNOWN + "network reset", CL.LISTING_NEXT)
    co.sessions = sessions
    with pytest.raises(C.LaunchError):
        co.ensure_session(0)                                       # max_wait 0: give up, with the limit's message
    assert not any(c.startswith("new") for c in calls(d))


# =========== Part 2: a session another machine started (the `?` row)
ORPHAN = "[?] gpu-l4-other | Hardware: L4 | Shape: Standard | Variant: GPU\n"
ORPHAN_TWO = ORPHAN + "[?] gpu-t4-other | Hardware: T4 | Shape: Standard | Variant: GPU\n"


@pytest.mark.parametrize("sessions,wanted,action", [
    ([], "t4", "create"),
    ([{"name": "t4", "id": "e1", "hardware": "T4"}], "t4", "reuse"),               # the wanted name wins
    ([{"name": "t4", "id": "e1", "hardware": "T4"}], "other", "reuse"),            # adopt the only one
    ([{"name": "?", "id": "e1", "hardware": "L4"}], "t4", "adopt"),                # claimable, so claim it
    ([{"name": "?", "id": "e1", "hardware": "L4"}], "?", "adopt"),                 # `?` is never used as a name
    ([{"name": "?", "id": "e1", "hardware": "L4"}, {"name": "?", "id": "e2", "hardware": "T4"}], "t4", "adopt"),
    ([{"name": "?", "id": "e1", "hardware": "L4"}, {"name": "t4", "id": "e2", "hardware": "T4"}], "zzz", "abort"),
    ([{"name": "a", "id": "e1", "hardware": "L4"}, {"name": "b", "id": "e2", "hardware": "T4"}], "zzz", "abort"),
])
def test_choose_session_cases(sessions, wanted, action):
    assert CL.choose_session(sessions, wanted)["action"] == action


def test_choose_session_reports_hardware_and_endpoint():
    d = CL.choose_session(CL.parse_sessions(ORPHAN), "t4")
    assert d["action"] == "adopt" and d["hardware"] == "L4" and d["endpoint"] == "gpu-l4-other"
    assert d["session"] == "t4"        # the wanted name; the `?` row is claimed by endpoint, not by name


STUB = FAKES / "stub_colab_cli"


def _adoptable(tmp_path, monkeypatch, sessions=ORPHAN, endpoint="gpu-l4-other"):
    """An orphan row plus the stub colab_cli that adoption writes into (see tests/fakes/stub_colab_cli)."""
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=sessions)
    monkeypatch.setenv("PYTHONPATH", str(STUB))
    for k, v in (("VISOSWAP_HOME", tmp_path / "home"),):
        monkeypatch.setenv(k, str(v))
    (tmp_path / "assignments.json").write_text(json.dumps([{"endpoint": endpoint, "accelerator": "L4"}]))
    return co, clk, d


def test_a_dropped_exec_is_retried_not_failed(tmp_path, monkeypatch):
    """`colab exec` drops with "Connection was lost" mid-step; the step is idempotent, so run it again.

    Before this, one dropped exec returned no marker and failed the whole launch -- observed live as
    "repo: still waiting for the VM" for six minutes and then a failed job.
    """
    co, clk, d = _colab(tmp_path, monkeypatch, sessions="[l4] gpu-l4-fake | Hardware: L4 | Shape: Standard | Variant: GPU\n")
    monkeypatch.setenv("FAKE_EXEC_DROP", "2")            # two losses, then the step answers
    out = co.step("repo", "VS_OK repo", 60)
    assert "VS_OK repo" in out
    got = [c for c in calls(d) if c.startswith("exec")]
    assert len(got) == 3, got                            # two dropped + one real


def test_a_step_that_never_answers_gives_up_as_lost_contact(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions="[l4] gpu-l4-fake | Hardware: L4 | Shape: Standard | Variant: GPU\n")
    monkeypatch.setenv("FAKE_EXEC_DROP", "99")           # every exec drops
    co.sleep = clk.sleep
    with pytest.raises(C.LaunchError) as e:
        co.step("repo", "VS_OK repo", 60)
    assert "lost contact" in str(e.value).lower()


def test_a_real_step_failure_is_not_retried_as_a_drop(tmp_path, monkeypatch):
    """A genuine VS_FAIL is not a transport problem: retrying it just burns time."""
    co, clk, d = _colab(tmp_path, monkeypatch, sessions="[l4] gpu-l4-fake | Hardware: L4 | Shape: Standard | Variant: GPU\n")
    monkeypatch.setenv("FAKE_EXEC_FAIL", "repo")
    with pytest.raises(C.LaunchError):
        co.step("repo", "VS_OK repo", 60)
    got = [c for c in calls(d) if c.startswith("exec")]
    assert len(got) == 1, got          # a VS_FAIL is final: no retry


def test_a_hung_exec_is_capped_so_it_becomes_a_retry(tmp_path, monkeypatch):
    """A wedged exec returns nothing at all; the wall cap must cut it so the step can retry.

    Live: the repo step sat in futex_wait for 10+ minutes after its git fetch went silent, and because the
    call never returned the retry loop above could never fire. Asserted on the timeout handed to the
    subprocess, so the test does not have to wait for it.
    """
    co, clk, d = _colab(tmp_path, monkeypatch, sessions="[l4] gpu-l4-fake | Hardware: L4 | Shape: Standard | Variant: GPU\n")
    monkeypatch.setattr(CL, "EXEC_WALL_S", 3)
    seen = []

    def hang(*args, **kw):
        seen.append(kw.get("timeout"))
        return C.Result(124, "[timed out]")          # exactly what Runner.run gives back

    co.c = hang
    co.sleep = clk.sleep
    with pytest.raises(CL.LaunchError):
        co.step("repo", "VS_OK repo", 900)
    assert seen, "no exec ran"
    # 900 is the step's budget; the wall cap must cut far below it, plus the 60s slack
    assert all(t is not None and t <= 63 for t in seen), seen
    assert len(seen) >= 2, "a capped exec is a drop: it must be retried, not failed outright"


def test_a_503_says_capacity_and_a_412_says_refused(tmp_path, monkeypatch, capsys):
    """Both print the CLI's same generic line; the launcher must not report capacity as a refusal."""
    co, clk, d = _colab(tmp_path, monkeypatch, sessions="")
    monkeypatch.setenv("FAKE_NEW_FAIL", "1")                 # 503 Service Unavailable
    with pytest.raises(C.LaunchError):
        co.ensure_session(30)
    out = capsys.readouterr().out
    attempts = [l for l in out.splitlines() if "attempt" in l and "next try" not in l]
    assert attempts, out
    assert all("no capacity" in l for l in attempts), attempts
    assert not any("refused" in l.lower() for l in attempts), attempts


def test_the_cli_does_not_retry_inside_one_new(tmp_path, monkeypatch):
    """One attempt per `colab new`: the launcher's loop owns the cadence and can adopt between tries.

    The CLI defaults to 3 internal retries backing off 10s -> 40s, so one call can block for over a
    minute while the outer loop learns nothing, and a GPU that appears mid-wait goes unnoticed.
    """
    co, clk, d = _colab(tmp_path, monkeypatch, sessions="")
    seen = []
    real = co.run.run

    def spy(argv, **kw):
        seen.append((list(argv)[1:2], kw.get("env")))
        return real(argv, **kw)
    co.run.run = spy
    monkeypatch.setenv("FAKE_NEW_FAIL", "1")
    with pytest.raises(C.LaunchError):
        co.ensure_session(20)
    news = [env for arg, env in seen if arg == ["new"]]
    assert news, "no `colab new` ran"
    for env in news:
        assert env == {"COLAB_CLI_ASSIGN_RETRIES": "0", "COLAB_CLI_RETRY_BACKOFF": "0"}
    # and the knobs do not leak into read-only calls
    assert all(env is None for arg, env in seen if arg == ["sessions"])


def _adopted(d):
    return (d / "adopt_store.json").exists() and json.loads((d / "adopt_store.json").read_text())


def _orphan_calls(d):
    """Nothing that would touch the session may have run: no exec, new, upload or stop."""
    return [c for c in calls(d) if c.startswith(("exec", "new", "upload", "stop"))]


def test_launch_on_an_orphan_adopts_it_instead_of_refusing(tmp_path, monkeypatch):
    """The GPU is already billing: claim it. Refusing left the user with an unusable, paid-for session."""
    co, clk, d = _adoptable(tmp_path, monkeypatch)
    args = CL.build_parser().parse_args(ARGS)
    try:
        CL.launch(args, {"VISOSWAP_HOSTNAME": "h.example.org", "CF_TUNNEL_TOKEN": "tok"}, co.rep, co.run, co,
                  home=tmp_path / "home")
    except C.LaunchError:
        pass          # later stages need a real VM; the adoption has already happened by here
    assert _adopted(d), "the orphan was not written into the CLI store"
    assert co.session == "l4"
    assert not any(c.startswith("new") for c in calls(d))     # claimed, never re-requested


def test_restart_on_an_orphan_adopts_first(tmp_path, monkeypatch):
    co, clk, d = _adoptable(tmp_path, monkeypatch)
    try:
        CL.restart(CL.build_parser().parse_args([]), {}, co.rep, co.run, co)
    except C.LaunchError:
        pass
    assert _adopted(d) and co.session == "l4"


def test_logs_on_an_orphan_adopts_first(tmp_path, monkeypatch):
    co, clk, d = _adoptable(tmp_path, monkeypatch)
    try:
        CL.logs(CL.build_parser().parse_args([]), co)
    except C.LaunchError:
        pass
    assert _adopted(d)


def test_ensure_session_adopts_an_orphan_instead_of_assigning(tmp_path, monkeypatch):
    co, clk, d = _adoptable(tmp_path, monkeypatch)
    assert co.ensure_session(60) == "l4"          # the default GPU's name; the `?` row was claimed by endpoint
    assert _adopted(d)
    assert not any(c.startswith("new") for c in calls(d))


def test_an_orphan_appearing_after_new_is_adopted_not_requested_again(tmp_path, monkeypatch):
    co, clk, d = _adoptable(tmp_path, monkeypatch, sessions="")
    monkeypatch.setenv("FAKE_NEW_AUTOCREATE", "1")     # the `new` below "succeeds", leaving no local record
    seq = [[], [], [{"name": "?", "id": "gpu-l4-other", "hardware": "L4"}]]

    def sessions():
        return seq.pop(0) if seq else [{"name": "?", "id": "gpu-l4-other", "hardware": "L4"}]
    co.sessions = sessions
    assert co.ensure_session(300) == "l4"
    assert _adopted(d)
    assert sum(1 for c in calls(d) if c.startswith("new")) == 1     # exactly one request, never a second GPU


@pytest.mark.parametrize("healthy,state", [(True, "RUNNING"), (False, "SESSION_ONLY")])
def test_status_on_an_orphan_uses_the_public_url_only(tmp_path, monkeypatch, healthy, state):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    co.health = lambda u: healthy
    res = CL.status(CL.build_parser().parse_args(["--status"]),
                    {"VISOSWAP_HOSTNAME": "h.example.org"}, co.rep, co.run, co)
    assert res["state"] == state and res["healthy"] is healthy
    assert res["orphan"] is True and res["session"] is None
    assert "nothing tracks it" in res["summary"] or "untracked" in res["summary"].lower()
    assert res["adoptable"] is True
    assert res["url"] == "https://h.example.org"
    assert _orphan_calls(d) == []                                   # no exec
    assert not (d / "adopt_store.json").exists()                    # and no store write: --status stays read-only


def test_down_on_an_orphan_adopts_then_stops_it(tmp_path, monkeypatch):
    """The whole point of adoption: an untracked GPU could never be stopped, so it billed forever."""
    co, clk, d = _adoptable(tmp_path, monkeypatch)
    res = CL.down(CL.build_parser().parse_args(["--down"] + ARGS), {}, co.rep, co.run, co)
    assert _adopted(d)                                      # claimed first
    assert any(c.startswith("stop") for c in calls(d))       # and then actually stopped
    assert res["ok"] is True and res["state"] == "NO_SESSION"


def test_down_on_an_orphan_whose_adoption_fails_still_says_it_bills(tmp_path, monkeypatch):
    """If the claim fails, nothing was stopped: say so, never report success."""
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    monkeypatch.setenv("PYTHONPATH", str(STUB))
    (tmp_path / "assignments.json").write_text("[]")          # the assignment vanished: adoption cannot work
    with pytest.raises(C.LaunchError, match="could not adopt"):
        CL.down(CL.build_parser().parse_args(["--down"] + ARGS), {}, co.rep, co.run, co)
    assert not any(c.startswith("stop") for c in calls(d))   # nothing was stopped, nothing claimed


def test_check_warns_about_an_orphan_without_blocking(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    res = CL.check(CL.build_parser().parse_args(["--check"]), {}, co.rep, co.run, co)
    warn = [c for c in res["checks"] if c["id"] == "colab.session"]
    assert warn and warn[0]["state"] == "warning" and warn[0]["blocking"] is False
    assert "nothing tracks it" in warn[0]["detail"].lower()  # not "started on another machine" any more
    assert _orphan_calls(d) == []
    assert not (d / "adopt_store.json").exists()            # --check must not write the CLI store


def test_the_dashboard_card_shows_the_orphan_as_a_warning(tmp_path, monkeypatch):
    """The card must not offer a Stop it cannot honour silently: the summary says who can."""
    sys.path.insert(0, str(L / "webui"))
    import dashboard as D
    res = {"ok": True, "state": "SESSION_ONLY", "healthy": False, "url": "https://h.example.org",
           "orphan": True, "orphan_endpoint": "gpu-l4-other", "adoptable": True, "session": None, "gpu": "L4",
           "summary": "a Colab L4 GPU is assigned but nothing tracks it; it bills while it exists"}
    card = D.compose_target("colab", res, None, {}, None, 0.0)
    assert card["state"] == "orphan"                         # its own state: billing and adoptable, never "down"
    assert card["orphan"] is True and card["adoptable"] is True
    assert any("nothing tracks it" in w for w in card["warnings"])


# =========== Part 3: Stop must be confirmed
def _down(tmp_path, monkeypatch, sessions=ROW, **env):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=sessions, **env)
    monkeypatch.setenv("VISOSWAP_HOME", str(tmp_path / "home"))
    args = CL.build_parser().parse_args(["--down"] + ARGS)
    return co, clk, d, args


def test_a_confirmed_stop_reports_stopped(tmp_path, monkeypatch):
    co, clk, d, args = _down(tmp_path, monkeypatch)
    res = CL.down(args, {}, co.rep, co.run, co)
    assert res["ok"] is True and res["state"] == "NO_SESSION"
    assert "stopped session" in res["summary"]
    assert [c for c in calls(d) if c.startswith("stop")] == ["stop -s t4"]
    assert sum(1 for c in calls(d) if c.startswith("sessions")) >= 2      # one to read the endpoint, one to confirm


def test_a_stop_that_did_nothing_is_not_reported_as_stopped(tmp_path, monkeypatch):
    co, clk, d, args = _down(tmp_path, monkeypatch, FAKE_STOP_KEEP="1")
    with pytest.raises(C.LaunchError, match="not confirmed"):
        CL.down(args, {}, co.rep, co.run, co)
    # one listing for the choice, one for the endpoint, then the three confirmation looks
    assert sum(1 for c in calls(d) if c.startswith("sessions")) == 2 + CL.STOP_CONFIRM_TRIES
    assert clk.t >= CL.STOP_CONFIRM_GAP_S * (CL.STOP_CONFIRM_TRIES - 1)


def test_a_listing_failure_after_stop_is_not_confirmation(tmp_path, monkeypatch):
    co, clk, d, args = _down(tmp_path, monkeypatch)
    seen = {"n": 0}

    def sessions():
        seen["n"] += 1
        if seen["n"] <= 2:                                                # the choice and the endpoint read
            return [{"name": "t4", "id": "gpu-t4-fake", "hardware": "T4"}]
        raise CL.SessionListingError(CL.LISTING_UNKNOWN + "network reset", CL.LISTING_NEXT)
    co.sessions = sessions
    with pytest.raises(C.LaunchError, match="not confirmed"):
        CL.down(args, {}, co.rep, co.run, co)


def test_a_dry_run_stop_does_not_confirm_anything(tmp_path, monkeypatch):
    co, clk, d, args = _down(tmp_path, monkeypatch)
    co.run = C.Runner(co.rep, dry_run=True)
    res = CL.down(args, {}, co.rep, co.run, co)
    assert res["state"] == "dry-run"
    assert not any(c.startswith("stop") for c in calls(d))


# =========== Part 4: the tunnel
def _render_start(**cfg):
    base = dict(repo_dir="/r", token_file="/t", ref="m", repo_url="u", subset="default", restart=False,
                restart_tunnel=False, profile=None, concurrency=None, wait=1, which=["uvicorn"], lines=5)
    base.update(cfg)
    return vs_remote.render(vs_remote.START, **base)


def test_start_compiles_and_carries_the_tunnel_rules():
    src = _render_start()
    compile(src, "START", "exec")
    assert "VS_FAIL start cloudflared download failed" in src
    assert "VS_FAIL start tunnel did not connect" in src
    assert "__TUNNEL__" not in src and "__MERGE__" not in src


# ---- download
def test_a_failed_download_fails_the_step_and_leaves_nothing_in_place():
    placed = []
    ok, why = vs_remote.install_cloudflared(lambda tmp: (22, "curl: (22) 404"), lambda t, d: placed.append(d) or True,
                                            lambda: True, "/tmp/dl", "/usr/local/bin/cloudflared", 3, lambda s: None)
    assert ok is False and "404" in why
    assert placed == []                                   # never moved into place
    assert vs_remote.install_cloudflared.__defaults__[0] == 3


def test_a_download_that_does_not_run_is_not_success():
    ok, why = vs_remote.install_cloudflared(lambda tmp: (0, ""), lambda t, d: True, lambda: False,
                                            "/tmp/dl", "/dest", 2, lambda s: None)
    assert ok is False and "version" in why


def test_a_download_that_works_is_moved_into_place():
    order = []
    ok, _ = vs_remote.install_cloudflared(lambda tmp: (0, ""), lambda t, d: order.append(("move", t, d)) or True,
                                          lambda: True, "/tmp/dl", "/dest", 3, lambda s: None)
    assert ok is True and order == [("move", "/tmp/dl", "/dest")]


def test_a_download_retries_then_succeeds():
    calls = []

    def dl(tmp):
        calls.append(tmp)
        return (7, "connection reset") if len(calls) < 3 else (0, "")
    ok, _ = vs_remote.install_cloudflared(dl, lambda t, d: True, lambda: True, "/tmp/dl", "/dest", 3, lambda s: None)
    assert ok is True and len(calls) == 3


# ---- readiness
@pytest.mark.parametrize("log,named,ready", [
    ("INF Registered tunnel connection connIndex=0", True, True),
    ("INF Starting tunnel", True, False),                     # alive but never connected
    ("INF Requesting new quick Tunnel on trycloudflare.com...\nINF | https://abc-def.trycloudflare.com |", False, True),
    ("INF Requesting new quick Tunnel", False, False),
    ("", True, False),
])
def test_tunnel_ready(log, named, ready):
    assert vs_remote.tunnel_ready(log, named) is ready


def test_the_failure_tail_is_five_redacted_lines():
    tok = "eyJhIjoiZmFrZWFjY291bnQiLCJ0IjoiZmFrZXR1bm5lbCJ9extra"
    log = "\n".join(f"line {i}" for i in range(9)) + f"\nerror: token {tok} rejected\nERR Failed to connect\n"
    tail = vs_remote.tunnel_tail(log)
    assert len(tail) == 5
    assert not any(tok in l for l in tail)
    assert "<redacted>" in "".join(tail)                       # the token-like run is gone


def test_the_rendered_start_only_restarts_the_tunnel_when_asked():
    """restart_tunnel=True with restart=False kills cloudflared only: uvicorn and the engine workers survive."""
    src = _render_start(restart=False, restart_tunnel=True)
    block = src[src.index("if restart_tunnel and not restart:"):src.index("if restart:")]
    code = [l for l in block.splitlines() if not l.strip().startswith("#")]   # comments may mention uvicorn
    assert 'pgrep("cloudflared tunnel")' in block
    assert not any("uvicorn" in l or "engine-worker" in l for l in code)
    plain = _render_start()
    assert "restart_tunnel and not restart" in plain          # the branch exists but CFG decides


# ---- the launcher side: exactly one tunnel-only restart
def test_an_unhealthy_public_url_restarts_only_the_tunnel_once(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW, FAKE_UVICORN="1")
    monkeypatch.setenv("VISOSWAP_HOME", str(tmp_path / "home"))
    calls_seen = {"n": 0}
    co.health = lambda u: calls_seen.__setitem__("n", calls_seen["n"] + 1) or calls_seen["n"] > 20
    monkeypatch.setattr(co, "probe", lambda attempts=3: {"gpu": "Tesla T4", "health": True, "tunnel": True,
                                                         "token_file": True, "repo": True, "sha": "abc", "models": 7})
    started = []
    monkeypatch.setattr(co, "step", lambda name, script, timeout, **cfg: started.append(cfg) or "VS_OK start")
    args = CL.build_parser().parse_args(ARGS)
    res = CL.launch(args, {"VISOSWAP_HOSTNAME": "h.example.org", "CF_TUNNEL_TOKEN": "tok"}, co.rep, co.run, co,
                    home=tmp_path / "home")
    assert res["ok"] is True
    restarts = [c for c in started if c.get("restart_tunnel")]
    assert len(restarts) == 1                                  # exactly one
    assert restarts[0]["restart"] is False                     # and never a full restart
    assert "concurrency" not in restarts[0] and "api_key_file" not in restarts[0]   # settings and key untouched


def test_a_quick_tunnel_is_never_restarted_this_way(tmp_path, monkeypatch):
    """A quick tunnel's URL is unknown until it starts, so the tunnel-only path must not be used for it."""
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    monkeypatch.setenv("VISOSWAP_HOME", str(tmp_path / "home"))
    co.health = lambda u: False
    monkeypatch.setattr(co, "probe", lambda attempts=3: {"gpu": "Tesla T4", "health": False, "tunnel": False,
                                                         "token_file": False, "repo": True, "sha": "abc", "models": 7})
    started = []
    monkeypatch.setattr(co, "step", lambda name, script, timeout, **cfg:
                        started.append(cfg) or "VS_QUICK_URL https://x.trycloudflare.com")
    args = CL.build_parser().parse_args(ARGS + ["--tunnel", "quick"])
    with pytest.raises(C.LaunchError, match="not reachable through the tunnel"):
        CL.launch(args, {"TUNNEL_MODE": "quick"}, co.rep, co.run, co, home=tmp_path / "home")
    assert not any(c.get("restart_tunnel") for c in started)


def test_the_tunnel_is_ready_on_the_first_try():
    started, stopped, printed = [], [], []
    ok = vs_remote.bring_up_tunnel(lambda: started.append(1), lambda: stopped.append(1), lambda: True,
                                   tail=lambda: ["x"], log=printed.append, sleep=lambda s: None,
                                   clock=lambda: 0.0)
    assert ok is True and len(started) == 1 and stopped == [] and printed == []


def test_a_tunnel_that_never_connected_is_restarted_once():
    started, stopped = [], []
    state = {"up": False}

    def ready():
        if len(started) >= 2:                       # the second start connects
            state["up"] = True
        return state["up"]
    t = {"now": 0.0}
    ok = vs_remote.bring_up_tunnel(lambda: started.append(1), lambda: stopped.append(1), ready,
                                   tail=lambda: ["tail"], log=lambda m: None,
                                   sleep=lambda s: t.__setitem__("now", t["now"] + s),
                                   clock=lambda: t["now"])
    assert ok is True and len(started) == 2 and len(stopped) == 1     # exactly one restart


def test_a_tunnel_that_never_connects_gives_up_with_the_tail():
    printed, t = [], {"now": 0.0}
    ok = vs_remote.bring_up_tunnel(lambda: None, lambda: None, lambda: False,
                                   tail=lambda: ["line a", "line b"], log=printed.append,
                                   sleep=lambda s: t.__setitem__("now", t["now"] + s),
                                   clock=lambda: t["now"])
    assert ok is False
    assert printed[-2:] == ["line a", "line b"]                      # the redacted tail, then the caller fails
    assert any("did not connect" in m for m in printed)


# =========== Part 5: the launch history
TOKEN = "eyJhIjoiZmFrZWFjY291bnQiLCJ0IjoiZmFrZXR1bm5lbCIsInMiOiJzZWNyZXQifQ"


def _hist(tmp_path):
    return tmp_path / "home" / "launch_history.jsonl"


def _lines(tmp_path):
    p = _hist(tmp_path)
    return [json.loads(l) for l in p.read_text().splitlines()] if p.is_file() else []


def test_a_successful_launch_records_one_line(tmp_path, monkeypatch):
    home = tmp_path / "home"
    monkeypatch.setenv("VISOSWAP_HOME", str(home))
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)

    def ok_launch(args, cfg, rep, run, co, fetch=None, home_=None):
        rep.step("Provision: Cloudflare tunnel")
        return {"ok": True, "state": "RUNNING", "url": "https://h.example.org"}
    monkeypatch.setattr(CL, "launch", ok_launch)
    monkeypatch.setattr(CL, "load_config", lambda t, **k: {})
    monkeypatch.setattr(CL, "make_reporter", lambda a, c: (co.rep, None)[0])
    assert CL.main(["--yes", "--no-clipboard", "--json"]) == 0
    rows = _lines(tmp_path)
    assert len(rows) == 1
    rec = rows[0]
    assert rec["action"] == "launch" and rec["ok"] is True and rec["gpu"] == "L4"
    assert isinstance(rec["s"], (int, float)) and rec["step"]
    assert "cat" not in rec                                        # a success has no failure category
    assert oct(_hist(tmp_path).stat().st_mode & 0o777) == "0o600"


def test_a_failed_launch_records_a_category_and_no_secrets(tmp_path, monkeypatch):
    home = tmp_path / "home"
    monkeypatch.setenv("VISOSWAP_HOME", str(home))
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)

    def bad_launch(args, cfg, rep, run, co, fetch=None, home_=None):
        rep.step("Provision: session")
        raise C.LaunchError("could not list Colab sessions: " + TOKEN, "check the network")
    monkeypatch.setattr(CL, "launch", bad_launch)
    monkeypatch.setattr(CL, "load_config", lambda t, **k: {})
    monkeypatch.setattr(CL, "make_reporter", lambda a, c: co.rep)
    assert CL.main(["--yes", "--no-clipboard", "--json"]) == 1
    rec = _lines(tmp_path)[0]
    assert rec["ok"] is False and rec["cat"] == "list"
    body = _hist(tmp_path).read_text()
    assert TOKEN not in body and "http" not in body and "example.org" not in body
    assert set(rec) <= {"at", "action", "gpu", "ok", "s", "step", "cat"}
    assert co.rep.result_data["ok"] is False                     # the launch result itself is unchanged


def test_a_dry_run_writes_no_history(tmp_path, monkeypatch):
    home = tmp_path / "home"
    monkeypatch.setenv("VISOSWAP_HOME", str(home))
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    monkeypatch.setattr(CL, "launch", lambda *a, **k: {"ok": True, "state": "dry-run"})
    monkeypatch.setattr(CL, "load_config", lambda t, **k: {})
    monkeypatch.setattr(CL, "make_reporter", lambda a, c: co.rep)
    assert CL.main(["--dry-run", "--json"]) == 0
    assert _lines(tmp_path) == []


def test_a_restart_is_recorded_as_a_restart(tmp_path, monkeypatch):
    home = tmp_path / "home"
    monkeypatch.setenv("VISOSWAP_HOME", str(home))
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    monkeypatch.setattr(CL, "restart", lambda args, cfg, rep, run, co: {"ok": True, "state": "RUNNING",
                                                                        "url": "https://h.example.org"})
    monkeypatch.setattr(CL, "load_config", lambda t, **k: {})
    monkeypatch.setattr(CL, "make_reporter", lambda a, c: co.rep)
    assert CL.main(["--restart", "--yes", "--no-clipboard", "--json"]) == 0
    assert _lines(tmp_path)[0]["action"] == "restart"


def test_down_is_not_recorded(tmp_path, monkeypatch):
    home = tmp_path / "home"
    monkeypatch.setenv("VISOSWAP_HOME", str(home))
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    monkeypatch.setattr(CL, "down", lambda args, cfg, rep, run, co: {"ok": True, "state": "NO_SESSION"})
    monkeypatch.setattr(CL, "load_config", lambda t, **k: {})
    monkeypatch.setattr(CL, "make_reporter", lambda a, c: co.rep)
    assert CL.main(["--down", "--yes", "--json"]) == 0
    assert _lines(tmp_path) == []


def test_an_unwritable_history_does_not_fail_the_launch(tmp_path, monkeypatch):
    home = tmp_path / "home"
    (home).mkdir()
    (home / "launch_history.jsonl").mkdir()          # a directory where the file should be: every write fails
    monkeypatch.setenv("VISOSWAP_HOME", str(home))
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    monkeypatch.setattr(CL, "launch", lambda *a, **k: {"ok": True, "state": "RUNNING", "url": "https://h.example.org"})
    monkeypatch.setattr(CL, "load_config", lambda t, **k: {})
    monkeypatch.setattr(CL, "make_reporter", lambda a, c: co.rep)
    assert CL.main(["--yes", "--no-clipboard", "--json"]) == 0    # the launch result is unchanged


def test_each_failure_gets_its_own_category():
    cases = [("could not list Colab sessions: x", "list"),
             ("a Colab L4 GPU is running, but this machine cannot control it", "orphan"),
             ("no L4 became available within 30 min", "assign"),
             ("could not query the Colab session: dropped", "probe"),
             ("remote step 'deps' failed: no completion marker", "deps"),
             ("remote step 'models' failed: x", "models"),
             ("remote step 'start' failed: tunnel did not connect", "start"),
             ("backend is up inside Colab but not reachable through the tunnel", "public_url"),
             ("something odd", "other")]
    for err, cat in cases:
        assert CL.history_category(err) == cat


def test_only_the_newest_two_hundred_lines_are_kept(tmp_path):
    home = tmp_path / "home"
    home.mkdir()
    for i in range(C.HISTORY_LIMIT + 20):
        C.append_history(C.history_record("launch", "L4", True, 1.0, "start"), home=home)
    rows = [json.loads(l) for l in (home / "launch_history.jsonl").read_text().splitlines()]
    assert len(rows) == C.HISTORY_LIMIT
    assert oct((home / "launch_history.jsonl").stat().st_mode & 0o777) == "0o600"


def test_the_dockerfile_pins_the_cli_versions():
    df = (L / "webui" / "Dockerfile").read_text()
    for pin in ("kaggle==2.2.5", "kagglesdk==0.1.38", "google-colab-cli==0.8.0", "keyrings.alt==5.0.2"):
        assert pin in df


# =========== the rendered START really runs (compile() cannot see a missing name)
RUN_START = r'''
import builtins, io, json, os, shutil, subprocess, sys, time, urllib.request
src, scenario = open(sys.argv[1]).read(), sys.argv[2]
named, connects = scenario.startswith("named"), not scenario.endswith("dead")
now = [0.0]
time.time = lambda: now[0]
time.sleep = lambda s: now.__setitem__(0, now[0] + s)
class R:
    def __init__(self, out=""): self.returncode, self.stdout, self.stderr = 0, out, ""
# uvicorn is already up; cloudflared is running only if the test says so, or once the script starts it
tunnel = [len(sys.argv) > 3 and sys.argv[3] == "running"]
def fake_run(cmd, *a, **k):
    if "pgrep" in cmd:
        return R("999999" if "uvicorn backend.main" in cmd else ("888888" if "cloudflared tunnel" in cmd and tunnel[0] else ""))
    if list(cmd[:1]) == ["kill"] and "888888" in cmd:
        tunnel[0] = False
    return R()
def fake_popen(cmd, *a, **k):
    print("POPEN " + " ".join(cmd))
    if cmd[0] == "cloudflared":
        tunnel[0] = True
subprocess.run, subprocess.Popen = fake_run, fake_popen
shutil.which = lambda n: "/usr/local/bin/" + n
urllib.request.urlopen = lambda *a, **k: io.BytesIO(b'{"status": "ok"}')
LOG = ("Registered tunnel connection https://abc-def.trycloudflare.com\n" if connects
       else "ERR retrying " + "A1b2" * 12 + "\n")
real_open, real_isfile = builtins.open, os.path.isfile
def fake_open(f, *a, **k):
    if str(f).startswith("/content"):
        return io.StringIO(LOG if str(f).endswith("tunnel.log") else "")
    return real_open(f, *a, **k)
builtins.open = fake_open
os.path.isfile = lambda p: named if str(p).endswith("cf_token") else (False if str(p).startswith(("/content", "/nonexistent")) else real_isfile(p))
os.chmod = lambda *a, **k: None
exec(compile(src, "START", "exec"), {"__name__": "__main__"})
'''


@pytest.mark.parametrize("scenario", ["named", "quick", "named-dead"])
@pytest.mark.parametrize("restart_tunnel", [False, True])
@pytest.mark.parametrize("before", ["none", "running"])
def test_the_rendered_start_script_runs(tmp_path, scenario, restart_tunnel, before):
    src = _render_start(restart=False, restart_tunnel=restart_tunnel, wait=1,
                        repo_dir="/nonexistent/repo", token_file="/nonexistent/cf_token")
    (tmp_path / "start.py").write_text(src)
    (tmp_path / "run.py").write_text(RUN_START)
    p = subprocess.run([sys.executable, str(tmp_path / "run.py"), str(tmp_path / "start.py"), scenario, before],
                       capture_output=True, text=True, timeout=60)
    assert "Traceback" not in p.stderr, p.stderr
    # one cloudflared at a time: a running one is kept unless a restart was asked for; a dead one is retried once
    kept = before == "running" and not restart_tunnel
    want = (0 if kept else 1) + (1 if scenario.endswith("dead") else 0)
    assert p.stdout.count("POPEN cloudflared") == want, p.stdout
    if scenario.endswith("dead"):
        assert "VS_FAIL start tunnel did not connect" in p.stdout and "VS_OK start" not in p.stdout
        assert "<redacted>" in p.stdout and "A1b2A1b2" not in p.stdout
    else:
        assert "VS_OK start" in p.stdout, p.stdout
        assert ("VS_QUICK_URL https://abc-def.trycloudflare.com" in p.stdout) == (scenario == "quick")


# =========== tunnel-only restart and the token
@pytest.mark.parametrize("token_on_vm,local,refresh,uploads,restarts", [
    (False, "tok", False, 1, 1),      # VM lost the token: upload, then restart
    (True, "tok", True, 1, 1),        # --refresh-token
    (True, None, False, 0, 1),        # the VM already has it
    (False, None, False, 0, 0),       # no token anywhere: restarting would bring up a quick tunnel
])
def test_tunnel_only_restart_and_the_token(tmp_path, monkeypatch, token_on_vm, local, refresh, uploads, restarts):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    seen = []
    monkeypatch.setattr(co, "upload_token", lambda token: seen.append("upload"))
    monkeypatch.setattr(co, "step", lambda name, script, timeout, **cfg: seen.append("restart") or "VS_OK start")
    cfg = {"CF_TUNNEL_TOKEN": local} if local else {}
    assert CL.restart_tunnel_only(co, co.rep, cfg, {"token_file": token_on_vm}, refresh) is bool(restarts)
    assert seen == ["upload"] * uploads + ["restart"] * restarts     # the upload comes first


# =========== history labels come from the stage, not from the last printed line
@pytest.mark.parametrize("stage,error,cat", [
    ("models", "the model download is still running after 55 min", "models"),
    ("upload", "could not upload the tunnel token: x", "start"),
    ("deps", "something new", "deps"),
    ("preflight", "something new", "other"),
])
def test_the_stage_labels_an_unrecognised_failure(tmp_path, monkeypatch, stage, error, cat):
    monkeypatch.setenv("VISOSWAP_HOME", str(tmp_path / "home"))
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)

    def bad(args, cfg, rep, run, co):
        rep.step("plan: deps, repo, models, start")
        co.stage = stage
        raise C.LaunchError(error)
    monkeypatch.setattr(CL, "launch", bad)
    monkeypatch.setattr(CL, "load_config", lambda t, **k: {})
    monkeypatch.setattr(CL, "make_reporter", lambda a, c: co.rep)
    monkeypatch.setattr(CL, "Colab", lambda *a: co)
    assert CL.main(["--yes", "--no-clipboard", "--json"]) == 1
    rec = _lines(tmp_path)[0]
    assert rec["cat"] == cat and rec["step"] == stage


@pytest.mark.parametrize("exc,cat", [(KeyboardInterrupt, "cancelled"), (ValueError, "other")])
def test_an_interrupt_is_cancelled_and_a_crash_is_not(tmp_path, monkeypatch, exc, cat):
    monkeypatch.setenv("VISOSWAP_HOME", str(tmp_path / "home"))
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)

    def bad(args, cfg, rep, run, co):
        co.stage = "repo"
        raise exc()
    monkeypatch.setattr(CL, "launch", bad)
    monkeypatch.setattr(CL, "load_config", lambda t, **k: {})
    monkeypatch.setattr(CL, "make_reporter", lambda a, c: co.rep)
    monkeypatch.setattr(CL, "Colab", lambda *a: co)
    if exc is KeyboardInterrupt:
        assert CL.main(["--yes", "--no-clipboard", "--json"]) == 130
    else:
        with pytest.raises(exc):
            CL.main(["--yes", "--no-clipboard", "--json"])
    assert _lines(tmp_path)[0]["cat"] == cat


# =========== the cloudflared download is bounded
def test_a_hanging_curl_is_killed_and_reported(tmp_path, monkeypatch):
    """A real process, not a stub: the call must come back, and curl must not be left running."""
    pidfile = tmp_path / "pid"
    curl = tmp_path / "curl"
    curl.write_text(f"#!/bin/sh\necho $$ > {pidfile}\nexec sleep 60\n")
    curl.chmod(0o755)
    monkeypatch.setenv("PATH", f"{tmp_path}{os.pathsep}{os.environ['PATH']}")
    real_run = subprocess.run
    monkeypatch.setattr(subprocess, "run", lambda cmd, **kw: real_run(cmd, **{**kw, "timeout": 1}))
    t0 = time.monotonic()
    rc, out = vs_remote.fetch_file("https://example.invalid/x", str(tmp_path / "dl"), 1)
    assert (rc, out) == (124, "download timed out") and time.monotonic() - t0 < 10
    with pytest.raises(ProcessLookupError):
        os.kill(int(pidfile.read_text()), 0)


def test_the_start_step_has_time_for_the_worst_case():
    worst_download = 3 * (90 + 15) + 2 * 5
    worst_tunnel = 2 * 120 + 16
    assert CL.START_TIMEOUT_S > worst_download + 240 + worst_tunnel + 60


def test_a_failed_start_shows_how_far_the_vm_got(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    seen = []
    monkeypatch.setattr(co.rep, "log", seen.append)
    monkeypatch.setattr(co, "remote", lambda name, script, timeout, **cfg:
                        "--- /content/start.log\n10:00:00 downloading cloudflared\nVS_OK logs" if name == "logs" else "[timed out]")
    with pytest.raises(C.LaunchError, match="remote step 'start' failed"):
        co.step("start", vs_remote.START, 1)
    assert "VM 10:00:00 downloading cloudflared" in seen


# =========== START as a polled job: a lost `colab exec` must not hang or repeat the start
FAKE_JOB = vs_remote.HEADER + '''
import sys, time
open(CFG["repo_dir"] + "/runs", "a").write("run\\n")
print("10:00:00 start script running", flush=True)
time.sleep(1)
print("VS_QUICK_URL https://abc-def.trycloudflare.com", flush=True)
print(CFG.get("profile") or "VS_OK start", flush=True)
'''


def _vm(tmp_path, monkeypatch, drops=()):
    """The real START_RUN script, run locally with /content moved to tmp. `drops` per call: "lost" never reaches the VM,
    "mute" runs but its reply is lost."""
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    logs, plan, calls_made = [], list(drops), []
    monkeypatch.setattr(co.rep, "log", logs.append)

    def remote(name, script, timeout, **cfg):
        if name == "logs":
            return "--- /content/start.log\nVS_OK logs"
        mode = plan.pop(0) if plan else "ok"
        calls_made.append(mode)
        if mode == "lost":
            return "[timed out]"
        src = vs_remote.render(script, **co._remote_cfg(cfg)).replace('"/content/', f'"{tmp_path}/')
        out = subprocess.run([sys.executable, "-c", src], capture_output=True, text=True, timeout=60).stdout
        return "[timed out]" if mode == "mute" else out
    monkeypatch.setattr(co, "remote", remote)
    monkeypatch.setattr(CL, "JOB_POLL_S", 3)
    return co, logs, calls_made


@pytest.mark.parametrize("drops", [(), ("lost",), ("mute",), ("lost", "mute", "lost")])
def test_a_lost_start_exec_is_polled_again_and_starts_one_job(tmp_path, monkeypatch, drops):
    co, logs, _ = _vm(tmp_path, monkeypatch, drops)
    out = co.step("start", FAKE_JOB, 600, repo_dir=str(tmp_path))
    assert out.splitlines()[-1] == "VS_OK start" and "VS_QUICK_URL https://abc-def.trycloudflare.com" in out
    assert (tmp_path / "runs").read_text() == "run\n"                      # one job, whatever got lost
    assert logs.count("start: the VM confirmed that startup began") == 1
    assert logs.count("10:00:00 start script running") == 1                # each job line is shown once


def test_a_second_start_step_runs_a_new_job(tmp_path, monkeypatch):
    co, logs, _ = _vm(tmp_path, monkeypatch)
    co.step("start", FAKE_JOB, 600, repo_dir=str(tmp_path))
    co.step("start", FAKE_JOB, 600, repo_dir=str(tmp_path))
    assert (tmp_path / "runs").read_text() == "run\nrun\n"


def test_a_failed_start_job_reports_its_reason(tmp_path, monkeypatch):
    co, logs, _ = _vm(tmp_path, monkeypatch)
    with pytest.raises(C.LaunchError, match="remote step 'start' failed: tunnel did not connect"):
        co.step("start", FAKE_JOB, 600, repo_dir=str(tmp_path), profile="VS_FAIL start tunnel did not connect")


def test_a_start_that_is_never_acknowledged_gives_up_early(tmp_path, monkeypatch):
    co, logs, made = _vm(tmp_path, monkeypatch, ["lost"] * 20)
    with pytest.raises(C.LaunchError, match="never confirmed that startup began") as e:
        co.step("start", FAKE_JOB, 600, repo_dir=str(tmp_path))
    assert len(made) == CL.POLL_DROPS and CL.history_category(str(e.value)) == "start"
    assert not (tmp_path / "runs").exists()
    assert CL.POLL_DROPS * (CL.JOB_EXEC_S + 60 + 10) < CL.START_TIMEOUT_S


@pytest.mark.parametrize("healthy,state", [(True, "RUNNING"), (False, "SESSION_ONLY")])
def test_status_with_a_silent_probe_trusts_the_public_url(tmp_path, monkeypatch, healthy, state):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)

    def silent(*a, **k):
        raise C.LaunchError("could not query the Colab session: [timed out]")
    monkeypatch.setattr(co, "probe", silent)
    monkeypatch.setattr(co, "health", lambda url: healthy)
    res = CL.status(None, {"VISOSWAP_HOSTNAME": "h.example.org"}, co.rep, co.run, co)
    assert (res["state"], res["healthy"], res["probe_failed"]) == (state, healthy, True)


@pytest.mark.parametrize("reply,ok", [("--- /content/start.log\nhello\nVS_OK logs", True), ("[timed out]", False)])
def test_logs_that_never_arrived_are_not_ok(tmp_path, monkeypatch, reply, ok):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    monkeypatch.setattr(co, "remote", lambda *a, **k: reply)
    res = CL.logs(type("A", (), {"logs": "start", "lines": 5, "json": True})(), co)
    assert res["ok"] is ok


# =========== deps and models: a lost exec must cost little and stay visible
def test_a_lost_exec_costs_the_same_short_wait_in_deps_and_models(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    seen = []

    def remote(name, script, timeout, **cfg):
        seen.append((name, timeout, cfg["poll"], cfg["start"]))
        return "[timed out]" if len(seen) in (1, 4) else ("VS_PENDING %s 0 x" % name if len(seen) in (5,) else "VS_OK " + name)
    monkeypatch.setattr(co, "remote", remote)
    co.deps()
    co.models()
    co.models()
    assert all(t == CL.JOB_EXEC_S and wait == CL.JOB_POLL_S < t for _, t, wait, _ in seen)
    # the first models call is re-sent as a start until one reply arrives
    assert [s for n, _, _, s in seen if n == "models"] == [True, True, True, False]
    assert CL.POLL_DROPS * (CL.JOB_EXEC_S + 60 + 10) <= 10 * 60


def test_a_slow_poll_says_it_is_still_waiting(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    logs = []
    monkeypatch.setattr(co.rep, "log", logs.append)
    co.heartbeat_s = 0.05
    monkeypatch.setattr(co, "remote", lambda *a, **k: time.sleep(0.3) or "VS_OK models")
    co.models()
    assert any(l.startswith("models: still waiting for the VM") for l in logs), logs


@pytest.mark.parametrize("start,starts", [(True, 1), (False, 0)])
def test_the_models_script_only_starts_a_job_when_asked(tmp_path, start, starts):
    src = vs_remote.render(vs_remote.MODELS, repo_dir=str(tmp_path), subset="default", start=start, extra_models=None, poll=0)
    src = src.replace('"/content/', f'"{tmp_path}/')
    stub = ("import subprocess, sys\n_real = subprocess.Popen\n"            # pgrep still needs the real one
            "subprocess.Popen = lambda cmd, *a, **k: print('POPEN') if cmd[0] == sys.executable else _real(cmd, *a, **k)\n")
    p = subprocess.run([sys.executable, "-c", stub + src], capture_output=True, text=True, timeout=60)
    assert p.stdout.count("POPEN") == starts, p.stdout + p.stderr


@pytest.mark.parametrize("step", ["deps", "models"])
def test_deps_and_models_stay_patient_for_about_15_minutes(tmp_path, monkeypatch, step):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ROW)
    seen = []
    monkeypatch.setattr(co, "remote", lambda *a, **k: seen.append(1) or "[timed out]")
    with pytest.raises(C.LaunchError, match="lost contact"):
        getattr(co, step)()
    assert len(seen) == CL.WORK_DROPS
    assert 14 * 60 <= CL.WORK_DROPS * (CL.JOB_EXEC_S + 60 + 10) <= 16 * 60
