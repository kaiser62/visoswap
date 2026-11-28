"""A `colab sessions` that failed must never read as "no sessions" (Part 1).

A listing that crashed, timed out or answered garbage used to parse as `[]`: `launch` then asked for a second
GPU, `--status` said NO_SESSION and `--down` said there was nothing to stop, while a GPU billed.
"""
import sys
from pathlib import Path
import pytest

L = Path(__file__).resolve().parents[2] / "tools" / "launchers"
sys.path.insert(0, str(L))
import vs_common as C, colab_launch as CL  # noqa: E402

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
    ([{"name": "?", "id": "e1", "hardware": "L4"}], "t4", "orphan"),               # only session, but a `?`
    ([{"name": "?", "id": "e1", "hardware": "L4"}], "?", "orphan"),                # `?` is never a session name
    ([{"name": "?", "id": "e1", "hardware": "L4"}, {"name": "?", "id": "e2", "hardware": "T4"}], "t4", "orphan"),
    ([{"name": "?", "id": "e1", "hardware": "L4"}, {"name": "t4", "id": "e2", "hardware": "T4"}], "zzz", "abort"),
    ([{"name": "a", "id": "e1", "hardware": "L4"}, {"name": "b", "id": "e2", "hardware": "T4"}], "zzz", "abort"),
])
def test_choose_session_cases(sessions, wanted, action):
    assert CL.choose_session(sessions, wanted)["action"] == action


def test_choose_session_reports_hardware_and_endpoint():
    d = CL.choose_session(CL.parse_sessions(ORPHAN), "t4")
    assert d["action"] == "orphan" and d["hardware"] == "L4" and d["endpoint"] == "gpu-l4-other"
    assert d["session"] is None


def _orphan_calls(d):
    """Nothing that would touch the session may have run: no exec, new, upload or stop."""
    return [c for c in calls(d) if c.startswith(("exec", "new", "upload", "stop"))]


def test_launch_on_an_orphan_refuses_and_touches_nothing(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    monkeypatch.setenv("VISOSWAP_HOME", str(tmp_path / "home"))
    args = CL.build_parser().parse_args(ARGS)
    with pytest.raises(C.LaunchError) as e:
        CL.launch(args, {"VISOSWAP_HOSTNAME": "h.example.org", "CF_TUNNEL_TOKEN": "tok"}, co.rep, co.run, co,
                  home=tmp_path / "home")
    msg = str(e.value)
    assert "cannot control it" in msg and "another machine" in msg
    assert "Manage sessions" in e.value.next_action
    assert _orphan_calls(d) == []


def test_restart_on_an_orphan_refuses(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    with pytest.raises(C.LaunchError, match="cannot control it"):
        CL.restart(CL.build_parser().parse_args([]), {}, co.rep, co.run, co)
    assert _orphan_calls(d) == []


def test_logs_on_an_orphan_refuses(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    with pytest.raises(C.LaunchError, match="cannot control it"):
        CL.logs(CL.build_parser().parse_args([]), co)
    assert _orphan_calls(d) == []


def test_ensure_session_refuses_an_orphan_instead_of_assigning(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    with pytest.raises(C.LaunchError, match="cannot control it"):
        co.ensure_session(60)
    assert _orphan_calls(d) == []


def test_an_orphan_appearing_after_new_is_not_an_assignment(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    # first listing (before the loop), the loop's own look, then the look after `new`: an orphan appeared.
    seq = [[], [], [{"name": "?", "id": "e1", "hardware": "L4"}]]

    def sessions():
        return seq.pop(0) if seq else [{"name": "?", "id": "e1", "hardware": "L4"}]
    co.sessions = sessions
    with pytest.raises(C.LaunchError, match="cannot control it"):
        co.ensure_session(300)
    assert sum(1 for c in calls(d) if c.startswith("new")) == 1     # one request, then it stopped


@pytest.mark.parametrize("healthy,state", [(True, "RUNNING"), (False, "SESSION_ONLY")])
def test_status_on_an_orphan_uses_the_public_url_only(tmp_path, monkeypatch, healthy, state):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    co.health = lambda u: healthy
    res = CL.status(CL.build_parser().parse_args(["--status"]),
                    {"VISOSWAP_HOSTNAME": "h.example.org"}, co.rep, co.run, co)
    assert res["state"] == state and res["healthy"] is healthy
    assert res["orphan"] is True and res["session"] is None
    assert "another machine" in res["summary"]
    assert res["url"] == "https://h.example.org"
    assert _orphan_calls(d) == []                                   # no exec


def test_down_on_an_orphan_fails_and_says_it_still_bills(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    res = CL.down(CL.build_parser().parse_args(["--down"] + ARGS), {}, co.rep, co.run, co)
    assert res["ok"] is False
    assert "still billing" in res["summary"] and "Manage sessions" in res["next"]
    assert "not stopped" in res["summary"].lower()          # never reported as stopped
    assert _orphan_calls(d) == []


def test_check_warns_about_an_orphan_without_blocking(tmp_path, monkeypatch):
    co, clk, d = _colab(tmp_path, monkeypatch, sessions=ORPHAN)
    res = CL.check(CL.build_parser().parse_args(["--check"]), {}, co.rep, co.run, co)
    warn = [c for c in res["checks"] if c["id"] == "colab.session"]
    assert warn and warn[0]["state"] == "warning" and warn[0]["blocking"] is False
    assert _orphan_calls(d) == []


def test_the_dashboard_card_shows_the_orphan_as_a_warning(tmp_path, monkeypatch):
    """The card must not offer a Stop it cannot honour silently: the summary says who can."""
    sys.path.insert(0, str(L / "webui"))
    import dashboard as D
    res = {"ok": True, "state": "SESSION_ONLY", "healthy": False, "url": "https://h.example.org",
           "orphan": True, "session": None, "gpu": "L4",
           "summary": "a Colab L4 session is running, controlled from another machine; this machine cannot reach into it"}
    card = D.compose_target("colab", res, None, {}, None, 0.0)
    assert card["state"] == "stranded"                       # never "down": it bills
    assert card["orphan"] is True
    assert any("another machine" in w for w in card["warnings"])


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
