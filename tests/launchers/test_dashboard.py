"""Dashboard additions: launcher flags (--quota, --logs, --kaggle-json-stdin, --colab-token-stdin) and the web UI endpoints."""
import json, os, pathlib, subprocess, sys, time
from pathlib import Path
from types import SimpleNamespace
import pytest

L = Path(__file__).resolve().parents[2] / "tools" / "launchers"
sys.path.insert(0, str(L))
import vs_preflight as P, kaggle_launch as K, colab_launch as CL  # noqa: E402

FAKES = Path(__file__).parent / "fakes"
JWT = "eyJhbGciOiJIUzI1NiJ9abcdefghijklmnopqrstuv"


def cli(script, args, tmp_path, env=None, stdin=None):
    home = tmp_path / "home"; home.mkdir(exist_ok=True)
    e = {**os.environ, "VISOSWAP_HOME": str(home), "FAKE_DIR": str(tmp_path), "HOME": str(tmp_path), "KAGGLE_CONFIG_DIR": str(tmp_path / ".kaggle"), **(env or {})}
    r = subprocess.run([sys.executable, str(L / script), *args, "--json"], capture_output=True, text=True, env=e, timeout=60, input=stdin if stdin is not None else "")
    lines = [json.loads(l) for l in r.stdout.splitlines() if l.startswith("{")]
    return r, lines[-1], lines


def test_parse_kaggle_quota_real_table():
    out = ("resource  used    remaining  total   refreshAt\n--------  ------  ---------  ------  -------------------------\n"
           "GPU       11.08h  18.92h     30.00h  2026-11-28T00:00:00+00:00\nTPU       0.00h   20.00h     20.00h  2026-11-28T00:00:00+00:00\n")
    q = P.parse_kaggle_quota(out)
    assert q["gpu"] == {"used": 11.08, "remaining": 18.92, "total": 30.0, "refresh_at": "2026-11-28T00:00:00+00:00"} and q["tpu"]["remaining"] == 20.0
    assert P.parse_kaggle_quota("nothing here") is None


def test_parse_usage_assignments():
    assert P.parse_usage("Current balance: 233.55 compute units\nUsage rate: 1.90/hr\nActive assignments: 2") == {"balance": 233.55, "rate": 1.9, "assignments": 2}


def test_kaggle_quota_flag(tmp_path):
    r, res, _ = cli("kaggle_launch.py", ["--quota"], tmp_path, {"KAGGLE_BIN": str(FAKES / "fake_kaggle.py"), "FAKE_GPU_LEFT": "2.5"})
    assert res["ok"] and res["quota"]["gpu"]["remaining"] == 2.5
    r, res, _ = cli("kaggle_launch.py", ["--quota"], tmp_path, {"KAGGLE_BIN": str(FAKES / "fake_kaggle.py"), "FAKE_QUOTA_FAIL": "1"})
    assert res["ok"] and res["quota"] is None


def test_colab_quota_never_starts_login_without_stored_login(tmp_path):
    env = {"COLAB_BIN": str(FAKES / "fake_colab.py"), "FAKE_SECURITY_RC": "1", "PATH": str(FAKES) + os.pathsep + os.environ["PATH"]}   # fake `security`: no Keychain entry
    r, res, _ = cli("colab_launch.py", ["--quota"], tmp_path, env)
    assert res["ok"] and res["quota"] is None and res["login_required"] is True
    assert not (tmp_path / "calls.log").exists() or "usage" not in (tmp_path / "calls.log").read_text()      # `colab usage` was not even run
    r, res, _ = cli("colab_launch.py", ["--quota"], tmp_path, {"COLAB_BIN": str(FAKES / "fake_colab.py"), "FAKE_UNITS": "7.25", "PATH": str(FAKES) + os.pathsep + os.environ["PATH"], "FAKE_SECURITY_RC": "0"})
    assert res["quota"]["balance"] == 7.25 and res["quota"]["assignments"] == 1


def test_kaggle_logs_flag_redacts_and_tails(tmp_path):
    (tmp_path / "home").mkdir()
    (tmp_path / "home" / "kaggle.env").write_text("KAGGLE_KERNEL=faker/visoswap-studio\nCF_TUNNEL_TOKEN=s3cretvalue123\nVISOSWAP_HOSTNAME=h.example.org\n")
    r, res, _ = cli("kaggle_launch.py", ["--logs", "--lines", "3"], tmp_path, {"KAGGLE_BIN": str(FAKES / "fake_kaggle.py"), "FAKE_KSTATE": "RUNNING"})
    assert res["ok"] and len(res["lines"]) == 3 and "s3cretvalue123" not in r.stdout and JWT not in r.stdout
    r, res, _ = cli("kaggle_launch.py", ["--logs"], tmp_path, {"KAGGLE_BIN": str(FAKES / "fake_kaggle.py"), "FAKE_KSTATE": "MISSING"})
    assert res["ok"] is False and "unavailable" in res["error"]


def test_colab_logs_returned_in_result_and_redacted(tmp_path):
    (tmp_path / "home").mkdir()
    (tmp_path / "home" / "colab.env").write_text("VISOSWAP_HOSTNAME=h.example.org\n")
    (tmp_path / "sessions.txt").write_text("[l4] gpu-l4-fake | Hardware: L4 | Shape: Standard | Variant: GPU\n")
    r, res, _ = cli("colab_launch.py", ["--logs", "uvicorn", "--lines", "20"], tmp_path, {"COLAB_BIN": str(FAKES / "fake_colab.py"), "FAKE_LOGS": "1"})
    assert res["ok"] and any("INFO started" in l for l in res["lines"])
    assert JWT not in r.stdout and "s3cretvalue123" not in r.stdout                  # pattern-redacted: VISOSWAP_API_KEY=... and JWT shapes
    assert r.stdout.count("INFO started") == 1                                       # once in the result, not also as log events


def test_kaggle_status_started_at_from_last_run_time(tmp_path):
    (tmp_path / "home").mkdir()
    (tmp_path / "home" / "kaggle.env").write_text("KAGGLE_KERNEL=faker/visoswap-studio\n")
    r, res, _ = cli("kaggle_launch.py", ["--status"], tmp_path, {"KAGGLE_BIN": str(FAKES / "fake_kaggle.py"), "FAKE_KSTATE": "RUNNING"})
    assert res["state"] == "RUNNING" and res["started_at"] == 1795514400.0 and res["started_source"] == "kaggle lastRunTime"
    r, res, _ = cli("kaggle_launch.py", ["--status"], tmp_path, {"KAGGLE_BIN": str(FAKES / "fake_kaggle.py"), "FAKE_KSTATE": "MISSING"})
    assert res["started_at"] is None


def test_kernel_slug_falls_back_to_cli_username_for_token_only_login(tmp_path):
    (tmp_path / "home").mkdir()
    r, res, _ = cli("kaggle_launch.py", ["--status"], tmp_path, {"KAGGLE_BIN": str(FAKES / "fake_kaggle.py"), "FAKE_KSTATE": "RUNNING"})
    assert res["kernel"] == "faker/visoswap-studio"        # no kaggle.json / KAGGLE_KERNEL: `kaggle config view`
    r, res, _ = cli("kaggle_launch.py", ["--status"], tmp_path, {"KAGGLE_BIN": str(FAKES / "fake_kaggle.py"), "FAKE_NO_USER": "1"})
    assert res["ok"] is False and "username" in res["error"]


def test_kaggle_json_backup_login(tmp_path):
    env = {"KAGGLE_BIN": str(FAKES / "fake_kaggle.py")}
    bad = json.dumps({"username": "faker", "key": "BADKEY-1234567890"})
    r, res, _ = cli("kaggle_launch.py", ["--kaggle-json-stdin"], tmp_path, env, stdin=bad)
    assert res["ok"] is False and "BADKEY" not in r.stdout and not (tmp_path / ".kaggle" / "kaggle.json").exists()
    good = json.dumps({"username": "faker", "key": "GOODKEY-1234567890"})
    r, res, _ = cli("kaggle_launch.py", ["--kaggle-json-stdin"], tmp_path, env, stdin=good)
    f = tmp_path / ".kaggle" / "kaggle.json"
    assert res["ok"] and "GOODKEY" not in r.stdout and oct(f.stat().st_mode & 0o777) == "0o600" and oct((tmp_path / ".kaggle").stat().st_mode & 0o777) == "0o700"
    r, res, _ = cli("kaggle_launch.py", ["--kaggle-json-stdin"], tmp_path, env, stdin="not json")
    assert res["ok"] is False


def test_colab_token_file_import(tmp_path):
    env = {"COLAB_BIN": str(FAKES / "fake_colab.py"), "FAKE_COLAB_EXPIRED": "1"}
    bad = json.dumps({"client_id": "cid", "client_secret": "csecret-xyz", "refresh_token": "BADREFRESH-123", "type": "authorized_user"})
    r, res, _ = cli("colab_launch.py", ["--colab-token-stdin"], tmp_path, env, stdin=bad)
    p = tmp_path / ".config" / "colab-cli" / "token.json"
    assert res["ok"] is False and not p.exists() and "BADREFRESH" not in r.stdout          # rejected by the CLI: removed again
    good = json.dumps({"client_id": "cid", "client_secret": "csecret-xyz", "refresh_token": "GOODREFRESH-123", "type": "authorized_user"})
    r, res, _ = cli("colab_launch.py", ["--colab-token-stdin"], tmp_path, env, stdin=good)
    assert res["ok"] and oct(p.stat().st_mode & 0o777) == "0o600" and "GOODREFRESH" not in r.stdout and "csecret-xyz" not in r.stdout
    r, res, _ = cli("colab_launch.py", ["--colab-token-stdin"], tmp_path, env, stdin=good)
    assert res["ok"] is False and "not overwriting" in res["error"]
    r, res, _ = cli("colab_launch.py", ["--colab-token-stdin"], tmp_path, {**env, "HOME": str(tmp_path / "other")}, stdin='{"client_id": "a"}')
    assert res["ok"] is False


def test_colab_status_reports_uptime_and_settings(tmp_path):
    (tmp_path / "home").mkdir()
    (tmp_path / "home" / "colab.env").write_text("VISOSWAP_HOSTNAME=h.example.org\nCF_TUNNEL_TOKEN=eyJxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n")
    (tmp_path / "sessions.txt").write_text("[l4] gpu-l4-fake | Hardware: L4 | Shape: Standard | Variant: GPU\n")
    r, res, _ = cli("colab_launch.py", ["--status"], tmp_path, {"COLAB_BIN": str(FAKES / "fake_colab.py"), "FAKE_UVICORN": "1"})
    assert res["uptime_s"] == 600 and res["settings"] == {"VISOSWAP_PROCESS_WORKERS": "1"}


# =========================================================================== web UI (fake launchers)
import threading, time  # noqa: E402
from .test_launchers import _webui, _wait, GOODTOK  # noqa: E402

sys.path.insert(0, str(L / "webui"))
import argspec, dashboard as D  # noqa: E402


def test_every_state_has_help_text():
    """compose_target indexes STATE_HELP[st] directly, so a state without help text is a KeyError."""
    assert set(D.STATES) == set(D.STATE_HELP)


def dash(c, H, refresh=0, tries=100):
    for _ in range(tries):
        d = c.get(f"/api/dashboard?refresh={refresh}", headers=H).json()
        if not d["pending"]:
            return d
        time.sleep(0.1)
    raise AssertionError("dashboard stayed pending")


def run_job(c, H, target, action, body=None):
    r = c.post(f"/api/targets/{target}/{action}", headers=H, json=body or {})
    assert r.status_code == 200, r.text
    return _wait(c, H, r.json()["job"], ("done", "failed"))


def fake_state(tmp_path, target):
    return json.loads((tmp_path / f"fake_state_{target}.json").read_text())


# ---------- argspec: the only door to launcher flags
def test_argspec_maps_options_and_rejects_everything_else(tmp_path):
    (tmp_path / "api_key").write_text("k" * 20)
    f = argspec.build_flags("colab", "restart", {"gpu": "T4", "concurrency": 3, "profile": False, "api_key": "on"}, tmp_path)
    assert f == ["--restart", "--gpu", "T4", "--concurrency", "3", "--no-profile", "--api-key-file", str(tmp_path / "api_key")]
    assert argspec.build_flags("kaggle", "launch", {"max_minutes": 0, "concurrency": "auto", "profile": True}, tmp_path) == ["--concurrency", "auto", "--profile", "--max-minutes", "0"]
    assert argspec.build_flags("colab", "launch", {"api_key": "off"}, tmp_path) == ["--no-api-key"]
    assert argspec.build_flags("colab", "logs", {"source": "tunnel", "lines": 50}, tmp_path) == ["--logs", "tunnel", "--lines", "50"]
    assert argspec.build_flags("kaggle", "logs", {"source": "kernel"}, tmp_path) == ["--logs", "--lines", "200"]
    bad = [("kaggle", "launch", {"gpu": "L4"}), ("colab", "launch", {"max_minutes": 5}), ("colab", "launch", {"gpu": "L4; rm -rf /"}),
           ("colab", "launch", {"concurrency": 99}), ("colab", "launch", {"concurrency": True}), ("colab", "launch", {"profile": "yes"}),
           ("colab", "launch", {"bogus": 1}), ("kaggle", "launch", {"api_key": "maybe"}), ("colab", "launch", {"api_key": "/etc/passwd"}),
           ("kaggle", "launch", {"max_minutes": 9999}), ("colab", "stop", {"gpu": "L4"}), ("kaggle", "colab-token", {}), ("nope", "launch", {}),
           ("colab", "logs", {"source": "../etc"}), ("colab", "logs", {"source": "uvicorn", "lines": 5}), ("kaggle", "status", {"x": 1})]
    for t, a, o in bad:
        with pytest.raises(ValueError):
            argspec.build_flags(t, a, o, tmp_path)
    with pytest.raises(ValueError, match="confirm"):
        argspec.build_flags("colab", "stop", {}, tmp_path)
    assert argspec.build_flags("colab", "stop", {}, tmp_path, confirm=True) == ["--down", "--yes"]
    with pytest.raises(ValueError, match="API key file"):
        argspec.build_flags("colab", "launch", {"api_key": "on"}, tmp_path / "empty")
    # the gate is per-target configurable now: Kaggle used to reject this outright
    kg = pathlib.Path(tmp_path) / "kg"
    kg.mkdir()
    (kg / "api_key").write_text("k" * 20)
    assert argspec.build_flags("kaggle", "launch", {"api_key": "on"}, kg) == ["--api-key-file", str(kg / "api_key")]
    assert argspec.build_flags("kaggle", "launch", {"api_key": "off"}, kg) == ["--no-api-key"]


# ---------- pure view logic
def test_compose_states_and_kaggle_time_left():
    now = 1_000_000.0
    run = {"ok": True, "state": "RUNNING", "healthy": True, "url": "https://k.example", "started_at": now - 40 * 60, "started_source": "kaggle lastRunTime"}
    c = D.compose_target("kaggle", run, {"concurrency": 2, "auth": "off"}, {"max_minutes": 60}, None, now)
    assert c["state"] == "healthy" and c["uptime_s"] == 2400 and c["time_left_s"] == 1200 and c["max_minutes"] == 60
    assert c["concurrency"] == 2 and c["auth"] == "off" and "estimate" in c["uptime_source"] and c["gpu"].startswith("T4")
    c = D.compose_target("kaggle", run, None, {}, None, now)
    assert c["max_minutes"] == 90 and c["max_minutes_source"]                         # not launched from here: assumed default, labelled
    c = D.compose_target("kaggle", {**run, "started_at": now - 85 * 60}, None, {}, None, now)
    assert c["warnings"] and "stops itself" in c["warnings"][0]
    # a platform "running" whose probe fails is unreachable, not running: this assertion
    # used to pin the stale-status bug itself (see the stale-status tests below).
    assert D.compose_target("kaggle", {**run, "healthy": False}, None, {}, None, now)["state"] == "unreachable"
    assert D.compose_target("kaggle", {"ok": True, "state": "QUEUED"}, None, {}, None, now)["state"] == "queued"
    assert D.compose_target("kaggle", {"ok": True, "state": "MISSING"}, None, {}, None, now)["state"] == "down"
    assert D.compose_target("kaggle", {"ok": False, "error": "x"}, None, {}, None, now)["state"] == "error"
    assert D.compose_target("kaggle", {"ok": True, "state": "ERROR"}, None, {}, None, now)["state"] == "error"
    assert D.compose_target("kaggle", None, None, {}, None, now)["state"] == "unknown"
    assert D.compose_target("kaggle", run, None, {}, "restart", now)["state"] == "starting"
    assert D.compose_target("kaggle", run, None, {}, "stop", now)["state"] == "stopping"
    no_start = D.compose_target("kaggle", {**run, "started_at": None}, None, {}, None, now)
    assert no_start["uptime_s"] is None and no_start["time_left_s"] is None            # unknown stays unknown


def test_compose_colab_process_mode_and_session_only_warning():
    now = 5.0
    r = {"ok": True, "state": "RUNNING", "healthy": True, "url": "https://c.example", "gpu": "NVIDIA L4", "uptime_s": 125, "settings": {"VISOSWAP_PROCESS_WORKERS": "0"}}
    c = D.compose_target("colab", r, None, {}, None, now)
    assert c["gpu"] == "NVIDIA L4" and c["uptime_s"] == 125 and c["process_mode"] == "threads" and c["time_left_s"] is None
    assert D.process_mode({}) .startswith("auto") and D.process_mode({"VISOSWAP_PROCESS_WORKERS": "1"}) == "processes" and D.process_mode(None) is None
    so = D.compose_target("colab", {"ok": True, "state": "SESSION_ONLY", "healthy": False, "gpu": "NVIDIA L4", "settings": {}}, None, {}, None, now)
    assert so["state"] == "stranded" and "compute units" in so["warnings"][0]


def test_quota_view_thresholds():
    ok = lambda rem: {"ok": True, "quota": {"gpu": {"used": 30 - rem, "remaining": rem, "total": 30.0, "refresh_at": "x"}}}
    assert D.quota_view("kaggle", ok(18.9))["warn"] is None
    assert D.quota_view("kaggle", ok(2.0))["warn"] == "low" and D.quota_view("kaggle", ok(0.0))["warn"] == "empty"
    assert D.quota_view("kaggle", ok(2.9))["percent_left"] == 10
    col = lambda b, r: {"ok": True, "quota": {"balance": b, "rate": r, "assignments": 1}}
    v = D.quota_view("colab", col(100, 1.9))
    assert v["warn"] is None and v["hours_left"] == 52.6
    assert D.quota_view("colab", col(5, 0.0))["warn"] == "low" and D.quota_view("colab", col(0, 0))["warn"] == "empty"
    assert D.quota_view("colab", col(4.0, 1.9))["warn"] == "low"
    assert D.quota_view("colab", {"ok": True, "quota": None, "login_required": True})["login_required"] is True
    assert D.quota_view("colab", None)["pending"] is True


def test_cache_single_flight_and_stale_while_revalidate():
    c, calls_ = D.Cache(), []
    def slow():
        calls_.append(1); time.sleep(0.2); return {"n": len(calls_)}
    ts = [threading.Thread(target=lambda: c.get("k", 60, slow, block=True)) for _ in range(5)]
    [t.start() for t in ts]; [t.join() for t in ts]
    assert len(calls_) == 1                                                   # five clients, one CLI call
    v, age, pending = c.get("k", 60, slow)
    assert v == {"n": 1} and not pending and len(calls_) == 1                 # fresh: served from cache
    c.drop("k")
    v, age, pending = c.get("k", 60, slow)
    assert v == {"n": 1} and pending                                          # stale value served while refreshing
    time.sleep(0.4)
    assert c.get("k", 60, slow)[0] == {"n": 2}


def test_cache_drop_after_a_mutation_hides_the_old_value():
    """After a start/stop the old status is wrong, not merely old: it must not be served at all."""
    c = D.Cache()
    c.get("status:kaggle", 60, lambda: {"state": "MISSING"}, block=True)
    assert c.get("status:kaggle", 60, lambda: {"state": "MISSING"})[0] == {"state": "MISSING"}
    c.drop("status:kaggle", keep_value=False)
    v, age, pending = c.get("status:kaggle", 60, lambda: {"state": "RUNNING"})
    assert v is None and pending is True                                      # shows "checking", never the stale value
    time.sleep(0.3)
    assert c.get("status:kaggle", 60, lambda: {"state": "RUNNING"})[0] == {"state": "RUNNING"}


def test_cache_discards_a_probe_that_started_before_the_drop():
    """The race that made the dashboard report MISSING after a successful launch: a probe already in
    flight when drop() happened describes the pre-job world, so its result must be thrown away."""
    c = D.Cache()
    started, release = threading.Event(), threading.Event()

    def slow_old():
        started.set(); release.wait(2.0); return {"state": "MISSING"}

    c.get("status:kaggle", 60, slow_old)          # probe in flight, describing the OLD state
    assert started.wait(2.0)
    c.drop("status:kaggle", keep_value=False)      # the launch job finishes here
    release.set()
    time.sleep(0.3)
    v = c.get("status:kaggle", 60, lambda: {"state": "RUNNING"}, block=True)
    # the stale probe must not have been written back
    assert v[0] == {"state": "RUNNING"}


def test_dashboard_discards_status_after_a_mutating_job(tmp_path, monkeypatch):
    """Wiring check: the job finally-block must discard (not merely age) status after a mutation."""
    A, client, H = _webui(tmp_path, monkeypatch)
    dash(client, H)
    assert "mutated" in (A.drop_caches.__doc__ or "")
    assert A.READONLY_ACTIONS == frozenset({"status", "check", "quota", "logs"})
    # a read-only action keeps stale-while-revalidate; a mutation does not
    assert "login" not in A.READONLY_ACTIONS and "start" not in A.READONLY_ACTIONS
    src = (L / "webui" / "app.py").read_text()
    assert "drop_caches(target, quota=True, mutated=" in src
    assert "drop_caches(target, mutated=True)" in src
    A.state().cache.drop("nothing")   # unknown key must be a no-op, not an error


# ---------- dashboard endpoint: the first real view is both backends down
def test_dashboard_requires_auth_and_starts_down(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    assert c.get("/api/dashboard").status_code == 401
    d = dash(c, H)
    assert d["targets"]["kaggle"]["state"] == "down" and d["targets"]["colab"]["state"] == "down"
    assert d["targets"]["kaggle"]["uptime_s"] is None and d["targets"]["colab"]["gpu"] is None
    assert d["bridge"]["configured"] is False and d["fake"] is True
    assert A.state().token not in json.dumps(d)


def test_dashboard_start_restart_stop_cycle_with_options(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    j = run_job(c, H, "colab", "start", {"options": {"gpu": "T4", "concurrency": 2, "profile": True}})
    assert j["state"] == "done"
    flags = fake_state(tmp_path, "colab")["flags"]
    assert "--gpu" in flags and "T4" in flags and "--concurrency" in flags and "2" in flags and "--profile" in flags
    d = dash(c, H, refresh=1)["targets"]["colab"]
    assert d["state"] == "healthy" and d["gpu"] == "Tesla T4" and d["health"]["auth"] == "required" and d["concurrency"] == 3
    assert d["process_mode"] == "processes" and d["url"] == "https://colab.example.org" and d["uptime_s"] is not None
    assert d["last_options"]["gpu"] == "T4"                                          # remembered for the form
    j = run_job(c, H, "colab", "restart", {"options": {"concurrency": "auto"}})
    assert j["state"] == "done" and "--restart" in fake_state(tmp_path, "colab")["flags"]
    assert c.post("/api/targets/colab/stop", headers=H, json={}).status_code == 400   # confirm required
    assert run_job(c, H, "colab", "stop", {"confirm": True})["state"] == "done"
    assert dash(c, H, refresh=1)["targets"]["colab"]["state"] == "down"


def test_dashboard_kaggle_start_records_time_left(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    assert run_job(c, H, "kaggle", "start", {"options": {"max_minutes": 45}})["state"] == "done"
    d = dash(c, H, refresh=1)["targets"]["kaggle"]
    assert d["state"] == "healthy" and d["max_minutes"] == 45 and 0 < d["time_left_s"] <= 45 * 60 and "estimate" in d["uptime_source"]
    assert oct((tmp_path / "dashboard.json").stat().st_mode & 0o777) == "0o600" and "token" not in (tmp_path / "dashboard.json").read_text().lower()


def test_webui_option_reaches_the_flags(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    (tmp_path / "api_key").write_text("plainaccesskey-12345")
    assert run_job(c, H, "colab", "start", {"options": {"webui": "off"}})["state"] == "done"
    flags = fake_state(tmp_path, "colab")["flags"]
    assert "--no-webui" in flags
    # API only is useless without a key, so the key is turned on with it.
    assert "--api-key-file" in flags
    assert run_job(c, H, "colab", "restart", {"options": {"webui": "on"}})["state"] == "done"
    assert "--webui" in fake_state(tmp_path, "colab")["flags"]
    assert dash(c, H, refresh=1)["targets"]["colab"]["webui"] == "on"


def test_webui_off_is_refused_when_the_key_would_be_off(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    (tmp_path / "api_key").write_text("plainaccesskey-12345")
    r = c.post("/api/targets/colab/start", headers=H, json={"options": {"webui": "off", "api_key": "off"}})
    assert r.status_code == 400 and "access key" in r.text
    assert not (tmp_path / "fake_state_colab.json").exists()      # nothing started


def test_webui_off_needs_a_key_file(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    # no ~/.visoswap/api_key on the host: forcing the key on cannot supply one
    r = c.post("/api/targets/colab/start", headers=H, json={"options": {"webui": "off"}})
    assert r.status_code == 400
    assert not (tmp_path / "fake_state_colab.json").exists()


def test_webui_off_hides_the_mobile_link_and_shows_on_the_card(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    (tmp_path / "api_key").write_text("plainaccesskey-12345")
    assert run_job(c, H, "colab", "start", {"options": {"webui": "off"}})["state"] == "done"
    d = dash(c, H, refresh=1)["targets"]["colab"]
    assert d["webui"] == "off"
    assert d["mobile_url"] is None            # /mobile answers 404 there; do not offer it
    assert d["url"] == "https://colab.example.org"
    # No backend in fake mode, so `health` stays empty and the mode comes from the
    # launcher's own report; the real one is covered by test_dashboard_health_passthrough.
    assert d["health"] == {} or "webui" not in d["health"]


def test_start_rejects_bad_options_with_400(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    for t, o in [("kaggle", {"gpu": "L4"}), ("colab", {"concurrency": 500}), ("colab", {"x": 1}), ("colab", {"api_key": "on"})]:
        r = c.post(f"/api/targets/{t}/start", headers=H, json={"options": o})
        assert r.status_code == 400, (t, o, r.text)
    assert not (tmp_path / "fake_state_colab.json").exists() and A.state().busy == {}      # nothing started
    (tmp_path / "api_key").write_text("plainaccesskey-12345")
    assert run_job(c, H, "colab", "start", {"options": {"api_key": "on"}})["state"] == "done"
    assert "--api-key-file" in fake_state(tmp_path, "colab")["flags"]
    assert "plainaccesskey" not in json.dumps(c.get("/api/dashboard", headers=H).json())


def test_dashboard_states_queued_error_session_only(tmp_path, monkeypatch):
    for force, t, want in (("queued", "kaggle", "queued"), ("error", "kaggle", "error"), ("session_only", "colab", "stranded")):
        monkeypatch.setenv("FAKE_FORCE_STATE", force)
        A, c, H = _webui(tmp_path, monkeypatch)
        d = dash(c, H)["targets"][t]
        assert d["state"] == want, (force, d)
        if force == "error":
            assert d["error"] and d["next"]
        if force == "session_only":
            assert d["warnings"] and "compute units" in d["warnings"][0]


def test_dashboard_busy_shows_starting_and_does_not_probe(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    jid = c.post("/api/targets/colab/start", headers=H, json={}).json()["job"]
    d = c.get("/api/dashboard", headers=H).json()["targets"]["colab"]
    assert d["state"] == "starting" and d["busy"] is True
    _wait(c, H, jid, ("done",))


# ---------- quotas
def test_quotas_values_warning_cache_and_rate_limit(tmp_path, monkeypatch):
    monkeypatch.setenv("FAKE_GPU_LEFT", "2.0")
    A, c, H = _webui(tmp_path, monkeypatch)
    assert c.get("/api/quotas").status_code == 401
    def get(refresh=0):
        for _ in range(100):
            q = c.get(f"/api/quotas?refresh={refresh}", headers=H).json()
            if not q["pending"]:
                return q
            time.sleep(0.1)
    q = get()
    assert q["kaggle"]["gpu"]["remaining"] == 2.0 and q["kaggle"]["warn"] == "low" and "2" in q["kaggle"]["warn_text"] and q["kaggle"]["gpu"]["refresh_at"].startswith("2026-11-28")
    assert q["colab"]["balance"] == 233.55 and q["colab"]["warn"] is None
    seen = []
    orig = A.run_launcher
    monkeypatch.setattr(A, "run_launcher", lambda *a, **k: (seen.append(a[:2]), orig(*a, **k))[1])
    get(); get(refresh=1); get(refresh=1)
    assert seen == []                                      # cached 10 min; a manual refresh within 30 s does not re-run the CLIs


def test_quotas_unavailable_and_colab_login_required(tmp_path, monkeypatch):
    monkeypatch.setenv("FAKE_QUOTA_FAIL", "1")
    A, c, H = _webui(tmp_path, monkeypatch)
    for _ in range(100):
        q = c.get("/api/quotas", headers=H).json()
        if not q["pending"]: break
        time.sleep(0.1)
    assert q["kaggle"]["available"] is False and q["colab"]["available"] is False and q["kaggle"]["warn"] is None
    monkeypatch.delenv("FAKE_QUOTA_FAIL"); monkeypatch.setenv("FAKE_NEEDS_LOGIN", "1")
    A, c, H = _webui(tmp_path, monkeypatch)
    for _ in range(100):
        q = c.get("/api/quotas", headers=H).json()
        if not q["pending"]: break
        time.sleep(0.1)
    assert q["colab"]["login_required"] is True


# ---------- logs
def test_job_log_is_persistent_and_redacted(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    assert c.get("/api/logs/colab/job").status_code == 401
    run_job(c, H, "colab", "start")
    r = c.get("/api/logs/colab/job?lines=50", headers=H).json()
    txt = "\n".join(r["lines"])
    assert "colab start" in txt and "fake step 1" in txt and "DONE" in txt and "eyJhbGci" not in txt
    A2, c2, H2 = _webui(tmp_path, monkeypatch)                                       # a restarted dashboard still has it
    assert "fake step 1" in "\n".join(c2.get("/api/logs/colab/job", headers=H2).json()["lines"])
    assert oct((tmp_path / "webui_logs" / "colab.log").stat().st_mode & 0o777) == "0o600"
    assert c.get("/api/logs/colab/job?lines=3", headers=H).status_code == 400


def test_remote_logs_kaggle_and_colab_tail_and_redact(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    (tmp_path / "api_key").write_text("fakeAccessKey456")
    run_job(c, H, "kaggle", "start"); run_job(c, H, "colab", "start")
    k = c.get("/api/logs/kaggle/kernel?lines=20", headers=H).json()
    assert k["ok"] and len(k["lines"]) == 20
    blob = json.dumps(k) + json.dumps(c.get("/api/logs/colab/uvicorn?lines=20", headers=H).json())
    for secret in ("fakeSecretValue123", "fakeAccessKey456", "eyJhbGciOiJIUzI1NiJ9abcdefghijklmnopqrstuv"):
        assert secret not in blob
    assert "***" in blob
    assert c.get("/api/logs/colab/kernel", headers=H).status_code == 404 and c.get("/api/logs/kaggle/uvicorn", headers=H).status_code == 404
    assert c.get("/api/logs/colab/uvicorn?lines=99999", headers=H).status_code == 400
    assert c.get("/api/logs/nope/job", headers=H).status_code == 404
    A.state().busy["colab"] = "job"
    assert c.get("/api/logs/colab/tunnel", headers=H).status_code == 409                # no exec queued behind a running action
    A.state().busy.pop("colab")


def test_remote_logs_error_when_nothing_runs(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    r = c.get("/api/logs/kaggle/kernel", headers=H).json()
    assert r["ok"] is False and "unavailable" in r["error"] and r["lines"] == []


def test_webui_redactor_knows_the_api_key_file(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    (tmp_path / "api_key").write_text("my plain key value 12345\n")
    assert "my plain key value 12345" not in A.state().redactor()("x my plain key value 12345 y")


def test_docker_does_not_print_the_token(tmp_path, monkeypatch, capsys):
    A, c, H = _webui(tmp_path, monkeypatch)
    (tmp_path / "webui_token").unlink()
    capsys.readouterr()
    monkeypatch.setattr(A, "IN_DOCKER", True)
    A.S = None
    tok = A.state().token
    assert tok not in capsys.readouterr().out and (tmp_path / "webui_token").read_text().strip() == tok


def test_docker_token_hint_is_a_working_command(tmp_path, monkeypatch, capsys):
    """The named volume does not live at ~/.visoswap, so the hint must be a `docker exec` on the container."""
    A, c, H = _webui(tmp_path, monkeypatch)
    (tmp_path / "webui_token").unlink()
    capsys.readouterr()
    monkeypatch.setattr(A, "IN_DOCKER", True)
    monkeypatch.setenv("HOSTNAME", "abc123def456")
    A.S = None
    tok = A.state().token
    out = capsys.readouterr().out
    assert tok not in out
    assert "docker exec abc123def456 cat" in out
    assert "cat ~/.visoswap/webui_token" not in out


def test_docker_token_hint_without_hostname(tmp_path, monkeypatch, capsys):
    """No HOSTNAME (native run of the docker branch) still yields a placeholder instead of a broken path."""
    A, c, H = _webui(tmp_path, monkeypatch)
    (tmp_path / "webui_token").unlink()
    capsys.readouterr()
    monkeypatch.setattr(A, "IN_DOCKER", True)
    monkeypatch.delenv("HOSTNAME", raising=False)
    A.S = None
    tok = A.state().token
    out = capsys.readouterr().out
    assert tok not in out and "docker exec <container> cat" in out


def test_dockerfile_pins_six_for_the_kaggle_cli():
    """kaggle 2.2.5 imports six without declaring it; the image must install it or every kaggle call dies."""
    df = (L / "webui" / "Dockerfile").read_text()
    pip_line = next(l for l in df.splitlines() if "pip install" in l)
    assert " kaggle " in pip_line + " " or pip_line.rstrip().endswith("kaggle \\")
    assert "six==1.17.0" in pip_line
    # the build must prove the CLIs import, not just that pip succeeded
    assert "kaggle --version" in df
    assert "colab version" in df


def test_dockerfile_kaggle_config_dir_matches_home():
    """kagglesdk hardcodes $HOME/.kaggle/{credentials.json,access_token} and ignores KAGGLE_CONFIG_DIR for them.

    If the image points KAGGLE_CONFIG_DIR anywhere else, every login the launcher stores is invisible to the
    CLI, so this invariant is what keeps the dashboard's Kaggle path working.
    """
    df = (L / "webui" / "Dockerfile").read_text()
    env = {}
    for line in df.replace("\\\n", " ").splitlines():
        if line.strip().startswith(("ENV ", "HOME=", "KAGGLE_CONFIG_DIR=", "VISOSWAP_HOME=")):
            for tok in line.split():
                if "=" in tok:
                    k, _, v = tok.partition("=")
                    if k in ("HOME", "KAGGLE_CONFIG_DIR", "VISOSWAP_HOME"):
                        env[k] = v.rstrip("\\")
    assert env["KAGGLE_CONFIG_DIR"] == env["HOME"] + "/.kaggle", env


def test_run_sh_creates_the_kaggle_dir_where_the_cli_reads_it():
    """Same invariant for the host bind-mount path: mkdir must target $HOME/.kaggle, not a sibling 'kaggle'."""
    sh = (L / "webui" / "run.sh").read_text()
    assert 'mkdir -p "$home/home/.kaggle"' in sh
    assert '"$home/kaggle"' not in sh


def test_hostdir_overlay_shares_the_mac_kaggle_credentials():
    """The macOS overlay must mount ~/.kaggle at $HOME/.kaggle, or the container cannot see the native login."""
    yml = (L / "webui" / "docker-compose.hostdir.yml").read_text()
    assert "${HOME}/.kaggle:/data/visoswap/home/.kaggle" in yml


# ---------- mobile shell
def _webui_module(tmp_path, monkeypatch):
    pytest.importorskip("fastapi"); pytest.importorskip("httpx")
    monkeypatch.setenv("VISOSWAP_HOME", str(tmp_path)); monkeypatch.setenv("LAUNCHER_FAKE", "1")
    sys.path.insert(0, str(L / "webui"))
    import importlib, app as A
    return importlib.reload(A)


def test_mobile_shell_is_served(tmp_path, monkeypatch):
    A = _webui_module(tmp_path, monkeypatch)
    from fastapi.testclient import TestClient
    c = TestClient(A.app)
    r = c.get("/mobile")
    assert r.status_code == 200 and "mobile.js" in r.text and "viewport-fit=cover" in r.text
    assert c.get("/static/mobile.css").status_code == 200
    js = c.get("/static/mobile.js")
    assert js.status_code == 200 and "api/dashboard" in js.text


def test_mobile_shell_uses_the_studio_design_tokens():
    """The phone shell must reuse frontend/src/index.css (@theme), not invent its own palette."""
    css = (L / "webui" / "static" / "mobile.css").read_text()
    tokens = (L.parents[1] / "frontend" / "src" / "index.css").read_text()
    want = {}
    for line in tokens.splitlines():
        line = line.strip()
        if line.startswith("--color-"):
            k, _, v = line.rstrip(";").partition(": ")
            want[k] = v.strip()
    assert want, "no --color-* tokens found in frontend/src/index.css"
    body = css.split(":root {", 1)[1].split("}", 1)[0]
    mapped = {}
    for line in body.splitlines():
        line = line.strip()
        if line.startswith("--") and ":" in line:
            k, _, v = line.rstrip(";").partition(": ")
            mapped[k.strip()] = v.strip()
    for k, v in want.items():
        short = "--" + k[len("--color-"):]
        assert mapped.get(short) == v, f"{short} must be {v} (from frontend/src/index.css)"


def test_mobile_shell_builds_dom_without_innerhtml():
    """Security posture of app.js carries over: no innerHTML, no eval, no template injection."""
    js = (L / "webui" / "static" / "mobile.js").read_text()
    code = "\n".join(l for l in js.splitlines() if not l.strip().startswith("/*") and not l.strip().startswith("*"))
    assert ".innerHTML" not in code
    assert "eval(" not in code
    assert "document.write" not in code


def test_mobile_shell_never_puts_secrets_in_localstorage():
    js = (L / "webui" / "static" / "mobile.js").read_text()
    for line in js.splitlines():
        if "localStorage.setItem" in line:
            assert "vs_token" in line, line


def test_mobile_shell_has_real_tap_targets():
    """Every control a thumb reaches must clear ~36px; secret inputs need 44px or iOS zooms on focus."""
    css = (L / "webui" / "static" / "mobile.css").read_text()
    js = (L / "webui" / "static" / "mobile.js").read_text()
    # the prompt/secret inputs are built by JS, so they must carry a class the stylesheet can size
    assert 'class: "secretinput"' in js
    assert ".secretinput" in css
    # and that rule must set a thumb-sized minimum
    rule = css.split(".secretinput", 1)[1].split("}", 1)[0]
    assert "min-height: 44px" in rule or "min-height: 44px" in css.split(".secretinput")[0][-200:], rule
    # no interactive control may be smaller than 36px
    for sel in (".btn {", ".btn.sm {"):
        block = css.split(sel, 1)[1].split("}", 1)[0]
        assert "min-height: 36px" in block or "min-height: 44px" in block, block


# ---------- backup logins
def test_kaggle_json_backup_login_endpoint(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    good = json.dumps({"username": "faker", "key": "GOODKEY-abcdef123456"})
    assert c.post("/api/targets/kaggle/kaggle-json", json={"json": good}).status_code == 401
    assert c.post("/api/targets/kaggle/kaggle-json", headers=H, json={"json": "not json"}).status_code == 400
    assert c.post("/api/targets/kaggle/kaggle-json", headers=H, json={"json": '{"username": "a"}'}).status_code == 400
    r = c.post("/api/targets/kaggle/kaggle-json", headers=H, json={"json": json.dumps({"username": "faker", "key": "BADKEY-abcdef123456"})})
    assert r.json()["ok"] is False and "BADKEY" not in r.text
    r = c.post("/api/targets/kaggle/kaggle-json", headers=H, json={"json": good})
    assert r.json()["ok"] is True and "GOODKEY" not in r.text
    assert c.post("/api/targets/colab/kaggle-json", headers=H, json={"json": good}).status_code in (400, 404)      # kaggle only
    assert "GOODKEY" not in json.dumps(c.get("/api/logs/kaggle/job", headers=H).json())


def test_colab_token_file_backup_login_endpoint(tmp_path, monkeypatch):
    monkeypatch.setenv("FAKE_NEEDS_LOGIN", "1")
    A, c, H = _webui(tmp_path, monkeypatch)
    tok = lambda r: json.dumps({"client_id": "cid-123", "client_secret": "csecret-123456", "refresh_token": r, "type": "authorized_user"})
    assert c.post("/api/targets/colab/colab-token", json={"json": tok("GOOD-1")}).status_code == 401
    assert c.post("/api/targets/colab/colab-token", headers=H, json={"json": "[]"}).status_code == 400
    assert c.post("/api/targets/colab/colab-token", headers=H, json={"json": '{"client_id": "x"}'}).status_code == 400
    r = c.post("/api/targets/colab/colab-token", headers=H, json={"json": tok("BADREFRESH-123456")})
    assert r.json()["ok"] is False and "BADREFRESH" not in r.text
    r = c.post("/api/targets/colab/colab-token", headers=H, json={"json": tok("GOODREFRESH-123456")})
    assert r.json()["ok"] is True and "GOODREFRESH" not in r.text and "csecret" not in r.text
    assert c.get("/api/checks?refresh=1", headers=H).json()["targets"]["colab"]["checks"][0]["state"] == "ok"
    assert c.post("/api/targets/kaggle/colab-token", headers=H, json={"json": tok("GOOD-1")}).status_code in (400, 404)


def test_login_methods_listed_per_service(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    m = c.get("/api/checks", headers=H).json()["login_methods"]
    assert [x["id"] for x in m["kaggle"]] == ["token", "json", "cli"] and [x["id"] for x in m["colab"]] == ["relay", "token-file", "cli"]
    assert [x["id"] for x in m["cloudflare"]] == ["token", "api-token", "cli"]
    assert all(x.get("command") for x in m["colab"] if x["id"] in ("token-file", "cli"))


# ---------- host bridge
@pytest.fixture
def bridged(tmp_path, monkeypatch):
    """A real bridge server (fake launchers) on a free port, and a dashboard that sends colab through it."""
    import bridge as B
    A, c, H = _webui(tmp_path, monkeypatch)
    srv = B.ThreadingHTTPServer(("127.0.0.1", 0), B.make_handler(B.BridgeState(A.state().token, tmp_path)))
    srv.daemon_threads = True
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{srv.server_address[1]}"
    monkeypatch.setenv("LAUNCHER_BRIDGE_URL", base)
    yield A, c, H, B, base
    srv.shutdown()


def test_bridge_runs_colab_jobs_on_the_host_side(bridged, tmp_path):
    A, c, H, B, base = bridged
    d = dash(c, H)
    assert d["bridge"]["configured"] and d["bridge"]["ok"] is True and d["bridge"]["targets"] == ["colab"]
    j = run_job(c, H, "colab", "start", {"options": {"gpu": "T4"}})
    assert j["state"] == "done" and any("fake step" in l for l in j["lines"]) and "eyJhbGci" not in json.dumps(j)
    assert "T4" in fake_state(tmp_path, "colab")["flags"]
    assert dash(c, H, refresh=1)["targets"]["colab"]["state"] == "healthy"
    assert "fakeSecretValue123" not in json.dumps(c.get("/api/logs/colab/uvicorn", headers=H).json())
    assert run_job(c, H, "colab", "stop", {"confirm": True})["state"] == "done"


def test_bridge_relay_login_and_secret_flow(bridged, tmp_path, monkeypatch):
    A, c, H, B, base = bridged
    monkeypatch.setenv("FAKE_NEEDS_LOGIN", "1")
    monkeypatch.setattr(A, "IN_DOCKER", True)                      # in Docker the relay login is allowed once the bridge is configured
    jid = c.post("/api/targets/colab/login", headers=H).json()["job"]
    j = _wait(c, H, jid, ("waiting", "failed", "done"))
    assert j["state"] == "waiting" and j["prompt"]["kind"] == "code"
    assert c.post(f"/api/jobs/{jid}/input", headers=H, json={"value": "GOODCODE-12345678"}).status_code == 200
    j = _wait(c, H, jid, ("done", "failed"))
    assert j["state"] == "done" and "GOODCODE" not in json.dumps(j)
    assert c.get("/api/checks", headers=H).json()["login_ui"]["colab"] is True
    cf = "eyJhIjoiZmFrZXRva2VuMiIsInQiOiJmYWtlLXR1bm5lbC1pZC0xMjM0NTYiLCJzIjoiYWJjZGVmZ2hpamtsbW5vcCJ9"
    r = c.post("/api/targets/colab/cloudflare-token", headers=H, json={"token": cf})
    assert r.json()["ok"] is True and cf not in r.text


def test_bridge_server_enforces_everything_itself(bridged, tmp_path):
    A, c, H, B, base = bridged
    tok = A.state().token
    with pytest.raises(B.BridgeError, match="401"):
        B.request(base, "wrong", "GET", "/v1/ping")
    bad = [{"target": "colab", "op": "stop", "options": {}},                                   # no confirm
           {"target": "colab", "op": "launch", "options": {"gpu": "L4; touch /tmp/pwned"}},
           {"target": "colab", "op": "launch", "options": {"argv": ["--down"]}},
           {"target": "colab", "op": "rm -rf", "options": {}}, {"target": "../x", "op": "launch"},
           {"target": "kaggle", "op": "colab-token", "stdin": "x"}, {"target": "colab", "op": "cf-token"},      # secret op without its secret
           {"target": "colab", "op": "launch", "flags": ["--down"], "argv": ["rm"]}]
    codes = []
    for body in bad:
        try:
            B.request(base, tok, "POST", "/v1/run", body)
            codes.append(200)
        except B.BridgeError as e:
            codes.append(int(str(e).split("(")[1][:3]))
    assert codes[:7] == [400] * 7 and codes[7] == 200        # unknown keys are ignored: flags only ever come from argspec's table
    assert not (tmp_path / "pwned").exists()
    time.sleep(1.5)                                         # let the harmless launch above finish
    with pytest.raises(B.BridgeError, match="404"):
        B.request(base, tok, "GET", "/v1/nope")


def test_bridge_unreachable_is_a_clear_job_error(tmp_path, monkeypatch):
    A, c, H = _webui(tmp_path, monkeypatch)
    monkeypatch.setenv("LAUNCHER_BRIDGE_URL", "http://127.0.0.1:9")
    j = run_job(c, H, "colab", "start")
    assert j["state"] == "failed" and "bridge" in j["result"]["error"] and "bridge start" in j["result"]["next"]
    d = dash(c, H)
    assert d["bridge"]["ok"] is False and "unreachable" in d["bridge"]["detail"]
    assert dash(c, H)["targets"]["kaggle"]["state"] == "down"          # kaggle is not bridged: unaffected


def test_run_sh_seeds_the_access_key_into_the_launcher_home():
    """A fresh `run.sh start` must be able to turn the gate on; without the file 'on' fails."""
    sh = (L / "webui" / "run.sh").read_text()
    assert "seed_key()" in sh and "seed_key \"$home\"" in sh
    body = sh.split("seed_key()", 1)[1].split("\n}\n", 1)[0]
    assert "umask 077" in body and "chmod 600" in body     # never world readable
    assert '[ -s "$dst" ] &&' in body                       # an existing key is never overwritten


def test_access_key_is_needed_by_both_launchers():
    """Regression guard for the gap: Kaggle had no key path at all, so the gate could only ever be half on."""
    k = (L / "kaggle_launch.py").read_text()
    c = (L / "colab_launch.py").read_text()
    for src, name in ((k, "kaggle"), (c, "colab")):
        assert "--api-key-file" in src and "--no-api-key" in src, name
        assert "VISOSWAP_API_KEY" in src, name


# ---------- stale status: the platform list alone must not claim "running"
def test_platform_running_with_a_failing_probe_is_not_shown_as_running():
    """The real bug: Kaggle said RUNNING with a URL while the host answered 530.

    The kernel listing only knows what Kaggle last recorded, so a deleted kernel or a dead
    tunnel kept the card green. A platform "running" whose public health probe fails is
    *reachable* nowhere: it must read as unreachable, never as running.
    """
    now = 1_000_000.0
    run = {"ok": True, "state": "RUNNING", "healthy": False, "url": "https://swap.example",
           "started_at": now - 600, "started_source": "kaggle lastRunTime"}
    assert D.normalize_state("kaggle", run, None) == "unreachable"
    assert D.compose_target("kaggle", run, None, {}, None, now)["state"] == "unreachable"


def test_platform_gone_is_down_even_if_a_previous_probe_was_healthy():
    """Kernel deleted / session stopped: the card must be down, not running."""
    now = 1_000_000.0
    for state in ("MISSING", "NO_SESSION", "COMPLETE", "CANCEL"):
        st = {"ok": True, "state": state, "healthy": True, "url": "https://swap.example"}
        assert D.normalize_state("kaggle", st, None) == "down", state


def test_a_healthy_probe_of_a_running_platform_backend_stays_healthy():
    now = 1_000_000.0
    st = {"ok": True, "state": "RUNNING", "healthy": True, "url": "https://swap.example"}
    assert D.normalize_state("kaggle", st, None) == "healthy"


def test_no_url_means_no_claim_of_health():
    """configured but no URL: the platform may say running, yet nothing is reachable."""
    now = 1_000_000.0
    st = {"ok": True, "state": "RUNNING", "healthy": False, "url": None}
    assert D.normalize_state("kaggle", st, None) == "unreachable"


def test_unreachable_is_a_known_state_in_both_shells():
    """A state the UI does not know renders as a blank chip."""
    for name in ("app.js", "mobile.js"):
        js = (L / "webui" / "static" / name).read_text()
        assert "unreachable" in js, f"{name} must label the unreachable state"
    for name in ("app.css", "mobile.css"):
        css = (L / "webui" / "static" / name).read_text()
        assert ".s-unreachable" in css, f"{name} must style .s-unreachable"
    assert "unreachable" in D.STATE_HELP


def test_stop_is_offered_for_an_unreachable_run_and_start_is_not():
    """An unreachable run still bills: the card must offer Stop, not Start."""
    js = (L / "webui" / "static" / "app.js").read_text()
    assert 'd.state === "unreachable"' in js


def test_status_probe_failure_is_not_cached_as_the_previous_state(tmp_path, monkeypatch):
    """A probe that raises must not leave the last good value in place past its TTL."""
    sys.path.insert(0, str(L / "webui"))
    import importlib, app as A
    A = importlib.reload(A)
    calls = {"n": 0}

    def boom(target, force=False, block=True):
        calls["n"] += 1
        return {"ok": False, "error": "probe failed (fake)"}, 0.0, False, None
    monkeypatch.setattr(A, "_status", boom)
    monkeypatch.setattr(A, "TARGETS", ("kaggle",))
    from fastapi.testclient import TestClient
    c = TestClient(A.app)
    c.headers.update({"Authorization": "Bearer " + A.state().token})
    got = c.get("/api/dashboard").json()
    assert got["targets"]["kaggle"]["state"] == "error", got["targets"]["kaggle"]


def test_a_dead_colab_runtime_reports_a_stopped_backend_not_an_error():
    """A stopped/disconnected Colab runtime could not answer the probe, and that raised, so the
    whole status came back ok:False and the card went red as "error". The truth is duller: the
    session is listed, nothing inside it answers, nothing is serving."""
    from types import SimpleNamespace

    class Co:
        session = "l4"

        def sessions(self):
            return [{"name": "l4", "hardware": "NVIDIA L4"}]

        def probe(self):
            raise CL.LaunchError("could not query the Colab session: no output", "check the runtime")

        def health(self, url):
            return False
    cfg = {"TUNNEL_MODE": "named", "VISOSWAP_HOSTNAME": "clswap.example.org"}
    res = CL.status(SimpleNamespace(), cfg, SimpleNamespace(log=lambda *a: None), SimpleNamespace(dry_run=False), Co())
    assert res["ok"] is True and res["state"] == "SESSION_ONLY"
    assert res["healthy"] is False and res.get("probe_failed") is True
    assert "did not answer the probe" in res["summary"]


def test_a_dead_colab_runtime_renders_stranded_with_a_billing_warning():
    st = {"ok": True, "state": "SESSION_ONLY", "healthy": False, "url": "https://clswap.example.org",
          "session": "l4", "settings": {}, "probe_failed": True}
    card = D.compose_target("colab", st, None, {}, None, 1_000_000.0)
    assert card["state"] == "stranded"
    assert any("compute units" in w for w in card["warnings"])


# ---------- Kaggle log URL: the pane is empty because `kaggle kernels logs` needs -f
def test_kernel_url_is_the_public_kernel_page():
    assert K.kernel_url("someuser/visoswap-studio") == "https://www.kaggle.com/code/someuser/visoswap-studio"
    assert K.kernel_url("someuser/VISOSWAP-Studio") == "https://www.kaggle.com/code/someuser/VISOSWAP-Studio"
    assert K.kernel_url("") == "" and K.kernel_url("noslug") == ""


def test_kernel_logs_returns_the_url_even_when_the_cli_prints_nothing():
    """The reported bug: `kaggle kernels logs` without -f gives no lines while a kernel starts,
    so the pane was blank with no way to reach the live log."""
    class Kg:
        slug = "someuser/visoswap-studio"
        cfg = {"KAGGLE_KERNEL": "someuser/visoswap-studio"}
        exe = "kaggle"

        def k(self, *a, **kw):
            return SimpleNamespace(rc=0, out="")
    args = SimpleNamespace(lines=60, json=True)
    res = K.kernel_logs(args, Kg.cfg, SimpleNamespace(log=lambda *a: None), SimpleNamespace(dry_run=False), Kg())
    assert res["ok"] is True and res["lines"] == []
    assert res["log_url"] == "https://www.kaggle.com/code/someuser/visoswap-studio"


def test_kernel_logs_keeps_the_url_when_the_log_is_unavailable():
    class Kg:
        slug = "someuser/visoswap-studio"
        cfg = {"KAGGLE_KERNEL": "someuser/visoswap-studio"}
        exe = "kaggle"

        def k(self, *a, **kw):
            return SimpleNamespace(rc=1, out="404 not found")
    res = K.kernel_logs(SimpleNamespace(lines=60, json=True), Kg.cfg, SimpleNamespace(log=lambda *a: None),
                        SimpleNamespace(dry_run=False), Kg())
    assert res["ok"] is False
    assert res["log_url"] == "https://www.kaggle.com/code/someuser/visoswap-studio"


def test_log_url_is_only_passed_through_for_known_https_hosts(tmp_path, monkeypatch):
    """The URL lands in an href: a launcher value is not trusted to be safe by construction."""
    A = _webui_module(tmp_path, monkeypatch)
    assert A.safe_log_url("https://www.kaggle.com/code/u/v") == "https://www.kaggle.com/code/u/v"
    for bad in ("javascript:alert(1)", "http://www.kaggle.com/code/u/v", "https://evil.example/code/u/v",
                "https://www.kaggle.com.evil.example/x", "", None, "data:text/html,x"):
        assert A.safe_log_url(bad) == "", bad


def test_both_shells_render_the_log_link_without_innerhtml():
    for name in ("app.js", "mobile.js"):
        js = (L / "webui" / "static" / name).read_text()
        assert "renderLogLink" in js, name
        assert "r.log_url" in js, name
        assert 'rel: "noopener noreferrer"' in js, name       # an external page must not get window.opener
        assert "innerHTML =" not in js and ".innerHTML" not in js, name
    for name in ("index.html", "mobile.html"):
        assert 'id="lglink"' in (L / "webui" / "static" / name).read_text(), name


def test_logs_endpoint_includes_the_log_url(tmp_path, monkeypatch):
    A = _webui_module(tmp_path, monkeypatch)
    from fastapi.testclient import TestClient
    c = TestClient(A.app)
    c.headers.update({"Authorization": "Bearer " + A.state().token})
    r = c.get("/api/logs/kaggle/kernel?lines=20").json()
    assert r["log_url"] == "https://www.kaggle.com/code/fakeuser/visoswap-studio", r
    # the job log has no platform page, so no link is offered
    assert c.get("/api/logs/kaggle/job?lines=20").json()["log_url"] == ""


def test_a_healthy_start_shows_healthy_at_once_without_a_new_status_probe(tmp_path, monkeypatch):
    A = _webui_module(tmp_path, monkeypatch)
    release = threading.Event()
    result = {"ok": True, "state": "RUNNING", "healthy": True, "url": "https://h.example.org"}

    def fake_launcher(target, op, *a, **k):
        if op == "status":
            release.wait(10)                      # a real --status can take minutes
        return dict(result)
    monkeypatch.setattr(A, "run_launcher", fake_launcher)
    monkeypatch.setattr(A.D, "fetch_health_detail", lambda url, fake=False: {"auth": "off", "concurrency": 3})
    jid = A.start_job("colab", "start", {})
    st = A.state()
    for _ in range(200):
        if "colab" not in st.busy and st.cache.peek("status:colab"):
            break
        time.sleep(0.02)
    data, age, pending, busy = A._status("colab", force=True, block=False)
    card = A.D.compose_target("colab", data, data.get("health_detail"), st.store.get("colab"), None, time.time())
    assert st.jobs[jid]["state"] == "done" and (card["state"], card["healthy"], card["url"]) == ("healthy", True, "https://h.example.org")
    release.set()


def test_job_log_keeps_only_the_last_three_runs(tmp_path):
    log = D.JobLog(tmp_path)

    def run(n, action="start"):
        if action in log.RUN_ACTIONS:
            log.prune("colab", log.KEEP_RUNS - 1)
        log.append("colab", [f"---- 2026-12-01 10:00:0{n} colab {action} ----", f"line {n}"])

    log.append("colab", ["from before runs were marked"])
    run(1)
    run(2, "restart")
    assert "from before runs were marked" in log.tail("colab", 100)       # nothing dropped until there are enough runs
    run(3, "provision")
    run(4, "stop")                                                       # not a run: stays with run 3
    run(5)
    lines = log.tail("colab", 100)
    assert [l for l in lines if l.startswith("line ")] == ["line 2", "line 3", "line 4", "line 5"]
    assert not (tmp_path / "webui_logs" / "colab.log.1").exists()
    assert (log.path("colab").stat().st_mode & 0o777) == 0o600


def test_job_log_prune_counts_runs_across_the_size_rotation(tmp_path, monkeypatch):
    log = D.JobLog(tmp_path)
    for n in range(1, 4):
        monkeypatch.setattr(log, "MAX_BYTES", 10 if n == 3 else D.JobLog.MAX_BYTES)     # rotate before run 3
        log.append("kaggle", [f"---- 2026-12-01 10:00:0{n} kaggle launch ----", f"line {n}"])
    assert log.path("kaggle").with_suffix(".log.1").exists()
    log.prune("kaggle", 2)
    assert [l for l in log.tail("kaggle", 100) if l.startswith("line ")] == ["line 2", "line 3"]
