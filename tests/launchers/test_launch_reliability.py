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
