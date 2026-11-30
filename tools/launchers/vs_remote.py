"""Python source executed ON the Colab VM through `colab exec -f`. Each script prints a final
``VS_OK <step>`` or ``VS_FAIL <step> <why>`` marker; the launcher keys off that (colab exec's own
exit status is not reliable). No script ever prints the tunnel token. Config is injected as JSON
(no secrets: the token travels as a 600 file via `colab upload`)."""
from __future__ import annotations

import inspect
import json
import subprocess
import re

HEADER = '''
import json, os, re, shutil, subprocess, sys, time, glob, importlib.util, urllib.request
CFG = json.loads(r"""__CFG__""")
REPO = CFG["repo_dir"]; MODELS = REPO + "/model_assets_owned"
def sh(cmd, timeout=None):
    r = subprocess.run(cmd, shell=isinstance(cmd, str), capture_output=True, text=True, timeout=timeout)
    return r.returncode, (r.stdout + r.stderr)
def pgrep(pat):
    rc, out = sh(["pgrep", "-f", pat]); return [p for p in out.split() if p.isdigit() and int(p) != os.getpid()]
def local_health():
    try:
        return '"ok"' in urllib.request.urlopen("http://127.0.0.1:8000/api/health", timeout=5).read(2000).decode()
    except Exception:
        return False
'''

PROBE = HEADER + '''
import shutil
def has(mod): return importlib.util.find_spec(mod) is not None
mods = ["onnxruntime", "pydantic_settings", "yt_dlp", "ftfy", "regex", "numexpr", "onnxsim", "kornia", "skimage", "psutil", "onnx", "fastapi", "uvicorn", "aiosqlite", "httpx", "cv2", "PIL", "requests", "tqdm", "pydantic"]
rc, gpu = sh("nvidia-smi --query-gpu=name --format=csv,noheader")
rc2, sha = sh(["git", "-C", REPO, "rev-parse", "--short", "HEAD"])
def uvicorn_info():
    # uptime and the whitelisted (non-secret) env of the running backend, for the dashboard
    for pid in pgrep("uvicorn backend.main"):
        info = {"elapsed": None, "env": {}}
        rc, out = sh(["ps", "-o", "etimes=", "-p", pid])
        if rc == 0 and out.strip().isdigit(): info["elapsed"] = int(out.strip())
        try:
            raw = open("/proc/%s/environ" % pid, "rb").read().split(b"\\0")
            e = dict(x.decode(errors="replace").split("=", 1) for x in raw if b"=" in x)
            info["env"] = {k: e[k] for k in ("GENERATION_CONCURRENCY", "VISOSWAP_PROCESS_WORKERS", "VISOSWAP_PROFILE",
                                             "VISOSWAP_WEBUI") if k in e}
        except Exception:
            pass
        return info
    return {"elapsed": None, "env": {}}
_ui = uvicorn_info()
print("VS_PROBE " + json.dumps({
    "uvicorn_elapsed": _ui["elapsed"], "uvicorn_env": _ui["env"],
    "gpu": gpu.strip().splitlines()[0] if rc == 0 and gpu.strip() else None,
    "deps_missing": [m for m in mods if not has(m)],
    "repo": os.path.isdir(REPO + "/.git"), "sha": sha.strip() if rc2 == 0 else None,
    "models": len(glob.glob(MODELS + "/*.onnx")),
    "cloudflared": bool(shutil.which("cloudflared")),
    "token_file": os.path.isfile(CFG["token_file"]),
    "uvicorn": bool(pgrep("uvicorn backend.main")), "tunnel": bool(pgrep("cloudflared tunnel")),
    "health": local_health()}))
print("VS_OK probe")
'''

# Dependency install runs as a DETACHED job on the VM, like the model download: one blocking `colab exec` for the whole
# install gave no output for up to 31 minutes, and a stalled one looked exactly like a slow one. The launcher polls this
# script with short execs. CFG start=True (first poll) may start the job; later polls only watch it; kill=True ends it.
DEPS = HEADER + '''
LOG = "/content/deps.log"; JOB = "/content/deps_job.py"
JOB_CODE = r"""
import importlib.util, shutil, subprocess, sys
def sh(cmd, timeout=None):
    r = subprocess.run(cmd, shell=isinstance(cmd, str), capture_output=True, text=True, timeout=timeout)
    return r.returncode, (r.stdout + r.stderr)
def stream(cmd, timeout):          # output goes straight to the log, so the launcher can see it move
    print("$", cmd if isinstance(cmd, str) else " ".join(cmd[1:]), flush=True)
    try:
        return subprocess.run(cmd, shell=isinstance(cmd, str), timeout=timeout).returncode
    except subprocess.TimeoutExpired:
        print("timed out after %d s" % timeout, flush=True); return 124
def fail(why):
    print("DEPS_FAIL " + why, flush=True); sys.exit(0)
PIP = {"pydantic_settings": "pydantic-settings", "yt_dlp": "yt-dlp", "ftfy": "ftfy", "regex": "regex", "numexpr": "numexpr",
       "onnxsim": "onnxsim", "kornia": "kornia", "skimage": "scikit-image", "psutil": "psutil", "onnx": "onnx",
       "fastapi": "fastapi", "uvicorn": "uvicorn[standard]", "aiosqlite": "aiosqlite", "httpx": "httpx", "multipart": "python-multipart",
       "cv2": "opencv-python", "PIL": "Pillow", "requests": "requests", "tqdm": "tqdm", "pydantic": "pydantic"}   # the last five were missing on the first real L4 deploy
need = [p for m, p in PIP.items() if importlib.util.find_spec(m) is None]
def pip(*a):
    if stream([sys.executable, "-u", "-m", "pip", "install", "--progress-bar", "off", "--no-cache-dir", *a], 1500):
        fail("pip " + " ".join(a)[:80])
if need:
    print("installing:", " ".join(need), flush=True); pip(*need)
if not shutil.which("ffmpeg") or not shutil.which("aria2c"):
    # aria2c is the model downloader's parallel fetch: one `requests` stream measured
    # 16 kB/s from this host, where 16 aria2 connections finish the same 261 MB file in
    # seconds. Same apt call, so the extra package costs no time.
    sh("apt-get update -qq && apt-get install -y -qq ffmpeg aria2 >/dev/null 2>&1", timeout=600)
# onnxruntime-gpu must match torch's CUDA major (same rule as visoswap_kaggle.ipynb cell 4); torch is never touched
rc, cu = sh([sys.executable, "-c", "import torch;print((torch.version.cuda or '0').split('.')[0])"])
cu = cu.strip().splitlines()[-1] if cu.strip() else "0"
rc, prov = sh([sys.executable, "-c", "import onnxruntime as o;v=tuple(int(x) for x in o.__version__.split('.')[:2]);print('CUDAExecutionProvider' in o.get_available_providers(), v>=(1,27))"])
# the provider list only says the wheel was BUILT with CUDA: also require the wheel generation to match torch's CUDA major
# (onnxruntime-gpu >=1.27 is CUDA 13, older is CUDA 12), otherwise the libraries will not load at session creation
if not prov.strip().startswith("True") or prov.strip().endswith("True") != (cu != "12"):
    print("CUDA major from torch:", cu, "| installed onnxruntime:", prov.strip(), flush=True)
    stream([sys.executable, "-m", "pip", "uninstall", "-y", "onnxruntime", "onnxruntime-gpu"], 600)
    if cu == "12":
        pip("onnxruntime-gpu>=1.20,<1.27", "nvidia-cudnn-cu12", "nvidia-cuda-runtime-cu12", "nvidia-cublas-cu12", "nvidia-cufft-cu12", "nvidia-curand-cu12", "nvidia-cusolver-cu12", "nvidia-cusparse-cu12", "nvidia-nvjitlink-cu12")
    else:
        pip("onnxruntime-gpu>=1.27")
        # The CUDA 13 image ships TWO cuDNN wheels that unpack into ONE directory: nvidia-cudnn-cu13
        # (what torch wants) and an orphan nvidia-cudnn-cu12. Both write nvidia/cudnn/lib/libcudnn*.so.9,
        # and last writer wins per file, so the tree ends up a mix of CUDA-12-built and CUDA-13-built
        # objects. cuDNN Frontend then rejects Conv nodes ("OP not supported by CUDNN Frontend") and the
        # face restorer dies on every frame. Rewriting cu13's own files last makes every shared name a
        # cu13 build. Deliberately do NOT uninstall the orphan: uninstalling by RECORD would delete .so
        # files cu13 also needs, and it is harmless once cu13 is written last. Pin no version: any cu13
        # build is coherent, a pin would only rot.
        pip("--force-reinstall", "--no-deps", "nvidia-cudnn-cu13")
    rc, prov = sh([sys.executable, "-c", "import onnxruntime as o;print('CUDAExecutionProvider' in o.get_available_providers())"])
    if "True" not in prov: fail("CUDAExecutionProvider missing after install")
print("DEPS_OK", flush=True)
"""
# --- job control
def log_text():
    return open(LOG, errors="replace").read() if os.path.exists(LOG) else ""
if CFG.get("kill"):
    for p in pgrep(JOB):
        try: os.killpg(int(p), 9)          # the job leads its own group: pip and apt die with it
        except Exception: sh(["kill", "-9", p])
    print("VS_FAIL deps killed by the launcher"); sys.exit(0)
if CFG.get("start") and not pgrep(JOB):
    open(JOB, "w").write(JOB_CODE)
    subprocess.Popen([sys.executable, "-u", JOB], stdin=subprocess.DEVNULL, stdout=open(LOG, "w"), stderr=subprocess.STDOUT, start_new_session=True)
    print("deps job started")
t0 = time.time()
while time.time() - t0 < CFG.get("poll", 30):
    if not pgrep(JOB): break
    time.sleep(2)
log = log_text()
lines = [l for l in log.strip().splitlines() if l.strip()]
if pgrep(JOB):
    quiet = int(time.time() - os.path.getmtime(LOG)) if os.path.exists(LOG) else 0
    print("VS_PENDING deps %d %s" % (quiet, lines[-1][:140] if lines else ""))
elif "DEPS_OK" in lines[-1:]:
    print("VS_OK deps")
else:
    print(log[-800:])
    why = lines[-1][len("DEPS_FAIL "):] if lines and lines[-1].startswith("DEPS_FAIL ") else "the install job ended without a result"
    print("VS_FAIL deps " + why[:120])
'''

REPO_STEP = HEADER + '''
ref = CFG["ref"]; url = CFG["repo_url"]
os.makedirs(REPO, exist_ok=True)
if not os.path.isdir(REPO + "/.git"):
    sh(["git", "-C", REPO, "init", "-q"])
sh(["git", "-C", REPO, "remote", "remove", "origin"]); sh(["git", "-C", REPO, "remote", "add", "origin", url])
before = sh(["git", "-C", REPO, "rev-parse", "HEAD"])[1].strip()
# --progress, and no -q: `colab exec` counts *idle* seconds, so a silent fetch starves the channel and the
# whole call wedges there instead of failing (seen as 10 min of "still waiting for the VM"). Progress lines
# keep it alive and say what is happening. --filter drops the model blobs, which `models` fetches separately.
print("VS_LINE repo: fetching " + ref, flush=True)
rc, out = sh(["git", "-C", REPO, "fetch", "--progress", "--depth", "1", "--filter=blob:none", "origin", ref], timeout=600)
if rc: print(out[-500:]); print("VS_FAIL repo fetch " + ref); sys.exit(0)
print("VS_LINE repo: fetched " + ref, flush=True)
rc, out = sh(["git", "-C", REPO, "checkout", "-q", "-f", "FETCH_HEAD"])   # untracked/ignored model_assets_owned survives
if rc: print(out[-500:]); print("VS_FAIL repo checkout"); sys.exit(0)
after = sh(["git", "-C", REPO, "rev-parse", "HEAD"])[1].strip()
print("VS_LINE repo: at " + after[:8], flush=True)
print("VS_CHANGED " + ("1" if before != after else "0"), after[:8])
print("VS_OK repo")
'''

MODELS = HEADER + '''
# The download can take many minutes and a blocking `colab exec` stalled on the first L4 deploy, so it runs as a
# detached job (own session, log /content/models.log). This script starts it if needed, then polls briefly; the
# launcher calls it again until it prints VS_OK / VS_FAIL (VS_PENDING = still running).
LOG = "/content/models.log"; JOB = "/content/models_job.py"
code = ("import os,sys;sys.path.insert(0,%r)\\nfrom pathlib import Path\\nfrom visoswap.models.bootstrap import repair, FAST\\n"
        "r=repair(models_dir=Path(%r),mode=FAST,subset=%r)\\nprint('BOOT_OK' if r.ok else 'BOOT_INCOMPLETE', len(r.present), flush=True)") % (REPO, MODELS, CFG["subset"])
os.makedirs(MODELS, exist_ok=True)
if CFG.get("start", True) and not pgrep(JOB):
    open(JOB, "w").write(code)
    env = dict(os.environ, MODELS_DIR=MODELS, MODELS_SUBSET=CFG["subset"], PYTHONPATH=REPO)
    _extra = str(CFG.get("extra_models") or "").strip()
    if _extra and _extra.lower() != "none":
        env["VISOSWAP_EXTRA_MODELS"] = _extra
    subprocess.Popen([sys.executable, "-u", JOB], cwd=REPO, env=env, stdout=open(LOG, "w"), stderr=subprocess.STDOUT, start_new_session=True)
    print("models job started")
t0 = time.time()
while time.time() - t0 < CFG.get("poll", 200):
    if not pgrep(JOB): break
    time.sleep(5)
log = open(LOG, errors="replace").read() if os.path.exists(LOG) else ""
if pgrep(JOB): print("VS_PENDING models " + " ".join(log.strip().splitlines()[-1:])[:120])
elif "BOOT_OK" in log: print("VS_OK models")
else: print(log[-500:]); print("VS_FAIL models bootstrap incomplete")
'''

START = HEADER + '''
import shutil
restart = CFG["restart"]; tok = CFG["token_file"]; restart_tunnel = CFG.get("restart_tunnel")
__TUNNEL__
CLOUDFLARED_URL = "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64"
def _read_log():
    try:
        return open("/content/tunnel.log", errors="replace").read()
    except Exception:
        return ""
def note(msg):
    # `colab exec` output is lost when the launcher times out; this file stays on the VM and --logs start reads it
    line = time.strftime("%H:%M:%S ") + msg
    print(line, flush=True)
    try:
        with open("/content/start.log", "a") as f: f.write(line + "\\n")
    except Exception:
        pass
note("start script running")
def _download(tmp):
    note("downloading cloudflared")
    rc, out = fetch_file(CLOUDFLARED_URL, tmp)
    note("download finished, exit %s" % rc)
    return rc, out
def _install(tmp, dest):
    try:
        os.chmod(tmp, 0o755); shutil.move(tmp, dest); return True
    except Exception:
        return False
def _version_ok():
    try:
        rc, _ = sh(["cloudflared", "--version"], timeout=30); return rc == 0
    except subprocess.TimeoutExpired:
        return False
if not shutil.which("cloudflared"):
    # a failed download used to leave nothing behind and the next Popen crashed with only "no completion marker"
    _ok, _why = install_cloudflared(_download, _install, _version_ok, "/tmp/cloudflared.dl", "/usr/local/bin/cloudflared", 3, time.sleep)
    if not _ok:
        print("cloudflared: " + (_why or "download failed"))
        print("VS_FAIL start cloudflared download failed"); sys.exit(0)
# --- settings: explicit override > running process env > state file from the last launch > defaults.
# Read BEFORE anything is killed. Only whitelisted, non-secret keys are ever read or printed.
KEYS = ["GENERATION_CONCURRENCY", "VISOSWAP_PROFILE", "VISOSWAP_PROCESS_WORKERS", "MODELS_SUBSET", "MODELS_VERIFY_MODE", "VISOSWAP_EXTRA_MODELS", "VISOSWAP_WEBUI"]
STATE = "/content/visoswap_launch.json"
prev, src = {}, "defaults"
for pid in pgrep("uvicorn backend.main"):
    try:
        raw = open("/proc/%s/environ" % pid, "rb").read().split(b"\\0")
        e = dict(x.decode(errors="replace").split("=", 1) for x in raw if b"=" in x)
        prev, src = {k: e[k] for k in KEYS if k in e}, "running process"
        break
    except Exception:
        pass
if src == "defaults" and os.path.isfile(STATE):
    try:
        prev, src = {k: v for k, v in json.load(open(STATE)).items() if k in KEYS}, "state file"
    except Exception:
        pass
__MERGE__
settings = merge_settings(prev, src, CFG)
print("VS_SETTINGS " + json.dumps({"from": src, **settings}))
try: json.dump(settings, open(STATE, "w"))
except Exception: pass
if src == "defaults" and (restart or not pgrep("uvicorn backend.main")):
    print("VS_NOTE no earlier settings found (uvicorn is not running and there is no state file): using the defaults, i.e. the backend's own worker policy and profiling off")
if restart_tunnel and not restart:
    # Only the tunnel: uvicorn, its settings, its API key and the engine workers must survive untouched.
    _old = pgrep("cloudflared tunnel")
    for p in _old: sh(["kill", p])
    _t = time.time()
    while time.time() - _t < 20 and any(os.path.exists("/proc/" + p) for p in _old): time.sleep(1)
    for p in _old:
        if os.path.exists("/proc/" + p): sh(["kill", "-9", p])
    time.sleep(1)
if restart:
    # the engine's worker processes outlive uvicorn and keep the GPU busy: stop them too
    old = pgrep("uvicorn backend.main") + pgrep("cloudflared tunnel") + pgrep("engine-worker") + pgrep("multiprocessing.spawn")
    for p in old: sh(["kill", p])
    t_kill = time.time()
    while time.time() - t_kill < 20 and any(os.path.exists("/proc/" + p) for p in old): time.sleep(1)
    for p in old:
        if os.path.exists("/proc/" + p): sh(["kill", "-9", p])
    time.sleep(1)
env = dict(os.environ, MODELS_DIR=MODELS, PYTHONPATH=REPO)
for _k in KEYS: env.pop(_k, None)
env.update(settings)
# API key: only ever read from the 600 file the launcher uploaded (never from CFG, argv, logs or the state file).
# No file = auth off. The value goes into the uvicorn env only and is never printed.
env.pop("VISOSWAP_API_KEY", None)
_kf = CFG.get("api_key_file") or ""
if CFG.get("api_key_remove") and os.path.isfile(_kf):
    os.remove(_kf)
if _kf and os.path.isfile(_kf):
    os.chmod(_kf, 0o600)
    _key = open(_kf).read().strip()
    if _key: env["VISOSWAP_API_KEY"] = _key
print("VS_AUTH " + ("required" if env.get("VISOSWAP_API_KEY") else "off"))
# The mode this process will serve. API only with no key cannot boot (backend refuses),
# so say it here rather than letting the restart fail with a traceback in uvicorn.log.
print("VS_WEBUI " + ("off" if env.get("VISOSWAP_WEBUI") == "off" else "on"))
if env.get("VISOSWAP_WEBUI") == "off" and not env.get("VISOSWAP_API_KEY"):
    print("VS_ERROR VISOSWAP_WEBUI=off needs an access key: refusing to start an open API", flush=True)
    raise SystemExit(2)
_cu = subprocess.run([sys.executable, "-c", "import torch;print((torch.version.cuda or '0').split('.')[0])"], capture_output=True, text=True).stdout.strip()
# CUDA 12 only (pip-installed cuDNN); on CUDA 13 images torch's own libs are used and extra paths break cuDNN
libs = [] if _cu != "12" else [p for pat in ("/usr/local/lib/python3*/dist-packages/nvidia/*/lib", "/usr/local/lib/python3*/site-packages/nvidia/*/lib") for p in glob.glob(pat)]
if libs: env["LD_LIBRARY_PATH"] = ":".join(libs + [env.get("LD_LIBRARY_PATH", "")])
note("checking the backend")
if not pgrep("uvicorn backend.main"):
    subprocess.Popen([sys.executable, "-m", "uvicorn", "backend.main:app", "--host", "127.0.0.1", "--port", "8000"], cwd=REPO, env=env,
                     stdout=open("/content/uvicorn.log", "w"), stderr=subprocess.STDOUT, start_new_session=True)
    print("uvicorn started")
def start_tunnel():
    if os.path.isfile(tok):
        os.chmod(tok, 0o600)
        cmd = ["cloudflared", "tunnel", "--no-autoupdate", "--protocol", "http2", "run", "--token-file", tok, "--url", "http://127.0.0.1:8000"]   # token stays out of argv
    else:
        cmd = ["cloudflared", "tunnel", "--no-autoupdate", "--url", "http://127.0.0.1:8000"]
    subprocess.Popen(cmd, stdout=open("/content/tunnel.log", "w"), stderr=subprocess.STDOUT, start_new_session=True)
    print("tunnel started (named)" if os.path.isfile(tok) else "tunnel started (quick)")

def tunnel_up():
    """Ready = the process is alive AND its log says it connected. A process alone is not a tunnel."""
    if not pgrep("cloudflared tunnel"):
        return False
    log = _read_log()
    if not tunnel_ready(log, _named):
        return False
    m = re.search(r"https://[a-zA-Z0-9-]+\\.trycloudflare\\.com", log)
    if m and not _named: print("VS_QUICK_URL " + m.group(0))
    return True

def ensure_tunnel():
    # the only place that starts one: a running cloudflared is kept (a second one would share, and truncate, its log)
    if not pgrep("cloudflared tunnel"):
        start_tunnel()

def stop_tunnel():
    old = pgrep("cloudflared tunnel")
    for p in old: sh(["kill", p])
    t_kill = time.time()
    while time.time() - t_kill < 15 and any(os.path.exists("/proc/" + p) for p in old): time.sleep(1)
    for p in old:
        if os.path.exists("/proc/" + p): sh(["kill", "-9", p])
    time.sleep(1)

note("waiting for the backend")
t0 = time.time()
while time.time() - t0 < CFG["wait"]:
    if local_health(): break
    time.sleep(5)
if not local_health(): print("VS_FAIL start uvicorn not healthy; tail /content/uvicorn.log"); sys.exit(0)
note("starting the tunnel")
_named = os.path.isfile(tok)
# one retry at most, and only the tunnel: uvicorn and the engine workers are fine by now
if not bring_up_tunnel(ensure_tunnel, stop_tunnel, tunnel_up, 2, 120, lambda: tunnel_tail(_read_log())):
    print("VS_FAIL start tunnel did not connect"); sys.exit(0)
print("VS_OK start")
'''

# `colab exec` sometimes never delivers a script, or loses its reply. So START runs as a detached job and this short
# script starts it and watches it. The run id makes a re-sent poll safe: one job per id, whatever got lost.
START_RUN = HEADER + '''
import base64
JOB = "/content/start_job.py"; JOB_LOG = "/content/start_job.log"; JOB_ID = "/content/start_job.id"
def read(p):
    return open(p, errors="replace").read() if os.path.exists(p) else ""
if read(JOB_ID) != CFG["run_id"]:
    for p in pgrep(JOB):                       # a job left by an earlier launch: its settings are stale
        try: os.killpg(int(p), 9)              # uvicorn and cloudflared run in sessions of their own and survive
        except Exception: sh(["kill", "-9", p])
    open(JOB, "w").write(base64.b64decode(CFG["job"]).decode())
    subprocess.Popen([sys.executable, "-u", JOB], stdin=subprocess.DEVNULL, stdout=open(JOB_LOG, "w"), stderr=subprocess.STDOUT, start_new_session=True)
    open(JOB_ID, "w").write(CFG["run_id"])
    print("start job started")
t0 = time.time()
while pgrep(JOB) and time.time() - t0 < CFG["poll"]:
    time.sleep(2)
running = pgrep(JOB)                           # asked before the log is read, so a finished job's log is complete
lines = read(JOB_LOG).split("\\n")[:-1]          # whole lines only
print("VS_ACK start")
for line in lines[CFG["seen"]:]:
    print("VS_LINE " + line)
if running:
    print("VS_PENDING start")
elif "VS_OK start" in lines:
    print("VS_OK start")
else:
    why = [l[len("VS_FAIL start "):] for l in lines if l.startswith("VS_FAIL start ")]
    print("VS_FAIL start " + (why[-1] if why else "the start job ended without a result: " + (lines[-1] if lines else "no output"))[:160])
'''

LOGS = HEADER + '''
for name in CFG["which"]:
    p = "/content/%s.log" % name
    print("--- " + p)
    if os.path.exists(p): print("".join(open(p, errors="replace").readlines()[-CFG["lines"]:]))
print("VS_OK logs")
'''


def merge_settings(prev, src, CFG):
    """prev = env of the running uvicorn / saved state; CFG holds explicit overrides (None = keep)."""
    settings = dict(prev)
    if CFG.get("concurrency") == "auto":
        settings.pop("GENERATION_CONCURRENCY", None)
    elif CFG.get("concurrency"):
        settings["GENERATION_CONCURRENCY"] = str(CFG["concurrency"])
    if CFG.get("profile") is not None:
        settings["VISOSWAP_PROFILE"] = "1" if CFG["profile"] else "0"
    if CFG.get("webui") is not None:
        settings["VISOSWAP_WEBUI"] = "on" if CFG["webui"] else "off"
    settings.setdefault("MODELS_SUBSET", CFG["subset"])
    settings.setdefault("MODELS_VERIFY_MODE", "fast")
    # None = keep what the VM already runs with. "none" (or empty) clears it, and
    # a cleared value is popped rather than stored so the saved state cannot
    # resurrect it. The literal word "none" must never reach the VM as a model.
    _extra = CFG.get("extra_models")
    if _extra is not None:
        if str(_extra).strip().lower() in ("", "none"):
            settings.pop("VISOSWAP_EXTRA_MODELS", None)
        else:
            settings["VISOSWAP_EXTRA_MODELS"] = str(_extra).strip()
    if src == "defaults":    # nothing known about an earlier run: profiling off, and no worker env at all (the backend picks its own policy)
        settings.setdefault("VISOSWAP_PROFILE", "0")
    return settings


CLOUDFLARED_URL = "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64"

def redact_token_runs(line: str) -> str:
    """A run of 30+ token-like characters becomes <redacted>. Used on log lines before they are printed."""
    return re.sub(r"[A-Za-z0-9_\-+/=]{30,}", "<redacted>", line)

def tunnel_ready(log: str, named: bool) -> bool:
    """Ready = the tunnel actually connected. A live process alone is not a tunnel (it may retry forever)."""
    if named:
        return "Registered tunnel connection" in log
    return re.search(r"https://[a-zA-Z0-9-]+\.trycloudflare\.com", log) is not None

def tunnel_tail(log: str, lines: int = 5) -> list:
    """The last few log lines, with token-like runs removed. Never the token, never the token file."""
    rows = [l for l in log.splitlines() if l.strip()]
    return [redact_token_runs(l)[:300] for l in rows[-lines:]]

def bring_up_tunnel(start, stop, ready, attempts: int = 2, seconds: float = 120, tail=None, log=print,
                    sleep=None, clock=None):
    """Start the tunnel and wait until it really connected. One restart (tunnel only), then the redacted tail.
    -> True when it connected. `ready` decides, so 'the process is alive' can never pass for a tunnel."""
    import time as _time
    sleep = sleep or _time.sleep
    clock = clock or _time.time
    for i in range(attempts):
        start()
        t_end = clock() + seconds
        while clock() < t_end:
            if ready():
                return True
            sleep(2)
        if i < attempts - 1:
            log("tunnel did not connect within %ds; restarting cloudflared once" % seconds)
            stop()
    if tail:
        for line in tail():
            log(line)
    return False

def fetch_file(url: str, tmp: str, limit: int = 90):
    """One bounded download. -> (exit code, output). argv, not a shell string: on timeout the process that gets
    killed is curl itself. Through a shell only the shell dies, and the call keeps waiting on curl's pipes."""
    cmd = ["curl", "-fsSL", "--connect-timeout", "15", "--speed-limit", "10000", "--speed-time", "30",
           "--max-time", str(limit), url, "-o", tmp]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=limit + 15)
    except subprocess.TimeoutExpired:
        return 124, "download timed out"
    return r.returncode, r.stdout + r.stderr

def install_cloudflared(download, install, version_ok, tmp: str, dest: str, tries: int = 3, sleep=None):
    """Download to a temporary file, retry, move into place only on success, then check --version.
    -> (ok, short last reason). A half-written file never lands in place."""
    last = ""
    for i in range(tries):
        if i and sleep:
            sleep(5)
        rc, out = download(tmp)
        if rc == 0 and install(tmp, dest):
            if version_ok():
                return True, ""
            last = "cloudflared --version failed"
            continue
        last = ((out.strip().splitlines() or [""])[-1] or "exit %s" % rc)[:160]
    return False, last

def render(script: str, **cfg) -> str:
    if "__MERGE__" in script:
        script = script.replace("__MERGE__", inspect.getsource(merge_settings))
    if "__TUNNEL__" in script:
        script = script.replace("__TUNNEL__", "\n".join(
            inspect.getsource(f) for f in (redact_token_runs, tunnel_ready, tunnel_tail, bring_up_tunnel, fetch_file, install_cloudflared)))
    return script.replace("__CFG__", json.dumps(cfg))
