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
import contextlib
import json
import os
import re
import shutil
import sys
import tempfile
import time
from pathlib import Path
from typing import Dict, List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import vs_cf  # noqa: E402
import vs_colab_adopt  # noqa: E402
import vs_preflight as P  # noqa: E402
import vs_remote  # noqa: E402
from vs_common import (REPO_URL, read_relay_line, LaunchError, Reporter, Runner, common_args, confirm, fetch_health,  # noqa: E402
                       can_prompt, load_config, make_reporter, normalize_host, save_url, target_lock, visoswap_home, wait_until, write_private)

REMOTE_REPO = "/content/visoswap"
REMOTE_TOKEN = "/content/cf_token"
REMOTE_API_KEY = "/content/api_key"      # VISOSWAP_API_KEY for uvicorn; no file = auth off
API_KEY_BAD = re.compile(r'[\s;,"\\]')
# Measured on ~/.config/colab-cli/colab.log (69 x 503, 14 x 200): a 503 already parks the request for
# a median of 31 s inside the client call, while a 200 answers in a median of 4 s. The old extra 30 s
# sleep made the real cadence about 52 s, so a capacity window that opened and closed in seconds was
# missed. Try often instead: the retry itself is the expensive part, the gap need not be.
RETRY_INTERVAL_S = 5
RETRY_MAX_INTERVAL_S = 20    # only a long streak slows down, to stop hammering an API that is not yielding
DEFAULT_GPU = "L4"       # L4 burns compute units while it exists (see `colab usage`); T4 is the cheaper option (--gpu T4)


# ----------------------------------------------------------------- pure logic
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


PRECONDITION = re.compile(r"precondition failed|Allocation refused", re.I)
PRECONDITION_GRACE = 2       # re-lists to absorb a listing that lags a runtime created seconds ago


def retry_delay(attempt: int) -> int:
    """Seconds to wait before attempt N+1, measured from the END of attempt N.

    A 503 already blocks for about 31 s inside the request (the server parks the request in its
    capacity queue), so the loop adds only a small gap: the total cadence is what matters, and
    adding a full interval on top of a 31 s wait only hides capacity windows. Increase the gap
    once a streak shows the account is not getting a slot, so a long wait does not hammer the API.
    """
    if attempt <= 3:
        return RETRY_INTERVAL_S
    if attempt <= 9:
        return RETRY_INTERVAL_S * 2
    return RETRY_MAX_INTERVAL_S


def choose_session(sessions: List[Dict[str, str]], wanted: str) -> Dict[str, str]:
    """Returns {'action': 'reuse'|'adopt'|'create'|'abort', 'session': name, 'why': ...}. Never 'create' when one exists.

    'adopt' means a runtime exists on the server that the CLI does not know about yet (it prints such a
    row as `[?] <endpoint> ...`). It must be claimed by endpoint before anything else: the name is the
    literal '?' and every `-s <name>` command refuses it, so the GPU is unusable until it is adopted.
    """
    for s in sessions:
        if s["name"] == wanted:
            return {"action": "reuse", "session": wanted}
    if len(sessions) == 1:
        one = sessions[0]
        if vs_colab_adopt.is_orphan(one):
            return {"action": "adopt", "session": wanted, "endpoint": one["id"], "hardware": one.get("hardware", ""),
                    "why": f"a {one.get('hardware') or 'GPU'} is assigned on the server but unknown to the CLI; adopting it (allocates nothing)"}
        return {"action": "reuse", "session": one["name"], "why": f"adopting the only existing session '{one['name']}'"}
    if not sessions:
        return {"action": "create", "session": wanted}
    orphans = [s for s in sessions if vs_colab_adopt.is_orphan(s)]
    if orphans:
        return {"action": "abort", "session": wanted,
                "why": f"{len(sessions)} sessions exist, {len(orphans)} of them unknown to the CLI (shown as '?'), and none is named '{wanted}'"}
    return {"action": "abort", "session": wanted,
            "why": f"{len(sessions)} sessions exist and none is named '{wanted}'"}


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

    def c(self, *args, mutating=False, timeout=120):
        r = self.run.run([self.exe, *args], mutating=mutating, timeout=timeout)
        if r.rc == 127:
            raise LaunchError("colab CLI not found", "uv tool install google-colab-cli  (or set COLAB_BIN), then run `colab usage` once to log in")
        if r.rc != 0 and auth_problem(r.out):
            raise LaunchError("Colab CLI is not logged in", "run in a terminal: " + P.COLAB_LOGIN)
        return r

    def sessions(self) -> List[Dict[str, str]]:
        return parse_sessions(self.c("sessions").out)

    def adopt(self, endpoint: str, name: str) -> dict:
        """Claim an existing server-side runtime as a local session (allocates nothing, costs no compute units).

        Runs vs_colab_adopt.ADOPT_SRC with the interpreter that owns the `colab` script: that is the only
        one with `colab_cli` importable here, and it is what `colab` itself will use to read the store back.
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
        """Adopt whatever `choose_session` found, in place. Returns the session name, or None when there is nothing to adopt."""
        d = choose_session(self.sessions(), self.session)
        if d["action"] != "adopt":
            return None
        self.rep.step(d.get("why") or "adopting the existing Colab runtime")
        got = self.adopt(d["endpoint"], self.session)
        self.session = got.get("name") or self.session
        hw = got.get("accelerator") or d.get("hardware") or "GPU"
        self.rep.log(f"adopted {hw} session '{self.session}' -> {got.get('endpoint')} (nothing allocated, no compute units spent)")
        if self.gpu and hw and self.gpu.upper() not in str(hw).upper():
            self.rep.log(f"note: the adopted runtime is {hw}, not {self.gpu}; using it as is (--down first to change GPU)")
        return self.session

    def resolve(self, adopt: bool = True) -> Dict[str, str]:
        """Settle the session for one command: reuse, create, abort -- and adopt when needed.

        `adopt=False` is for the read-only commands (--status, --check): they must not write to the CLI's
        session store, so they report the orphan instead of claiming it.
        """
        d = choose_session(self.sessions(), self.session)
        if d["action"] == "adopt":
            if not adopt:
                return d
            self.claim()
            return {"action": "reuse", "session": self.session}
        if d["action"] == "reuse":
            self.session = d["session"]
        return d

    def ensure_session(self, max_wait: int) -> str:
        sess = self.sessions()
        d = choose_session(sess, self.session)
        if d["action"] == "abort":
            raise LaunchError(d["why"], "set COLAB_SESSION in ~/.visoswap/colab.env to the session to use; the launcher never creates a second one")
        if d["action"] == "adopt":
            # A runtime is already assigned (and already burning units): claim it instead of competing for a
            # new one. Allocation is what fails with 503; adoption is a listing call and cannot fail for capacity.
            self.claim()
            return self.session
        if d["action"] == "reuse":
            self.session = d["session"]
            self.rep.log(d.get("why") or f"reusing session '{self.session}'")
            hw = next((s["hardware"] for s in sess if s["name"] == self.session), "")
            if hw and self.gpu.lower() not in hw.lower():
                self.rep.log(f"note: the existing session has {hw}, not {self.gpu}; reusing it as is (it is never replaced; --down first to change GPU)")
            return self.session
        self.rep.step(f"no session: requesting a {self.gpu} (retries for up to {max_wait // 60} min; capacity is often "
                      f"'Service Unavailable', and each refusal already takes about half a minute on its own)")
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
            # a failed-looking `new` may have succeeded, and another client (browser, second machine) may have
            # taken the GPU meanwhile: always re-check, and adopt whatever appeared instead of trying again.
            if self._settle():
                self.rep.log(f"session available after {n - 1} attempt(s)")
                return self.session
            t1 = self.clock()
            r = self.c("new", "-s", self.session, "--gpu", self.gpu, mutating=True, timeout=300)
            took = int(self.clock() - t1)
            why = re.search(r"Service Unavailable|Backend rejected[^\n]*|quota[^.\n]*|[A-Za-z]*Error[^|\n]*", r.out)
            if PRECONDITION.search(r.out) and not self._settle():
                # HTTP 412: the account already holds the assignment it is entitled to. Waiting does not
                # help the way it does for a 503 -- something IS assigned, it is just not in this machine's
                # session store -- so give the assignment listing a moment to catch up (a runtime created
                # seconds ago may not be listed yet), then say where it is instead of retrying blindly.
                if n <= PRECONDITION_GRACE + 1:
                    self.rep.log(f"attempt {n}: the account already holds an assignment but this machine cannot see it; "
                                 f"re-checking in {RETRY_INTERVAL_S}s for a listing that has not caught up")
                    self.sleep(RETRY_INTERVAL_S)
                    n += 1
                    continue
                raise LaunchError(f"Colab refused a new {self.gpu}: the account already holds its assignment "
                                  f"(precondition failed), but this machine has no session for it",
                                  "run --status to see the untracked runtime, launch again in a minute to adopt it, "
                                  "or stop it from the machine that started it")
            if re.search(r"rejected accelerator|quota or entitlement", r.out, re.I) and not self._settle():
                # a permanent refusal for this account/GPU, not a capacity blip: retrying for 30 minutes cannot help
                raise LaunchError(f"Colab refused a {self.gpu} for this account: " + (why.group(0)[:160] if why else "quota or entitlement"),
                                  "try --gpu T4 (free tier) or check your compute units / Colab plan")
            if self._settle():
                self.rep.log(f"attempt {n}: {self.gpu} assigned after {int(self.clock() - t0)}s")
                return self.session
            said = why.group(0)[:80] if why else (r.out.splitlines() or ["no output"])[-1][:80]
            elapsed = int(self.clock() - t0)
            delay = retry_delay(n)
            # capacity windows here are minutes long, so say where the wait stands instead of
            # repeating the same line: the caller needs to tell "still trying" from "stuck".
            self.rep.log(f"attempt {n} after {took}s: {said} | waited {elapsed}s of {max_wait}s; next try in {delay}s")
            if self.clock() - t0 + delay > max_wait:
                raise LaunchError(f"no {self.gpu} became available within {max_wait // 60} min ({n} attempts)",
                                  "retry later, raise --max-wait, or try the other GPU (--gpu T4 / --gpu L4); capacity is often short at peak hours")
            self.sleep(delay)

    def _settle(self) -> bool:
        """True when a usable local session exists now; adopts a server-side one on the way.

        Unlike a bare `choose_session(...) != 'create'` check this also claims an orphan, so a runtime that
        appeared mid-loop is used rather than reported as available under a name ('?') that cannot be used.
        """
        d = choose_session(self.sessions(), self.session)
        if d["action"] == "adopt":
            self.claim()
            return True
        return d["action"] == "reuse"

    def remote(self, name: str, script: str, timeout: int, **cfg) -> str:
        base = dict(repo_dir=REMOTE_REPO, token_file=REMOTE_TOKEN, api_key_file=REMOTE_API_KEY, ref=self.ref, repo_url=REPO_URL, subset="default",
                    restart=False, profile=None, concurrency=None, wait=240, which=["uvicorn", "tunnel"], lines=60)
        base.update(cfg)
        d = Path(tempfile.mkdtemp(prefix="visoswap-colab-"))
        f = d / f"{name}.py"
        try:
            f.write_text(vs_remote.render(script, **base))
            os.chmod(f, 0o600)
            r = self.c(*exec_cmd("", self.session, f, timeout)[1:], mutating=name not in ("probe", "logs"), timeout=timeout + 60)
        finally:
            shutil.rmtree(d, ignore_errors=True)
        if r.skipped:
            return ""
        for line in r.out.splitlines()[-25:]:
            if name not in ("probe", "logs") and line.strip():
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

    def step(self, name: str, script: str, timeout: int, **cfg):
        out = self.remote(name, script, timeout, **cfg)
        if self.run.dry_run:
            return out
        ok, why = markers(out, name)
        if not ok:
            raise LaunchError(f"remote step '{name}' failed: {why}", f"see `colab_launch.py --logs`, then re-run (every step is idempotent)")
        return out

    def models(self, limit: int = 3300):
        """Model download runs as a detached remote job; poll it with short execs until it reports OK/FAIL."""
        t0 = self.clock()
        while True:
            out = self.remote("models", vs_remote.MODELS, 400, poll=200)
            if self.run.dry_run or "VS_OK models" in out:
                return
            if "VS_PENDING models" not in out:
                ok, why = markers(out, "models")
                raise LaunchError(f"remote step 'models' failed: {why}", "see /content/models.log via --logs; re-run (the download resumes)")
            if self.clock() - t0 > limit:
                raise LaunchError("model download is still running after %d min" % (limit // 60), "re-run the launcher; the download continues on the VM")
            self.rep.log("models: still downloading")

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
    webui = args.webui if args.webui is not None else {"on": True, "off": False}.get(cfg.get("VISOSWAP_WEBUI", ""))
    return {"concurrency": conc, "profile": prof, "webui": webui}


def preflight(args, cfg, rep, run, co: Colab):
    fixers = {"colab.login": lambda: run.interactive([co.exe, "usage"])}
    return P.resolve(lambda: P.colab_checks({**cfg, "COLAB_BIN": co.exe}, run), fixers, can_prompt(args), rep, args.dry_run)


def check(args, cfg, rep, run, co: Colab) -> dict:
    """Read-only (runner is in readonly mode): login state, units, session, token-on-VM."""
    checks = P.colab_checks({**cfg, "COLAB_BIN": co.exe}, run)
    vm = None
    if all(c.good for c in checks if c.id in ("colab.cli", "colab.login")) and any(c.id == "colab.login" for c in checks):
        d = choose_session(co.sessions(), co.session)
        if d["action"] == "reuse":
            co.session = d["session"]
            probe = co.probe()
            vm = bool(probe.get("token_file"))
            checks.append(P.Check("colab.session", "Colab session", "ok", f"'{co.session}' ({probe.get('gpu') or 'no GPU'})", blocking=False))
        elif d["action"] == "adopt":
            checks.append(P.Check("colab.session", "Colab session", "warn",
                                  f"a {d.get('hardware') or 'GPU'} is assigned on the server but unknown to the CLI; "
                                  f"launch adopts it (allocates nothing)", blocking=False))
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
    rep.step("Preflight: Colab CLI, login, compute units")
    preflight(args, cfg, rep, run, co)
    rep.step("Provision: session")
    if co.ensure_session(args.max_wait) is None:
        return {"ok": True, "state": "dry-run", "summary": "dry run: no session exists; the real run would request a GPU session, then set up and start the backend"}
    probe = co.probe()
    rep.log(f"GPU: {probe.get('gpu') or 'NONE'}; repo {probe.get('sha') or 'not cloned'}; models {probe.get('models', 0)}; "
            f"backend {'up' if probe.get('health') else 'down'}")
    if not probe.get("gpu"):
        raise LaunchError("the session has no GPU", "it was created as a CPU runtime: run --down, then launch again")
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
    knobs = args.concurrency is not None or args.profile is not None or args.webui is not None
    # an explicit key change, or a configured key the running backend does not enforce, needs a uvicorn restart
    if args.webui is False and (getattr(args, "no_api_key", False)
                                or not (getattr(args, "api_key_file", None) or cfg.get("VISOSWAP_API_KEY_FILE"))):
        raise LaunchError(
            "--no-webui needs an access key: the VM would serve an API with no UI and no key",
            "pass --api-key-file ~/.visoswap/api_key (mode 600), or leave the web UI on")
    key_change = bool(getattr(args, "api_key_file", None) or getattr(args, "no_api_key", False)
                      or (cfg.get("VISOSWAP_API_KEY_FILE") and healthy and auth_state(url) != "required"))
    knobs = knobs or key_change
    steps = plan_steps(probe, healthy, args.restart, bool(args.ref) or knobs, args.setup)
    rep.step("plan: " + (", ".join(steps) if steps else "nothing to do (already healthy)"))
    if not steps:
        if not healthy and url and not wait_until(lambda: co.health(url), 180, 10, co.sleep, co.clock,
                                                  lambda w: rep.log(f"[{w:4d}s] backend is up on the VM; waiting for {url}")):
            raise LaunchError("backend and tunnel run on the VM but the public URL is not healthy",
                              "check --logs tunnel; use --restart to restart both processes")
        return finish(args, url, rep)
    if "deps" in steps:
        co.step("deps", vs_remote.DEPS, 1800)
    repo_out = co.step("repo", vs_remote.REPO_STEP, 900)
    co.models()
    if args.setup:
        return {"ok": True, "state": "provisioned", "summary": "Colab provisioning complete (session, deps, repo, models).", "tunnel": cfg.get("TUNNEL_MODE")}
    if not quick and cfg.get("CF_TUNNEL_TOKEN") and (not probe.get("token_file") or args.refresh_token):
        co.upload_token(cfg["CF_TUNNEL_TOKEN"])
    code_changed = "VS_CHANGED 1" in (repo_out or "")
    extra = apply_api_key(args, cfg, rep, co)
    if args.webui is not None:
        extra["webui"] = args.webui
    out = co.step("start", vs_remote.START, 600, restart=bool(args.restart or code_changed or knobs), **settings_overrides(args, cfg), **extra)
    if run.dry_run:
        return {"ok": True, "state": "dry-run", "summary": "dry run complete", "url": url}
    if quick:
        m = re.search(r"VS_QUICK_URL (\S+)", out)
        if not m:
            raise LaunchError("quick tunnel started but no trycloudflare URL appeared", "run --logs tunnel")
        url = m.group(1)
    if not wait_until(lambda: co.health(url), 300, 10, co.sleep, co.clock, lambda w: rep.log(f"[{w:4d}s] waiting for {url}")):
        raise LaunchError("backend is up inside Colab but not reachable through the tunnel (Cloudflare 1033/502)",
                          "check the tunnel with --logs tunnel; the token or ingress (http://localhost:8000) may be wrong")
    check_auth(url, extra, rep)
    return finish(args, url, rep)


def finish(args, url, rep) -> dict:
    save_url("colab", url, rep, args.dry_run, not (args.no_clipboard or args.json))
    return {"ok": True, "state": "RUNNING", "healthy": True, "url": url, "mobile_url": url + "/mobile"}


def status(args, cfg, rep, run, co: Colab) -> dict:
    sess = co.sessions()
    d = choose_session(sess, co.session)
    if d["action"] == "adopt":
        # read-only: report it, never write the CLI's session store from --status (launch adopts it)
        hw = d.get("hardware") or "GPU"
        return {"ok": True, "state": "ORPHAN", "healthy": False, "url": public_url(cfg), "configured": bool(public_url(cfg)),
                "session": None, "orphan_endpoint": d.get("endpoint"), "gpu": hw, "adoptable": True,
                "summary": f"a {hw} is assigned on the server ({d.get('endpoint')}) but no local session tracks it; "
                           f"it burns compute units and cannot be stopped from here until launched (which adopts it)"}
    if d["action"] != "reuse":
        return {"ok": True, "state": "NO_SESSION", "healthy": False, "url": public_url(cfg), "configured": bool(public_url(cfg)),
                "summary": "no Colab session; launch to create one"}
    co.session = d["session"]
    probe = co.probe()
    url = resolve_url(cfg, probe)
    healthy = bool(url and co.health(url))
    state = "RUNNING" if probe.get("health") else "SESSION_ONLY"
    return {"ok": True, "state": state, "healthy": healthy, "url": url, "session": co.session, "gpu": probe.get("gpu"),
            "sha": probe.get("sha"), "uvicorn": probe.get("uvicorn"), "tunnel": probe.get("tunnel"),
            "uptime_s": probe.get("uvicorn_elapsed"), "settings": probe.get("uvicorn_env") or {},
            "configured": bool(url),
            "summary": f"session {co.session} ({probe.get('gpu')}): backend {'up' if probe.get('health') else 'down'}, public {'healthy' if healthy else 'not answering'}"}


def restart(args, cfg, rep, run, co: Colab) -> dict:
    d = co.resolve()          # adopts an orphan rather than leaving it unusable
    if d["action"] != "reuse":
        raise LaunchError("no Colab session to restart processes in", "run the launcher without --restart to create one")
    probe = co.probe()
    url = None if cfg.get("TUNNEL_MODE") == "quick" or args.tunnel == "quick" else resolve_url(cfg, probe)
    extra = apply_api_key(args, cfg, rep, co)
    if args.webui is not None:
        extra["webui"] = args.webui
    out = co.step("start", vs_remote.START, 600, restart=True, **settings_overrides(args, cfg), **extra)
    if run.dry_run:
        return {"ok": True, "state": "dry-run", "summary": "dry run: would restart uvicorn and the tunnel inside the same session", "url": url}
    m = re.search(r"VS_QUICK_URL (\S+)", out)
    if m:
        url = m.group(1)
    if not url:
        raise LaunchError("restarted, but no public URL is known", "set VISOSWAP_HOSTNAME in colab.env or use --logs tunnel")
    if not wait_until(lambda: co.health(url), 300, 10, co.sleep, co.clock, lambda w: rep.log(f"[{w:4d}s] waiting for {url}")):
        raise LaunchError("restarted, but the public URL is not healthy (Cloudflare 1033/502)", "run --logs both")
    check_auth(url, extra, rep)
    return finish(args, url, rep)


def down(args, cfg, rep, run, co: Colab) -> dict:
    d = co.resolve()          # adopting is how `down` can stop a runtime the CLI could not name before
    if d["action"] != "reuse":
        return {"ok": True, "state": "NO_SESSION", "summary": "no session to stop"}
    if not confirm(f"Stop Colab session '{co.session}'? The backend goes offline and a new T4 may be hard to get.", args.yes, rep):
        return {"ok": True, "state": "RUNNING", "summary": "aborted"}
    co.stop_session()
    if run.dry_run:
        return {"ok": True, "state": "dry-run", "summary": f"dry run: would stop session {co.session}"}
    return {"ok": True, "state": "NO_SESSION", "summary": f"stopped session {co.session}"}


def logs(args, co: Colab) -> dict:
    d = co.resolve()
    if d["action"] != "reuse":
        raise LaunchError("no Colab session", "launch first")
    out = co.remote("logs", vs_remote.LOGS, 120, which=["uvicorn", "tunnel"] if args.logs == "both" else [args.logs], lines=args.lines)
    lines = [l[:500] for l in out.splitlines() if not l.startswith("VS_")]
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
    ap.add_argument("--logs", nargs="?", const="both", choices=("uvicorn", "tunnel", "both"), help="show remote logs")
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
            with (contextlib.nullcontext() if args.dry_run else target_lock("colab", rep)):
                if args.down:
                    res = down(args, cfg, rep, run, co)
                elif args.restart and not args.setup:
                    res = restart(args, cfg, rep, run, co)
                else:
                    res = launch(args, cfg, rep, run, co)
        ok = res.pop("ok", True)
        rep.result(ok, **res)
        return 0 if ok else 1
    except LaunchError as e:
        rep.result(False, error=str(e), next=e.next_action,
                   **({"checks": [c.as_dict() for c in e.checks]} if hasattr(e, "checks") else {}))
        return 1
    except KeyboardInterrupt:
        rep.result(False, error="interrupted", next="re-run; every step is idempotent")
        return 130


if __name__ == "__main__":
    sys.exit(main())
