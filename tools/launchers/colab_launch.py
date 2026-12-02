#!/usr/bin/env python3
"""One-click VisoSwap GPU backend on Google Colab (provisioning included).

    colab_launch.py              obtain/reuse a T4 session, set up, start, print the URL
    colab_launch.py --setup      provision (session, deps, repo, models, tunnel config); do not start
    colab_launch.py --status     session + remote processes + public health
    colab_launch.py --restart    restart uvicorn + tunnel inside the SAME session
    colab_launch.py --logs       tail uvicorn / tunnel logs
    colab_launch.py --down       the ONLY way a session is stopped (asks first)
    colab_launch.py --dry-run    show what would happen; nothing mutating runs

Config: ~/.visoswap/colab.env (CF_TUNNEL_TOKEN, VISOSWAP_HOSTNAME, COLAB_SESSION=l4, COLAB_GPU=L4,
VISOSWAP_REF=master, COLAB_BIN). See docs/launchers.md.
"""
from __future__ import annotations

import argparse
import base64
import contextlib
import json
import os
import re
import shutil
import sys
import tempfile
import threading
import time
import uuid
from pathlib import Path
from typing import Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import vs_cf  # noqa: E402
import vs_colab_adopt  # noqa: E402
import vs_preflight as P  # noqa: E402
import vs_remote  # noqa: E402
from vs_common import (REPO_URL, read_relay_line, LaunchError, Reporter, Runner, append_history, common_args, confirm,  # noqa: E402
                       fetch_health, history_record, can_prompt, load_config, make_reporter, normalize_host, save_url,
                       target_lock, visoswap_home, wait_until, write_private,
                       check_config_extra_models)

REMOTE_REPO = "/content/visoswap"
REMOTE_TOKEN = "/content/cf_token"
# Worst case inside START: cloudflared 3 x 105 s, backend wait 240 s, two tunnel tries of 120 s. Keep this above it.
START_TIMEOUT_S = 1000
JOB_POLL_S = 20                # how long one poll waits on the VM for a detached job (deps, models, start)
EXEC_WALL_S = 240               # hard cap on one blocking exec: a hung call must become a retryable drop, not silence
JOB_EXEC_S = 45                # a lost `colab exec` costs this plus 60 s, so keep it short
REMOTE_API_KEY = "/content/api_key"      # VISOSWAP_API_KEY for uvicorn; no file = auth off
API_KEY_BAD = re.compile(r'[\s;,"\\]')
# Measured on ~/.config/colab-cli/colab.log (69 x 503, 14 x 200): a 503 already parks the request for a
# median of 31 s inside the client call, while a 200 answers in a median of 4 s. The old extra 30 s sleep
# made the real cadence about 52 s, so a capacity window that opened and closed in seconds was missed.
# Try often instead: the retry itself is the expensive part, the gap need not be.
RETRY_INTERVAL_S = 5
RETRY_MAX_INTERVAL_S = 20    # only a long streak slows down, to stop hammering an API that is not yielding
# "timed out" is our own wall-clock cap firing: the call is transport-broken, not the step's result, so retry.
LOST_CONNECTION = re.compile(r"Connection was lost|ConnectionError|RemoteDisconnected|Kernel is not responding|\[timed out\]", re.I)
POLL_DROPS = 5                 # marker-less replies in a row before a polled step gives up (one dropped exec is routine)
WORK_DROPS = 8                 # deps and models: their calls are short, and one new VM lost two in a row; about 15 min of silence
DEPS_LIMIT_S = 40 * 60
DEPS_STALL_S = 10 * 60         # the install log has not grown for this long
HEARTBEAT_S = 60
REFUSED = "Colab refused the assignment: too many active sessions, or a temporary usage or capacity limit"
NO_SESSIONS = "No active sessions found on server"
LISTING_TRIES = 3              # `colab sessions` attempts before the list counts as unknown
LISTING_GAP_S = 5
LISTING_UNKNOWN = "could not list Colab sessions: "
LISTING_NEXT = ("check the network and run `colab sessions` in a terminal; while the list is unknown the launcher "
                "neither requests a GPU nor claims there is none")
DEFAULT_GPU = "L4"       # L4 burns compute units while it exists (see `colab usage`); T4 is the cheaper option (--gpu T4)


# ----------------------------------------------------------------- pure logic
def _dur(seconds: float) -> str:
    m, s = divmod(int(max(0, seconds)), 60)
    return f"{m}m{s:02d}s" if m else f"{s}s"


def parse_sessions(out: str) -> List[Dict[str, str]]:
    """`[t4] gpu-t4-s-usw4b0-... | Hardware: T4 | Shape: Standard | Variant: GPU` -> dicts."""
    res = []
    for line in out.splitlines():
        m = re.match(r"\s*\[([^\]]+)\]\s*(\S+)\s*(.*)", line)
        # a real session row has "| Hardware: ..." fields; the CLI also prints status lines with a
        # "[colab]" prefix ("[colab] No active sessions found on server.") that are not sessions
        if not m or "|" not in m.group(3):
            continue
        hw = re.search(r"Hardware:\s*([^|]+)", m.group(3))
        res.append({"name": m.group(1), "id": m.group(2), "hardware": hw.group(1).strip() if hw else ""})
    return res


def listing_valid(rc: int, out: str) -> bool:
    """A `colab sessions` answer is only a listing when it says so: a crash, a network error or a timeout must never
    read as 'no sessions' (that would request a second GPU, or report NO_SESSION while one bills)."""
    if rc != 0:
        return False
    return bool(parse_sessions(out)) or NO_SESSIONS in out

class SessionListingError(LaunchError):
    """`colab sessions` could not be read. The list is *unknown* — not empty."""

ORPHAN_NAME = "?"          # the CLI's marker for a session it has no local record for: it cannot exec/stop it

def is_orphan(session: Dict[str, str]) -> bool:
    return session.get("name") == ORPHAN_NAME

def retry_delay(attempt: int) -> int:
    """Seconds to wait before attempt N+1, measured from the END of attempt N.

    A 503 already blocks for about 31 s inside the request (the server parks it in its capacity queue),
    so the loop adds only a small gap: total cadence is what matters, and a full interval on top of a
    31 s wait only hides the short windows capacity actually opens in. Widen once a streak shows this
    account is not getting a slot, so a long wait does not hammer the API.
    """
    if attempt <= 3:
        return RETRY_INTERVAL_S
    if attempt <= 9:
        return RETRY_INTERVAL_S * 2
    return RETRY_MAX_INTERVAL_S

def choose_session(sessions: List[Dict[str, str]], wanted: str) -> Dict[str, str]:
    """Returns {'action': 'reuse'|'create'|'adopt'|'orphan'|'abort', 'session': name, 'why': ...}. Never 'create'
    when one exists, and never returns '?' as a session name: such a row is claimed by endpoint, not by name."""
    for s in sessions:
        if s["name"] == wanted and not is_orphan(s):     # '?' is the CLI's marker, never a usable name
            return {"action": "reuse", "session": wanted}
    if len(sessions) == 1 and not is_orphan(sessions[0]):
        return {"action": "reuse", "session": sessions[0]["name"], "why": f"adopting the only existing session '{sessions[0]['name']}'"}
    if not sessions:
        return {"action": "create", "session": wanted}
    if all(is_orphan(s) for s in sessions):
        # The GPU runs, but no CLI on this machine can reach into it. It can be adopted: the assignment carries
        # its own proxy token, so writing a session record by endpoint makes it usable and allocates nothing.
        # That is strictly better than asking for a second GPU (impossible while this one is held) or giving up
        # on units already being spent.
        return {"action": "adopt", "session": wanted, "sessions": sessions,
                "hardware": sessions[0].get("hardware") or "",
                "endpoint": sessions[0].get("id") or "",
                "why": f"a Colab {sessions[0].get('hardware') or 'GPU'} is assigned but this machine has no record of it; adopting it (allocates nothing)"}
    return {"action": "abort", "session": wanted,
            "why": f"{len(sessions)} sessions exist and none is named '{wanted}'"}

def orphan_error(d: Dict[str, str]) -> LaunchError:
    """The one message for a session another machine started: it bills, and nothing here can drive it."""
    hw = d.get("hardware") or "GPU"
    return LaunchError(
        f"a Colab {hw} GPU is running, but this machine cannot control it (it was started on another machine, or this "
        "machine lost its record)",
        "use the machine that started it, or end it in Colab in the browser (Runtime > Manage sessions), then launch again")


def plan_steps(probe: dict, public_healthy: bool, restart: bool, ref_given: bool, setup_only: bool) -> List[str]:
    """Which remote steps to run. Every step re-checks, so extra steps are cheap but this keeps launches fast."""
    if not (restart or ref_given or setup_only):
        if public_healthy:
            return []
        if probe.get("health") and probe.get("tunnel"):   # up on the VM: do not checkout/kill anything, just wait for the public URL
            return []
    steps = []
    if probe.get("deps_missing") or "onnxruntime" in probe.get("deps_missing", []):
        steps.append("deps")
    steps.append("repo")
    steps.append("models")
    if not setup_only:
        steps.append("start")
    return steps


def exec_cmd(exe: str, session: str, script: Path, timeout: int) -> list:
    return [exe, "exec", "-s", session, "-f", str(script), "--timeout", str(timeout)]


def new_cmd(exe: str, session: str, gpu: str) -> list:
    return [exe, "new", "-s", session, "--gpu", gpu]


def markers(out: str, step: str):
    """-> (ok, fail_reason)"""
    if f"VS_OK {step}" in out:
        return True, ""
    m = re.search(r"VS_FAIL \S+ (.*)", out)
    return False, (m.group(1) if m else "no completion marker (timeout or crash); see output above")


def auth_problem(out: str) -> bool:
    low = out.lower()
    return any(w in low for w in ("not logged in", "oauth", "credential", "authentication", "login required", "invalid_grant",
                                  "reauth", "authorization code", "visit this url", "eoferror", "aborted!"))


# ----------------------------------------------------------------- impure
class Colab:
    def __init__(self, cfg, rep: Reporter, run: Runner, sleep=time.sleep, clock=time.time, health=fetch_health):
        self.cfg, self.rep, self.run, self.sleep, self.clock, self.health = cfg, rep, run, sleep, clock, health
        self.exe = cfg.get("COLAB_BIN") or shutil.which("colab") or str(Path.home() / ".local/bin/colab")
        self.gpu = (cfg.get("COLAB_GPU") or DEFAULT_GPU).upper()
        self.session = cfg.get("COLAB_SESSION") or self.gpu.lower()
        self.ref = cfg.get("VISOSWAP_REF") or "master"
        self.stage = ""                      # fixed word for the part of the run in progress (launch history)
        self.held: Optional[str] = None      # set once this run knows a session exists (it bills until --down)
        self._listing_error = ""             # why the last `sessions` attempt was unknown
        self.heartbeat_s, self._drops = HEARTBEAT_S, 0

    # The CLI retries a capacity failure *inside* one `colab new` (COLAB_CLI_ASSIGN_RETRIES=3, exponential
    # backoff from COLAB_CLI_RETRY_BACKOFF=10s), so a single call can sit there for 10+20+40s while this
    # launcher's own loop waits for it and reports nothing. Measured: "Assignment request failed; retrying
    # in 40s". One attempt per process, so the loop here decides the cadence and can re-check for a session
    # between tries -- which also means a GPU that appears mid-wait is adopted instead of missed.
    CLI_ENV = {"COLAB_CLI_ASSIGN_RETRIES": "0", "COLAB_CLI_RETRY_BACKOFF": "0"}

    def c(self, *args, mutating=False, timeout=120):
        # Runner merges `env` over os.environ, so only the retry knobs are added, never a bare dict.
        r = self.run.run([self.exe, *args], mutating=mutating, timeout=timeout,
                         env=self.CLI_ENV if args[:1] == ("new",) else None)
        if r.rc == 127:
            raise LaunchError("colab CLI not found", "uv tool install google-colab-cli  (or set COLAB_BIN), then run `colab usage` once to log in")
        if r.rc != 0 and auth_problem(r.out):
            raise LaunchError("Colab CLI is not logged in", "run in a terminal: " + P.COLAB_LOGIN)
        return r

    def sessions(self) -> List[Dict[str, str]]:
        """The server's sessions, or SessionListingError. Never `[]` because the call failed."""
        last = ""
        for i in range(LISTING_TRIES):
            r = self.c("sessions")          # raises for a missing CLI / a logged-out CLI, as before
            if listing_valid(r.rc, r.out):
                return parse_sessions(r.out)
            last = ((r.out.strip().splitlines() or [""])[-1] or f"exit {r.rc}")[:120]
            if i < LISTING_TRIES - 1:
                self.rep.log(f"sessions listing attempt {i + 1} failed ({last}); retrying in {LISTING_GAP_S}s")
                self.sleep(LISTING_GAP_S)
        raise SessionListingError(LISTING_UNKNOWN + last, LISTING_NEXT)

    def adopt(self, endpoint: str, name: str) -> dict:
        """Claim an existing server-side runtime as a local session (allocates nothing, spends no units).

        Runs vs_colab_adopt.ADOPT_SRC with the interpreter that owns the `colab` script: the only one with
        `colab_cli` importable here, and the one `colab` itself uses to read the store back.
        """
        if self.run.dry_run:
            self.rep.log(f"[dry-run] would adopt the existing Colab runtime {endpoint} as session '{name}'")
            return {"ok": True, "summary": "dry run", "endpoint": endpoint, "name": name}
        d = Path(tempfile.mkdtemp(prefix="visoswap-adopt-"))
        f = d / "adopt_session.py"
        try:
            f.write_text(vs_colab_adopt.ADOPT_SRC)
            os.chmod(f, 0o600)
            r = self.run.run([vs_colab_adopt.python_for(self.exe), str(f), endpoint, name],
                             mutating=True, timeout=120)
        finally:
            shutil.rmtree(d, ignore_errors=True)
        got = vs_colab_adopt.parse_result(r.out)
        if not got["ok"]:
            raise LaunchError("could not adopt the existing Colab runtime: " + got.get("error", "unknown error"),
                              "it may have expired; run `colab sessions` to check, then launch again")
        return got

    def claim(self) -> Optional[str]:
        """Adopt whatever `choose_session` found, in place. None when there is nothing to adopt."""
        d = self._choose()
        if not d or d["action"] != "adopt":
            return None
        self.rep.step(d.get("why") or "adopting the existing Colab runtime")
        got = self.adopt(d["endpoint"], self.session)
        self.session = got.get("name") or self.session
        hw = got.get("accelerator") or d.get("hardware") or "GPU"
        self.rep.log(f"adopted {hw} session '{self.session}' -> {got.get('endpoint')} (nothing allocated, no compute units spent)")
        if self.gpu and hw and self.gpu.upper() not in str(hw).upper():
            self.rep.log(f"note: the adopted runtime is {hw}, not {self.gpu}; using it as is (--down first to change GPU)")
        return self.session

    def claim_decided(self, d: Dict[str, str]) -> Dict[str, str]:
        """Settle an `adopt` decision from a write path (launch, restart, down, logs): absorb it into `reuse`.

        Reads (`check`, `status`) must NOT call this: reporting that a GPU is running untracked has to stay a
        read-only observation, or a dashboard poll would rewrite the CLI store.
        """
        if d.get("action") != "adopt":
            return d
        self.rep.step(d.get("why") or "adopting the existing Colab runtime")
        got = self.adopt(d["endpoint"], self.session)
        self.session = got.get("name") or self.session
        hw = got.get("accelerator") or d.get("hardware") or "GPU"
        self.rep.log(f"adopted {hw} session '{self.session}' (nothing allocated, no compute units spent)")
        if self.gpu and hw and self.gpu.upper() not in str(hw).upper():
            self.rep.log(f"note: the adopted runtime is {hw}, not {self.gpu}; using it as is (--down first to change GPU)")
        return {"action": "reuse", "session": self.session, "hardware": hw, "endpoint": got.get("endpoint")}

    def _choose(self) -> Optional[Dict[str, str]]:
        """`choose_session` over a fresh listing; None when the listing itself is unknown."""
        try:
            return choose_session(self.sessions(), self.session)
        except SessionListingError as exc:
            self._listing_error = str(exc)
            return None

    def ensure_session(self, max_wait: int) -> str:
        sess = self.sessions()
        d = self.claim_decided(choose_session(sess, self.session))
        if d["action"] == "adopt":       # claim failed to settle it; never ask for a second GPU over a held one
            raise orphan_error(d)
        if d["action"] == "abort":
            raise LaunchError(d["why"], "set COLAB_SESSION in ~/.visoswap/colab.env to the session to use; the launcher never creates a second one")
        if d["action"] == "reuse":
            self.session = d["session"]
            self.rep.log(d.get("why") or f"reusing session '{self.session}'")
            hw = next((s["hardware"] for s in sess if s["name"] == self.session), "")
            if hw and self.gpu.lower() not in hw.lower():
                self.rep.log(f"note: the existing session has {hw}, not {self.gpu}; reusing it as is (it is never replaced; --down first to change GPU)")
            return self.session
        self.rep.step(f"no session: requesting a {self.gpu} (retrying every {RETRY_INTERVAL_S}s for up to {max_wait // 60} min; GPU capacity is often 'Service Unavailable')")
        if self.run.dry_run:
            self.rep.log("[dry-run] would run: " + " ".join(new_cmd(self.exe, self.session, self.gpu)))
            return None
        u = P.parse_usage(self.c("usage").out) or {}
        if u:
            rate = f", current usage rate {u['rate']:.2f}/hr" if u.get("rate") is not None else ""
            self.rep.log(f"Colab compute units: {u['balance']:.2f}{rate}. A {self.gpu} session burns units for as long as it exists (see `colab usage`); --down ends it.")
            if u["balance"] <= 0 and self.gpu != "T4":
                raise LaunchError(f"no compute units left: Colab will not assign a {self.gpu} without them",
                                  "use the free-tier GPU instead: --gpu T4 (availability is not guaranteed), or buy compute units")
        t0, n = self.clock(), 0
        while True:
            n += 1
            # a failed-looking `new` may have succeeded: always re-check first
            d = self._choose()
            if d is None:
                self._wait_on_unknown_listing(n, t0, max_wait)
                continue
            d = self.claim_decided(d)
            if d["action"] != "create":
                self.rep.log(f"session available after {n - 1} attempt(s)")
                return self.session
            r = self.c("new", "-s", self.session, "--gpu", self.gpu, mutating=True, timeout=300)
            why = re.search(r"Service Unavailable|Backend rejected[^\n]*|quota[^.\n]*|[A-Za-z]*Error[^|\n]*", r.out)
            # A 412 means a real assignment is in the way (stop it). A 503 is capacity that may open next
            # second. Both used to print the CLI's generic "too many active sessions or capacity" line, which
            # reads as terminal and hides which of the two happened -- so name the one actually received.
            # With the CLI's own retries off, a capacity failure now escapes as a traceback ending in
            # "ColabRequestError: ... Service Unavailable", not as the friendly "Allocation refused" line,
            # so match the exception text too. Order matters: 412 is a real assignment, 503 is capacity.
            if re.search(r"Allocation refused|precondition failed|TooManyAssignments|\b412\b", r.out):
                refused = REFUSED
            elif re.search(r"Service Unavailable|\b503\b", r.out, re.I):
                refused = "no capacity for a " + self.gpu + " right now (HTTP 503); retrying"
            else:
                refused = ""
            # The list after `new` decides what happened. Unknown is not "assigned" and is not a reason for a second
            # `new`: wait for a valid listing first.
            d = self._choose()
            if d is None:
                self._wait_on_unknown_listing(n, t0, max_wait)
                continue
            if re.search(r"rejected accelerator|quota or entitlement", r.out, re.I) and d["action"] == "create":
                # a permanent refusal for this account/GPU, not a capacity blip: retrying for 30 minutes cannot help
                raise LaunchError(f"Colab refused a {self.gpu} for this account: " + (why.group(0)[:160] if why else "quota or entitlement"),
                                  "try --gpu T4 (free tier) or check your compute units / Colab plan")
            d = self.claim_decided(d)
            if d["action"] != "create":
                self.rep.log(f"attempt {n}: {self.gpu} assigned")
                return self.session
            self.rep.log(f"attempt {n}: {refused or why.group(0) if refused or why else (r.out.splitlines() or ['no output'])[-1][:80]}")
            self._check_max_wait(t0, max_wait)
            delay = retry_delay(n)
            self.rep.log(f"attempt {n}: next try in {delay}s")
            self.sleep(delay)

    def _check_max_wait(self, t0: float, max_wait: int):
        if self.clock() - t0 + RETRY_INTERVAL_S > max_wait:
            raise LaunchError(f"no {self.gpu} became available within {max_wait // 60} min",
                              "retry later, raise --max-wait, or try the other GPU (--gpu T4 / --gpu L4); capacity is often short at peak hours")

    def _wait_on_unknown_listing(self, n: int, t0: float, max_wait: int):
        """The list could not be read: say so, wait, and request nothing (a `new` here could be a second GPU)."""
        self.rep.log(f"attempt {n}: {self._listing_error or LISTING_UNKNOWN.strip()}; "
                     "waiting without requesting a GPU while the session list is unknown")
        self._check_max_wait(t0, max_wait)
        self.sleep(RETRY_INTERVAL_S)

    def _remote_cfg(self, cfg: dict) -> dict:
        base = dict(repo_dir=REMOTE_REPO, token_file=REMOTE_TOKEN, api_key_file=REMOTE_API_KEY, ref=self.ref, repo_url=REPO_URL, subset="default",
                    restart=False, restart_tunnel=False, profile=None, concurrency=None, extra_models=None, wait=240, which=["uvicorn", "tunnel"], lines=60)
        base.update(cfg)
        return base

    def remote(self, name: str, script: str, timeout: int, **cfg) -> str:
        base = self._remote_cfg(cfg)
        d = Path(tempfile.mkdtemp(prefix="visoswap-colab-"))
        f = d / f"{name}.py"
        try:
            f.write_text(vs_remote.render(script, **base))
            os.chmod(f, 0o600)
            # `--timeout` is an *idle* timeout, so a step that blocks without printing (a git fetch, a wedged
            # kernel channel) outlives every deadline inside it and the whole launch sits there: observed as
            # 10+ minutes of "still waiting for the VM", with the retry loop above unable to fire because the
            # call never returned. Cap the wall clock well below the step's own budget so a hang becomes a
            # dropped call -- which the caller already knows how to retry -- instead of silence.
            wall = min(timeout, EXEC_WALL_S) + 60
            r = self.c(*exec_cmd("", self.session, f, timeout)[1:], mutating=name not in ("probe", "logs"), timeout=wall)
        finally:
            shutil.rmtree(d, ignore_errors=True)
        if r.skipped:
            return ""
        for line in r.out.splitlines()[-25:]:
            if name not in ("probe", "logs", "start") and line.strip():      # start() logs its own new lines
                self.rep.log(line[:200])
        return r.out

    def probe(self, attempts: int = 3) -> dict:
        # read-only, so retried: `colab exec` often drops with "Connection was lost" or a 503 from the kernel proxy
        for i in range(attempts):
            out = self.remote("probe", vs_remote.PROBE, 120)
            m = re.search(r"VS_PROBE (\{.*\})", out)
            if m or self.run.dry_run or i == attempts - 1:
                break
            self.rep.log(f"probe attempt {i + 1} failed ({(out.strip().splitlines() or ['no output'])[-1][:80]}); retrying")
            self.sleep(10)
        if not m:
            raise LaunchError("could not query the Colab session: " + (out[-200:] or "no output"),
                              "the runtime may be disconnected; run `colab status -s %s` and consider --restart" % self.session)
        return json.loads(m.group(1))

    @contextlib.contextmanager
    def _heartbeat(self, name: str):
        """A blocking step prints nothing until it returns: say that the launcher is still waiting."""
        done = threading.Event()
        t0 = time.monotonic()

        def beat():
            while not done.wait(self.heartbeat_s):
                self.rep.log(f"{name}: still waiting for the VM ({_dur(time.monotonic() - t0)})")
        th = threading.Thread(target=beat, daemon=True)
        th.start()
        try:
            yield
        finally:
            done.set()
            th.join(5)

    def step(self, name: str, script: str, timeout: int, **cfg):
        if name == "start":
            out = self._start(script, timeout, **cfg)
        else:
            # `colab exec` drops with "Connection was lost" mid-call -- routine on a fresh VM, and the step
            # then returned no marker and failed the whole launch after one try. Every step is idempotent,
            # so re-run the same script; only after `drops` silent calls in a row is the runtime really gone.
            out, dead = "", 0
            while True:
                with self._heartbeat(name):
                    out = self.remote(name, script, timeout, **cfg)
                if self.run.dry_run or re.search(rf"VS_(OK|FAIL) {name}\b", out):
                    break
                last = (out.strip().splitlines() or ["no output"])[-1][:100]
                conn = LOST_CONNECTION.search(out) or re.search(r"503|Service Unavailable", out, re.I)
                if dead >= WORK_DROPS:
                    raise LaunchError(f"lost contact with the Colab runtime during '{name}' ({last})",
                                      "the VM may still be running this step: run `colab status -s %s`, or Start again "
                                      "(every step is idempotent) / Stop to release the GPU" % self.session)
                dead += 1
                self.rep.log(f"{name}: no answer from the VM ({dead}/{WORK_DROPS}): {last}")
                if not conn and dead > 1:
                    break               # not a transport problem: retrying cannot help, the marker really failed
                self.sleep(10)
        if self.run.dry_run:
            return out
        ok, why = markers(out, name)
        if not ok:
            if name == "start":
                self._show_start_log()
            raise LaunchError(f"remote step '{name}' failed: {why}", f"see `colab_launch.py --logs`, then re-run (every step is idempotent)")
        return out

    def _start(self, script: str, limit: int, **cfg) -> str:
        """Run START as a detached job on the VM and watch it with short execs. A lost exec is just polled again: the
        run id stops a second job. -> everything the job printed, ending with its VS_OK / VS_FAIL marker."""
        job = base64.b64encode(vs_remote.render(script, **self._remote_cfg(cfg)).encode()).decode()
        run_id, t0, seen, acked, self._drops = uuid.uuid4().hex, self.clock(), [], False, 0
        while True:
            try:
                out = self._poll("start", vs_remote.START_RUN, JOB_EXEC_S, run_id=run_id, job=job, poll=JOB_POLL_S, seen=len(seen))
            except LaunchError as exc:
                self._show_start_log()
                what = "lost contact while the backend was starting" if acked else "the VM never confirmed that startup began"
                raise LaunchError(f"remote step 'start' failed: {what} ({POLL_DROPS} calls without an answer)", exc.next_action)
            if self.run.dry_run:
                return out
            if out is not None:
                if not acked:
                    acked = True
                    self.rep.log("start: the VM confirmed that startup began")
                for line in out.splitlines():
                    if line.startswith("VS_LINE "):
                        seen.append(line[len("VS_LINE "):])
                        self.rep.log(seen[-1][:200])
                end = re.search(r"^VS_(OK|FAIL) start\b.*$", out, re.M)
                if end:
                    return "\n".join(seen + [end.group(0)])
            if self.clock() - t0 > limit:
                self._show_start_log()
                raise LaunchError(f"remote step 'start' failed: no result after {int(limit // 60)} min",
                                  "see `colab_launch.py --logs start`, then launch again (every step is idempotent)")
            if out is not None:
                self.sleep(3)

    def _show_start_log(self):
        """Best effort: how far START got on the VM, shown now because the VM is gone once it is stopped."""
        try:
            out = self.remote("logs", vs_remote.LOGS, 90, which=["start"], lines=20)
            for line in out.splitlines()[-22:]:
                if line.strip() and not line.startswith("VS_"):
                    self.rep.log("VM " + line[:200])
        except Exception:
            pass

    def _poll(self, name: str, script: str, timeout: int, drops: int = POLL_DROPS, **cfg) -> Optional[str]:
        """One short exec of a polled remote job. None = the reply carried no marker (dropped exec); after
        `drops` of those in a row the runtime is treated as lost."""
        with self._heartbeat(name):            # a lost exec is silent until it times out
            out = self.remote(name, script, timeout, **cfg)
        if self.run.dry_run or re.search(rf"VS_(OK|FAIL|PENDING) {name}\b", out):
            self._drops = 0
            return out
        self._drops += 1
        last = (out.strip().splitlines() or ["no output"])[-1][:100]
        if self._drops >= drops:
            self._drops = 0
            raise LaunchError(f"lost contact with the Colab runtime during '{name}' ({last})",
                              "the job keeps running on the VM if it is alive: launch again to pick it up, or Stop to release the GPU")
        self.rep.log(f"{name}: no answer from the VM ({self._drops}/{drops}): {last}")
        self.sleep(10)
        return None

    def deps(self, limit: int = DEPS_LIMIT_S, stall: int = DEPS_STALL_S):
        """Install dependencies as a detached remote job, watched with short execs. Fails early when its log stops moving."""
        t0 = self.clock()
        start, self._drops = True, 0
        while True:
            out = self._poll("deps", vs_remote.DEPS, JOB_EXEC_S, WORK_DROPS, poll=JOB_POLL_S, start=start, kill=False)
            quiet, why = 0, ""
            if out is not None:
                start = False
                if self.run.dry_run or "VS_OK deps" in out:
                    return
                m = re.search(r"VS_PENDING deps (\d+) ?(.*)", out)
                if not m:
                    raise LaunchError(f"remote step 'deps' failed: {markers(out, 'deps')[1]}",
                                      "see the 'deps' log, then launch again (every step is idempotent)")
                quiet = int(m.group(1))
                self.rep.log(f"deps: {_dur(self.clock() - t0)} | {m.group(2).strip()[:140] or 'starting'}"
                             + (f" | no new output for {_dur(quiet)}" if quiet >= 120 else ""))
            if quiet >= stall:
                why = f"dependency install printed no output for {quiet // 60} min"
            elif self.clock() - t0 > limit:
                why = f"dependency install is still running after {limit // 60} min"
            if why:
                self.remote("deps", vs_remote.DEPS, 90, poll=0, start=False, kill=True)
                raise LaunchError(why + " (stopped the install on the VM)",
                                  "see the 'deps' log; launch again, or Stop to release the GPU")

    def models(self, limit: int = 3300, extra_models=None):
        """Model download runs as a detached remote job; poll it with short execs until it reports OK/FAIL."""
        t0 = self.clock()
        self._drops, start, said = 0, True, t0
        while True:
            out = self._poll("models", vs_remote.MODELS, JOB_EXEC_S, WORK_DROPS, poll=JOB_POLL_S, start=start, extra_models=extra_models)
            if out is not None:
                start = False                  # the job exists: a later poll must report how it ended, not run it again
                if self.run.dry_run or "VS_OK models" in out:
                    return
                if "VS_PENDING models" not in out:
                    ok, why = markers(out, "models")
                    raise LaunchError(f"remote step 'models' failed: {why}", "see /content/models.log via --logs; re-run (the download resumes)")
            if self.clock() - t0 > limit:
                raise LaunchError("model download is still running after %d min" % (limit // 60), "re-run the launcher; the download continues on the VM")
            if out is not None and self.clock() - said >= 60:          # the phone keeps only the last 200 lines
                said = self.clock()
                self.rep.log(f"models: still downloading ({_dur(said - t0)})")

    def stop_session(self):
        """The ONLY place that builds a `stop` command. Reached only via --down."""
        return self.c("stop", "-s", self.session, mutating=True)

    def _upload_secret(self, value: str, remote: str, what: str):
        d = Path(tempfile.mkdtemp(prefix="visoswap-tok-"))
        f = d / Path(remote).name
        try:
            fd = os.open(f, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "w") as fh:
                fh.write(value)
            r = self.c("upload", str(f), remote, "-s", self.session, mutating=True, timeout=120)
            if r.rc != 0 and not r.skipped:
                raise LaunchError(f"could not upload the {what}: " + r.out[:150], "retry")
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def upload_token(self, token: str):
        self._upload_secret(token, REMOTE_TOKEN, "tunnel token")

    def upload_api_key(self, key: str):
        self._upload_secret(key, REMOTE_API_KEY, "API key")


def billing_note(exc: LaunchError, session: Optional[str]) -> str:
    """The launcher never stops a session on failure (a GPU is hard to get), so say that it is still costing."""
    if not session:
        return exc.next_action
    note = f"GPU session '{session}' is still running and uses compute units: launch again to retry, or press Stop (--down) to release it."
    return f"{exc.next_action}. {note}" if exc.next_action else note


def saved_url() -> Optional[str]:
    f = visoswap_home() / "colab_url"
    return f.read_text().strip() if f.is_file() else None


def resolve_url(cfg, probe: dict) -> Optional[str]:
    """One resolver for launch / restart / status: env hostname, else the VM's existing token (older manual
    setup) with the documented default hostname, else the last saved URL."""
    u = public_url(cfg)
    if u:
        return u
    if probe.get("token_file"):
        return "https://" + vs_cf.DEFAULT_HOSTNAMES["colab"]
    return saved_url()


def public_url(cfg) -> Optional[str]:
    h = normalize_host(cfg.get("VISOSWAP_HOSTNAME", ""))
    return f"https://{h}" if h else None


def load_api_key(args, cfg, rep) -> Optional[str]:
    """--api-key-file PATH (or VISOSWAP_API_KEY_FILE in colab.env): the key for VISOSWAP_API_KEY. The value is
    registered with the redactor at once and only ever travels as a 600 file. None = no key requested."""
    p = getattr(args, "api_key_file", None) or cfg.get("VISOSWAP_API_KEY_FILE")
    if not p:
        return None
    f = Path(p).expanduser()
    try:
        if f.stat().st_mode & 0o077:
            raise LaunchError(f"{f} is readable by other users", f"chmod 600 {f}")
        key = f.read_text().strip()
    except OSError as e:
        raise LaunchError(f"cannot read the API key file {f}: {e.strerror}", "create it (mode 600) or drop --api-key-file")
    if key:
        rep.redact.add(key)
    if not key or not key.isascii() or not key.isprintable() or API_KEY_BAD.search(key):
        raise LaunchError(f"the API key in {f} is empty or has spaces, ; , \" or \\ (the backend refuses those)",
                          "use printable ASCII without those characters")
    return key


def apply_api_key(args, cfg, rep, co: "Colab") -> dict:
    """Upload or remove the key before (re)starting uvicorn. Returns START cfg extras; changes force a restart."""
    if getattr(args, "no_api_key", False):
        rep.log("API key: removing it from the VM; the backend restarts without auth")
        return {"api_key_remove": True}
    key = load_api_key(args, cfg, rep)
    if key is None:
        return {}
    co.upload_api_key(key)
    rep.log(f"API key uploaded to {REMOTE_API_KEY} (mode 600); the backend restarts with VISOSWAP_API_KEY set")
    return {"api_key_set": True}


def auth_state(url: str) -> str:
    from vs_common import http_get
    try:
        with http_get(url.rstrip("/") + "/api/health", timeout=10) as r:
            return str(json.loads(r.read(4096)).get("auth", "unknown"))
    except Exception:
        return "unknown"


def health_state(url: str, field: str) -> str:
    from vs_common import http_get
    try:
        with http_get(url.rstrip("/") + "/api/health", timeout=10) as r:
            return str(json.loads(r.read(4096)).get(field, "unknown"))
    except Exception:
        return "unknown"


def check_auth(url: str, extra: dict, rep, probe=None):
    want = "required" if extra.get("api_key_set") else "off" if extra.get("api_key_remove") else None
    if not want or not url:
        return
    got = (probe or auth_state)(url)
    if got != want:
        raise LaunchError(f"backend reports auth '{got}', expected '{want}'", "run --restart, then check --logs uvicorn")
    rep.log(f"auth: {got} (confirmed via {url}/api/health)")
    # API only is a promise about the browser surface; check it, do not assume the
    # restart picked up the setting.
    if extra.get("webui") is False:
        mode = health_state(url, "webui")
        if mode != "off":
            raise LaunchError(f"backend reports web UI '{mode}', expected 'off'",
                              "run --restart; the VM keeps serving the old process otherwise")
        rep.log(f"web UI: off (confirmed via {url}/api/health)")


def settings_overrides(args, cfg) -> dict:
    """Explicit settings only (flags beat colab.env); None = keep what the VM already runs with."""
    conc = args.concurrency if args.concurrency is not None else (cfg.get("GENERATION_CONCURRENCY") or None)
    if isinstance(conc, str) and conc.lower() != "auto":
        conc = int(conc) if conc.isdigit() else None
    prof = args.profile if args.profile is not None else {"1": True, "0": False}.get(cfg.get("VISOSWAP_PROFILE", ""))
    extra = args.extra_models if args.extra_models is not None else (cfg.get("VISOSWAP_EXTRA_MODELS") or None)
    flag = getattr(args, "webui", None)
    webui = flag if flag is not None else {"on": True, "off": False}.get(cfg.get("VISOSWAP_WEBUI", ""))
    return {"concurrency": conc, "profile": prof, "extra_models": extra, "webui": webui}


def preflight(args, cfg, rep, run, co: Colab):
    fixers = {"colab.login": lambda: run.interactive([co.exe, "usage"])}
    return P.resolve(lambda: P.colab_checks({**cfg, "COLAB_BIN": co.exe}, run), fixers, can_prompt(args), rep, args.dry_run)


def check(args, cfg, rep, run, co: Colab) -> dict:
    """Read-only (runner is in readonly mode): login state, units, session, token-on-VM."""
    checks = P.colab_checks({**cfg, "COLAB_BIN": co.exe}, run)
    vm = None
    if all(c.good for c in checks if c.id in ("colab.cli", "colab.login")) and any(c.id == "colab.login" for c in checks):
        d = choose_session(co.sessions(), co.session)
        if d["action"] in ("orphan", "adopt"):
            hw = d.get("hardware") or "GPU"
            checks.append(P.Check("colab.session", "Colab session", "warning",
                                  f"a {hw} GPU is assigned but nothing tracks it; it bills while it exists",
                                  fix="run the launcher (or Hold GPU) to adopt it, or end it in Colab > Manage sessions",
                                  blocking=False))
        elif d["action"] == "reuse":
            co.session = d["session"]
            probe = co.probe()
            vm = bool(probe.get("token_file"))
            checks.append(P.Check("colab.session", "Colab session", "ok", f"'{co.session}' ({probe.get('gpu') or 'no GPU'})", blocking=False))
        else:
            checks.append(P.Check("colab.session", "Colab session", "missing", "no session yet; launch requests a GPU (retries, up to --max-wait)", blocking=False))
    checks.append(P.cloudflare_check("colab", cfg, vm))
    return P.summarize(checks)


GOOGLE_LOGIN_HOSTS = ("accounts.google.com",)


def safe_login_url(text: str) -> str:
    """First https URL in the CLI output, only if it points at Google's sign-in host (it is rendered as a link in the UI)."""
    from urllib.parse import urlparse
    for m in re.finditer(r"https://[^\s\"'<>]+", text):
        u = urlparse(m.group(0))
        if u.scheme == "https" and u.hostname in GOOGLE_LOGIN_HOSTS:
            return m.group(0)
    return ""


def relay_login(args, cfg, rep, run, co: Colab, url_wait: float = 60.0) -> dict:
    """Headless Colab login for the web UI: run `colab usage` with piped stdio, hand the Google URL to the driver,
    feed the pasted code to the CLI's stdin. If `usage` succeeds without asking, no prompt is issued."""
    import subprocess, threading
    if run.dry_run:
        rep.log("[dry-run] would run the Colab OAuth copy-paste login via the web UI")
        return {"ok": True, "summary": "dry run"}
    buf: List[str] = []
    try:
        p = subprocess.Popen([co.exe, "usage"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
    except OSError:
        raise LaunchError("colab CLI not found", "uv tool install google-colab-cli  (or set COLAB_BIN)")

    def pump():
        for ln in p.stdout:
            buf.append(ln)
    th = threading.Thread(target=pump, daemon=True)
    th.start()
    try:
        url, t0 = "", time.time()
        while time.time() - t0 < url_wait and p.poll() is None and not url:
            url = safe_login_url("".join(buf))
            if not url:
                time.sleep(0.2)
        if p.poll() is None:
            if not url:
                raise LaunchError("the Colab CLI did not show a Google sign-in URL", "run in a terminal: " + P.COLAB_LOGIN)
            code = read_relay_line(rep, "code", "Open the link, sign in with Google, copy the code it shows and paste it here", url=url)
            try:
                p.stdin.write(code + "\n")
                p.stdin.flush()
            except OSError:
                pass
        with contextlib.suppress(OSError):
            p.stdin.close()
        try:
            p.wait(120)
        except subprocess.TimeoutExpired:
            p.kill()
        th.join(5)
    finally:
        if p.poll() is None:
            p.kill()
    st = [c for c in P.colab_checks({**cfg, "COLAB_BIN": co.exe}, run) if c.id == "colab.login"]
    ok = bool(st and st[0].state == "ok")
    return {"ok": ok, "summary": "Colab login valid" if ok else "Colab login not completed",
            "error": "" if ok else "the code was not accepted, or the login could not be saved (no OS keyring: use the native web UI, run.sh native)",
            "next": "" if ok else P.COLAB_LOGIN}


def login(args, cfg, rep, run, co: Colab) -> dict:
    if getattr(args, "relay", False):
        return relay_login(args, cfg, rep, run, co)
    if not can_prompt(args):
        raise LaunchError("the Colab login needs a terminal (browser sign-in plus a pasted code; the token goes to the OS keychain)",
                          "run in a terminal: " + P.COLAB_LOGIN)
    run.interactive([co.exe, "usage"])
    st = [c for c in P.colab_checks({**cfg, "COLAB_BIN": co.exe}, run) if c.id == "colab.login"]
    ok = bool(st and st[0].state == "ok")
    return {"ok": ok, "summary": "Colab login valid" if ok else "Colab login not completed", "next": "" if ok else P.COLAB_LOGIN}


def cf_api_setup(args, cfg, rep, run, fetch=vs_cf.default_fetch, home=None) -> dict:
    """Create the tunnel + DNS from a Cloudflare API token read from stdin. The API token lives in memory
    only; just the resulting tunnel token and hostname are stored (mode 600)."""
    tok = sys.stdin.readline().strip()
    if len(tok) < 20 or any(ch.isspace() for ch in tok):
        raise LaunchError("that does not look like a Cloudflare API token", "dash.cloudflare.com > My Profile > API Tokens (Account: Tunnel edit, Zone: DNS edit)")
    rep.redact.add(tok)
    out = vs_cf.ensure_tunnel("colab", {**cfg, "CF_API_TOKEN": tok}, rep, run, "named", fetch=fetch, home=home, interactive=False)
    return {"ok": True, "summary": "tunnel and DNS ready for " + str(out.get("VISOSWAP_HOSTNAME", "?")), "tunnel": out.get("TUNNEL_MODE")}


def store_cf_token(args, cfg, rep) -> dict:
    tok = (vs_cf.prompt_secret("Cloudflare tunnel token (hidden): ") if sys.stdin.isatty() else sys.stdin.readline()).strip()
    host = normalize_host(cfg.get("VISOSWAP_HOSTNAME") or vs_cf.DEFAULT_HOSTNAMES["colab"])
    vs_cf.store_token("colab", tok, host, rep, cfg=cfg)
    return {"ok": True, "summary": f"token stored for {host}"}


def launch(args, cfg, rep, run, co: Colab, fetch=vs_cf.default_fetch, home=None) -> dict:
    check_config_extra_models(args, cfg)
    # before any GPU is requested; colab.env can turn the web UI off as well as the flag
    if settings_overrides(args, cfg)["webui"] is False and (getattr(args, "no_api_key", False)
                                or not (getattr(args, "api_key_file", None) or cfg.get("VISOSWAP_API_KEY_FILE"))):
        raise LaunchError(
            "--no-webui needs an access key: the VM would serve an API with no UI and no key",
            "pass --api-key-file ~/.visoswap/api_key (mode 600), or leave the web UI on")
    co.stage = "preflight"
    rep.step("Preflight: Colab CLI, login, compute units")
    preflight(args, cfg, rep, run, co)
    co.stage = "session"
    rep.step("Provision: session")
    if co.ensure_session(args.max_wait) is None:
        return {"ok": True, "state": "dry-run", "summary": "dry run: no session exists; the real run would request a GPU session, then set up and start the backend"}
    co.held = co.session
    co.stage = "probe"
    probe = co.probe()
    rep.log(f"GPU: {probe.get('gpu') or 'NONE'}; repo {probe.get('sha') or 'not cloned'}; models {probe.get('models', 0)}; "
            f"backend {'up' if probe.get('health') else 'down'}")
    if not probe.get("gpu"):
        raise LaunchError("the session has no GPU", "it was created as a CPU runtime: run --down, then launch again")
    co.stage = "tunnel"
    rep.step("Provision: Cloudflare tunnel")
    named_ready = bool(cfg.get("CF_TUNNEL_TOKEN") and cfg.get("VISOSWAP_HOSTNAME"))
    if not named_ready and args.tunnel != "quick" and probe.get("token_file"):
        # older manual setup: the VM already holds /content/cf_token; only the hostname is needed locally
        rep.log("tunnel token already on the VM; keeping it")
        cfg = {**cfg, "VISOSWAP_HOSTNAME": cfg.get("VISOSWAP_HOSTNAME") or vs_cf.DEFAULT_HOSTNAMES["colab"], "TUNNEL_MODE": "named"}
    else:
        cfg = vs_cf.ensure_tunnel("colab", cfg, rep, run, args.tunnel, fetch=fetch, home=home, interactive=can_prompt(args) and args.setup)
    quick = cfg.get("TUNNEL_MODE") == "quick"
    url = None if quick else resolve_url(cfg, probe)
    healthy = bool(url and co.health(url))
    knobs = args.concurrency is not None or args.profile is not None or args.extra_models is not None or args.webui is not None
    # an explicit key change, or a configured key the running backend does not enforce, needs a uvicorn restart
    key_change = bool(getattr(args, "api_key_file", None) or getattr(args, "no_api_key", False)
                      or (cfg.get("VISOSWAP_API_KEY_FILE") and healthy and auth_state(url) != "required"))
    knobs = knobs or key_change
    steps = plan_steps(probe, healthy, args.restart, bool(args.ref) or knobs, args.setup)
    rep.step("plan: " + (", ".join(steps) if steps else "nothing to do (already healthy)"))
    if not steps:
        co.stage = "public_url"
        if not healthy and url:
            wait_note = lambda w: rep.log(f"[{w:4d}s] backend is up on the VM; waiting for {url}")
            if not wait_until(lambda: co.health(url), TUNNEL_FIRST_WAIT_S, 10, co.sleep, co.clock, wait_note):
                # Both processes are up but the public URL is dead: the tunnel is the broken half, so restart only it.
                # A quick tunnel's URL is unknown until it starts, so it is never handled this way.
                if not quick and probe.get("health") and probe.get("tunnel"):
                    if restart_tunnel_only(co, rep, cfg, probe, args.refresh_token) and wait_until(lambda: co.health(url), TUNNEL_RETRY_WAIT_S, 10, co.sleep, co.clock, wait_note):
                        return finish(args, url, rep)
                raise LaunchError("backend and tunnel run on the VM but the public URL is not healthy",
                                  "check --logs tunnel; use --restart to restart both processes")
        return finish(args, url, rep)
    if "deps" in steps:
        co.stage = "deps"
        co.deps()
    co.stage = "repo"
    repo_out = co.step("repo", vs_remote.REPO_STEP, 900)
    overrides = settings_overrides(args, cfg)
    co.stage = "models"
    co.models(extra_models=overrides["extra_models"])
    if args.setup:
        return {"ok": True, "state": "provisioned", "summary": "Colab provisioning complete (session, deps, repo, models).", "tunnel": cfg.get("TUNNEL_MODE")}
    co.stage = "upload"
    if not quick and cfg.get("CF_TUNNEL_TOKEN") and (not probe.get("token_file") or args.refresh_token):
        co.upload_token(cfg["CF_TUNNEL_TOKEN"])
    code_changed = "VS_CHANGED 1" in (repo_out or "")
    extra = apply_api_key(args, cfg, rep, co)
    co.stage = "start"
    overrides = settings_overrides(args, cfg)
    out = co.step("start", vs_remote.START, START_TIMEOUT_S, restart=bool(args.restart or code_changed or knobs), **overrides, **extra)
    if run.dry_run:
        return {"ok": True, "state": "dry-run", "summary": "dry run complete", "url": url}
    if quick:
        m = re.search(r"VS_QUICK_URL (\S+)", out)
        if not m:
            raise LaunchError("quick tunnel started but no trycloudflare URL appeared", "run --logs tunnel")
        url = m.group(1)
    co.stage = "public_url"
    if not wait_until(lambda: co.health(url), 300, 10, co.sleep, co.clock, lambda w: rep.log(f"[{w:4d}s] waiting for {url}")):
        raise LaunchError("backend is up inside Colab but not reachable through the tunnel (Cloudflare 1033/502)",
                          "check the tunnel with --logs tunnel; the token or ingress (http://localhost:8000) may be wrong")
    check_auth(url, {**extra, "webui": overrides["webui"]}, rep)
    return finish(args, url, rep)


TUNNEL_FIRST_WAIT_S = 60
TUNNEL_RETRY_WAIT_S = 180

def restart_tunnel_only(co: Colab, rep, cfg, probe: dict, refresh: bool = False) -> bool:
    """Restart cloudflared and nothing else: uvicorn, its settings and its API key stay as they are. One attempt."""
    token = cfg.get("CF_TUNNEL_TOKEN")
    if not token and not probe.get("token_file"):
        # START would bring up a quick tunnel instead, and the usual URL would stay dead
        rep.log("not restarting the tunnel: the VM has no tunnel token and none is configured here")
        return False
    rep.step("the public URL is not healthy: restarting only the tunnel")
    if token and (refresh or not probe.get("token_file")):
        co.stage = "upload"
        co.upload_token(token)
    co.stage = "start"
    try:
        co.step("start", vs_remote.START, START_TIMEOUT_S, restart=False, restart_tunnel=True)
    except LaunchError as exc:
        # The tunnel restart failing is not fatal by itself: the caller's own health check decides.
        rep.log(f"tunnel-only restart did not report success: {exc}")
    co.stage = "public_url"
    return True

def finish(args, url, rep) -> dict:
    save_url("colab", url, rep, args.dry_run, not (args.no_clipboard or args.json))
    rep.log(f"READY: the backend answers at {url}")
    return {"ok": True, "state": "RUNNING", "healthy": True, "url": url, "mobile_url": url + "/mobile"}


def orphan_status(cfg, d: Dict[str, str], co: Colab) -> dict:
    """A runtime the CLI has no record of: report it, and say it can be adopted. Writes nothing (read-only)."""
    url = public_url(cfg)
    healthy = bool(url and co.health(url))
    hw = d.get("hardware") or "GPU"
    return {"ok": True, "state": "RUNNING" if healthy else "SESSION_ONLY", "healthy": healthy, "url": url,
            "orphan": True, "orphan_endpoint": d.get("endpoint") or None, "adoptable": True,
            "session": None, "gpu": hw, "endpoint": d.get("endpoint") or None,
            "configured": bool(url), "settings": {},
            "summary": f"a Colab {hw} GPU is assigned but nothing tracks it; it bills while it exists. "
                       f"Launch (or Hold GPU) adopts it without allocating. The public URL is "
                       f"{'healthy' if healthy else 'not answering'}"}

def status(args, cfg, rep, run, co: Colab) -> dict:
    sess = co.sessions()
    d = choose_session(sess, co.session)
    if d["action"] in ("orphan", "adopt"):      # read-only: never adopt here, only report
        return orphan_status(cfg, d, co)
    if d["action"] != "reuse":
        return {"ok": True, "state": "NO_SESSION", "healthy": False, "url": public_url(cfg), "configured": bool(public_url(cfg)),
                "summary": "no Colab session; launch to create one"}
    co.session = d["session"]
    try:
        probe = co.probe()
    except LaunchError as exc:
        url = public_url(cfg)
        if url and co.health(url):
            # one lost `colab exec` must not hide a backend that is serving: the app offers it only when healthy
            return {"ok": True, "state": "RUNNING", "healthy": True, "url": url, "session": co.session, "gpu": d.get("hardware"),
                    "settings": {}, "configured": True, "probe_failed": True,
                    "summary": f"session {co.session}: public healthy; the VM did not answer the status probe"}
        # A stopped or disconnected runtime cannot answer the probe. That used to fail the whole
        # status call, which the dashboard rendered as `error` — a scary red card for a backend
        # that is simply not running. Report the truth instead: the session is listed, but
        # nothing inside it answered, so nothing is serving.
        return {"ok": True, "state": "SESSION_ONLY", "healthy": False, "url": public_url(cfg),
                "session": co.session, "gpu": None, "settings": {},
                "configured": bool(public_url(cfg)), "probe_failed": True,
                "summary": f"session {co.session}: did not answer the probe ({str(exc)[:120]}); "
                           "the runtime may be stopped or disconnected"}
    url = resolve_url(cfg, probe)
    healthy = bool(url and co.health(url))
    state = "RUNNING" if probe.get("health") else "SESSION_ONLY"
    return {"ok": True, "state": state, "healthy": healthy, "url": url, "session": co.session, "gpu": probe.get("gpu"),
            "sha": probe.get("sha"), "uvicorn": probe.get("uvicorn"), "tunnel": probe.get("tunnel"),
            "uptime_s": probe.get("uvicorn_elapsed"), "settings": probe.get("uvicorn_env") or {},
            "configured": bool(url),
            "summary": f"session {co.session} ({probe.get('gpu')}): backend {'up' if probe.get('health') else 'down'}, public {'healthy' if healthy else 'not answering'}"}


def restart(args, cfg, rep, run, co: Colab) -> dict:
    check_config_extra_models(args, cfg)
    co.stage = "session"
    d = co.claim_decided(choose_session(co.sessions(), co.session))
    if d["action"] != "reuse":
        raise LaunchError("no Colab session to restart processes in", "run the launcher without --restart to create one")
    co.session = d["session"]
    co.held = co.session
    co.stage = "probe"
    probe = co.probe()
    url = None if cfg.get("TUNNEL_MODE") == "quick" or args.tunnel == "quick" else resolve_url(cfg, probe)
    co.stage = "upload"
    extra = apply_api_key(args, cfg, rep, co)
    overrides = settings_overrides(args, cfg)
    # A restart alone does not download models, so an extra value would make the
    # startup check refuse the files it is now told to require. Download first.
    if overrides["extra_models"] and overrides["extra_models"] != "none":
        co.stage = "models"
        co.models(extra_models=overrides["extra_models"])
    co.stage = "start"
    out = co.step("start", vs_remote.START, START_TIMEOUT_S, restart=True, **overrides, **extra)
    if run.dry_run:
        return {"ok": True, "state": "dry-run", "summary": "dry run: would restart uvicorn and the tunnel inside the same session", "url": url}
    m = re.search(r"VS_QUICK_URL (\S+)", out)
    if m:
        url = m.group(1)
    if not url:
        raise LaunchError("restarted, but no public URL is known", "set VISOSWAP_HOSTNAME in colab.env or use --logs tunnel")
    co.stage = "public_url"
    if not wait_until(lambda: co.health(url), 300, 10, co.sleep, co.clock, lambda w: rep.log(f"[{w:4d}s] waiting for {url}")):
        raise LaunchError("restarted, but the public URL is not healthy (Cloudflare 1033/502)", "run --logs both")
    check_auth(url, {**extra, "webui": overrides["webui"]}, rep)
    return finish(args, url, rep)


def down(args, cfg, rep, run, co: Colab) -> dict:
    d = co.claim_decided(choose_session(co.sessions(), co.session))
    if d["action"] == "orphan":
        # Adoption failed: never reported as stopped, because this machine still cannot stop it and it bills.
        err = orphan_error(d)
        return {"ok": False, "state": "SESSION_ONLY", "healthy": False, "url": public_url(cfg), "orphan": True,
                "session": None, "gpu": d.get("hardware") or None,
                "error": str(err), "next": err.next_action,
                "summary": f"the Colab {d.get('hardware') or 'GPU'} session was NOT stopped and its GPU is still billing"}
    if d["action"] != "reuse":
        return {"ok": True, "state": "NO_SESSION", "summary": "no session to stop"}
    co.session = d["session"]
    # `colab stop` exits 0 even when it did nothing, so the row itself is remembered and looked for afterwards.
    endpoint = next((x.get("id") for x in co.sessions() if x["name"] == co.session), None)
    if not confirm(f"Stop Colab session '{co.session}'? The backend goes offline and a new T4 may be hard to get.", args.yes, rep):
        return {"ok": True, "state": "RUNNING", "summary": "aborted"}
    co.stop_session()
    if run.dry_run:
        return {"ok": True, "state": "dry-run", "summary": f"dry run: would stop session {co.session}"}
    confirm_stopped(co, endpoint, rep)
    return {"ok": True, "state": "NO_SESSION", "summary": f"stopped session {co.session}"}

STOP_CONFIRM_TRIES = 3
STOP_CONFIRM_GAP_S = 5

def confirm_stopped(co: Colab, endpoint: Optional[str], rep) -> None:
    """`stop` is only believed when the session is gone from a *valid* listing: a failed listing is not proof."""
    last = ""
    for i in range(STOP_CONFIRM_TRIES):
        if i:
            co.sleep(STOP_CONFIRM_GAP_S)
        try:
            rows = co.sessions()
        except SessionListingError as exc:
            last = str(exc)
            rep.log(f"stop confirmation attempt {i + 1}: {exc}")
            continue
        if not any(r["name"] == co.session or (endpoint and r.get("id") == endpoint) for r in rows):
            rep.log(f"stop confirmed: '{co.session}' is no longer listed")
            return
        last = f"'{co.session}' is still listed"
        rep.log(f"stop confirmation attempt {i + 1}: {last}")
    raise LaunchError("the stop was not confirmed: the GPU may still be billing",
                      "check Colab > Runtime > Manage sessions in the browser; the launcher never reports an unconfirmed stop")


def logs(args, co: Colab) -> dict:
    d = co.claim_decided(choose_session(co.sessions(), co.session))
    if d["action"] != "reuse":
        raise LaunchError("no Colab session", "launch first")
    co.session = d["session"]
    out = co.remote("logs", vs_remote.LOGS, 120, which=["start", "uvicorn", "tunnel"] if args.logs == "both" else [args.logs], lines=args.lines)
    lines = [l[:500] for l in out.splitlines() if not l.startswith("VS_")]
    if not co.run.dry_run and "VS_OK logs" not in out:
        why = (out.strip().splitlines() or ["no output"])[-1][:120]
        return {"ok": False, "lines": lines, "error": f"could not read the logs: the VM did not answer ({why})", "next": "try again"}
    if not getattr(args, "json", False):
        for line in lines:
            co.rep.log(line[:300])
    return {"ok": True, "lines": lines, "summary": "logs shown above" if not getattr(args, "json", False) else f"{len(lines)} lines"}


def quota(args, cfg, rep, run, co: Colab) -> dict:
    """Read-only: compute-unit balance and burn rate. Without a stored Google login `colab usage` would start its OAuth flow,
    so (like --check) it is not even run then."""
    checks = [c for c in P.colab_checks({**cfg, "COLAB_BIN": co.exe}, run) if c.id in ("colab.cli", "colab.login")]
    login = next((c for c in checks if c.id == "colab.login"), None)
    if not login or login.state != "ok":
        why = (login.detail if login else (checks[0].detail if checks else "colab CLI unavailable"))
        return {"ok": True, "quota": None, "login_required": bool(login and login.state == "invalid"), "summary": "no Colab quota: " + why}
    r = run.run([co.exe, "usage"], timeout=90)
    u = P.parse_usage(r.out)
    if not u:
        return {"ok": True, "quota": None, "summary": "usage unavailable: " + P.excerpt(r.out, 120)}
    return {"ok": True, "quota": u, "summary": f"{u['balance']} compute units"}


def install_colab_token(raw: str, cfg, rep, run, co: Colab) -> dict:
    """Backup login: import an authorized-user token file (the format the CLI keeps in its legacy token.json). The CLI reads
    ~/.config/colab-cli/token.json when the OS keyring is unusable, so this works where no Keychain exists (Docker).
    Validated by running `colab usage`; removed again if the CLI rejects it. Never echoed."""
    try:
        d = json.loads(raw)
        need = {k: str(d[k]) for k in ("client_id", "client_secret", "refresh_token")}
    except (ValueError, KeyError, TypeError):
        raise LaunchError("that is not a Colab token file (needs client_id, client_secret, refresh_token)",
                          "see the Colab login panel for how to export it on a machine where you are logged in")
    for v in need.values():
        rep.redact.add(v)
    if d.get("type", "authorized_user") != "authorized_user" or any(not v or any(ch.isspace() for ch in v) for v in need.values()):
        raise LaunchError("that token file is malformed", "export it again")
    path = Path.home() / ".config" / "colab-cli" / "token.json"
    if path.exists():
        raise LaunchError("a legacy token file already exists here; not overwriting it", f"remove {path} first if you want to replace it")
    if run.dry_run:
        return {"ok": True, "summary": "dry run: would import the token file"}
    path.parent.mkdir(parents=True, exist_ok=True)
    write_private(path, json.dumps({**need, "type": "authorized_user", **({"scopes": d["scopes"]} if isinstance(d.get("scopes"), list) else {})}))
    r = run.run([co.exe, "usage"], timeout=90)
    if P.parse_usage(r.out) is None:
        with contextlib.suppress(OSError):
            path.unlink()
        raise LaunchError("the Colab CLI did not accept that token file; removed it", "export a fresh token file and try again")
    return {"ok": True, "summary": "Colab login imported and valid"}


HISTORY_RULES = (
    ("could not list Colab sessions", "list"),
    ("cannot control it", "orphan"),
    ("not confirmed", "public_url"),
    ("became available", "assign"),
    ("Colab refused a", "assign"),
    ("could not query the Colab session", "probe"),
    ("lost contact with the Colab runtime", "probe"),
    ("not healthy", "public_url"),
    ("not reachable through the tunnel", "public_url"),
    ("did not connect", "start"),
    ("no completion marker", "start"),
)

# Where a failure with an unrecognised message happened. Other stages are "other".
STAGE_CATEGORIES = {"probe": "probe", "deps": "deps", "repo": "repo", "models": "models", "upload": "start",
                    "start": "start", "public_url": "public_url"}

def history_category(error: str, stage: str = "") -> str:
    """A short fixed word for why a launch failed: never the error text, a URL, a session id or a key."""
    low = (error or "").lower()
    # A named remote step wins: "step 'deps' failed: no completion marker" is a deps failure, not a tunnel one.
    for step in ("deps", "repo", "models", "start"):
        if f"remote step '{step}' failed" in (error or ""):
            return step
    for needle, cat in HISTORY_RULES:
        if needle.lower() in low:
            return cat
    return STAGE_CATEGORIES.get(stage, "other")

def record_history(action: str, co: Colab, ok: bool, seconds: float, category: str = "") -> None:
    """One line per real launch/restart, so the success rate can be measured. Never changes the outcome."""
    try:
        append_history(history_record(action, co.gpu, ok, seconds, co.stage or action, category))
    except Exception:
        pass

def build_parser():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    common_args(ap, "colab")
    ap.add_argument("--ref", help="git ref (branch/tag/sha) to deploy; default master (VISOSWAP_REF)")
    ap.add_argument("--gpu", help="GPU for a NEW session: L4 (default, uses compute units), T4 (cheaper), G4, A100, H100")
    ap.add_argument("--session", help="session name (default: the GPU name in lower case, e.g. l4; COLAB_SESSION)")
    ap.add_argument("--max-wait", type=int, default=1800, help="seconds to keep retrying for a GPU (default 1800)")
    ap.add_argument("--refresh-token", action="store_true", help="re-upload the tunnel token to the VM")
    k = ap.add_mutually_exclusive_group()
    k.add_argument("--api-key-file", metavar="PATH",
                   help="require this access key (VISOSWAP_API_KEY): file mode 600, uploaded as a 600 file, restarts uvicorn "
                        "(VISOSWAP_API_KEY_FILE in colab.env does the same on every launch)")
    k.add_argument("--no-api-key", action="store_true", help="remove the access key from the VM and restart without auth")
    ap.add_argument("--logs", nargs="?", const="both", choices=("start", "uvicorn", "tunnel", "deps", "both"), help="show remote logs")
    ap.add_argument("--lines", type=int, default=60)
    ap.add_argument("--colab-token-stdin", action="store_true", help="read a Colab authorized-user token file from stdin and import it (backup login; works without a keyring)")
    return ap


def main(argv=None) -> int:
    args = build_parser().parse_args(argv)
    cfg = load_config("colab")
    if args.ref:
        cfg["VISOSWAP_REF"] = args.ref
    if args.gpu:
        cfg["COLAB_GPU"] = args.gpu
    if args.session:
        cfg["COLAB_SESSION"] = args.session
    rep = make_reporter(args, cfg)
    run = Runner(rep, dry_run=args.dry_run, readonly=args.check)
    co = Colab(cfg, rep, run)
    try:
        if args.check:
            res = check(args, cfg, rep, run, co)
        elif args.store_cf_token:
            res = store_cf_token(args, cfg, rep)
        elif args.quota:
            res = quota(args, cfg, rep, run, co)
        elif args.colab_token_stdin:
            with target_lock("colab", rep):
                res = install_colab_token(sys.stdin.read(65536), cfg, rep, run, co)
        elif args.cf_api_token_stdin:
            with (contextlib.nullcontext() if args.dry_run else target_lock("colab", rep)):
                res = cf_api_setup(args, cfg, rep, run)
        elif args.login:
            res = login(args, cfg, rep, run, co)
        elif args.status:
            res = status(args, cfg, rep, run, co)
        elif args.logs:
            res = logs(args, co)
        else:
            action = "down" if args.down else ("restart" if args.restart and not args.setup else "launch")
            t0 = time.monotonic()
            try:
                with (contextlib.nullcontext() if args.dry_run else target_lock("colab", rep)):
                    if args.down:
                        res = down(args, cfg, rep, run, co)
                    elif args.restart and not args.setup:
                        res = restart(args, cfg, rep, run, co)
                    else:
                        res = launch(args, cfg, rep, run, co)
            except LaunchError as exc:
                if action in ("launch", "restart") and not args.dry_run:
                    record_history(action, co, False, time.monotonic() - t0, history_category(str(exc), co.stage))
                raise
            except BaseException as exc:
                if action in ("launch", "restart") and not args.dry_run:
                    stopped = isinstance(exc, (KeyboardInterrupt, SystemExit))
                    record_history(action, co, False, time.monotonic() - t0, "cancelled" if stopped else "other")
                raise
            if action in ("launch", "restart") and not args.dry_run:
                record_history(action, co, True, time.monotonic() - t0)
        ok = res.pop("ok", True)
        rep.result(ok, **res)
        return 0 if ok else 1
    except LaunchError as e:
        mutating = not (args.check or args.status or args.logs or args.quota or args.down)
        rep.result(False, error=str(e), next=billing_note(e, co.held if mutating else None),
                   **({"checks": [c.as_dict() for c in e.checks]} if hasattr(e, "checks") else {}))
        return 1
    except KeyboardInterrupt:
        note = "re-run; every step is idempotent"
        if not (args.check or args.status or args.logs or args.quota or args.down):
            note = billing_note(LaunchError("interrupted", note), co.held)
            # an interrupted allocation can still land, so warn even though no session is held yet
            if not co.held and getattr(co, "stage", "") == "session":
                note += ". A GPU session may still have been assigned: check `colab sessions`, or --down"
        rep.result(False, error="interrupted", next=note)
        return 130


if __name__ == "__main__":
    sys.exit(main())
