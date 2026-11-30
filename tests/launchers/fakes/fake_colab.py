#!/usr/bin/env python3
"""Fake `colab` CLI. State in $FAKE_DIR: sessions.txt (lines as the real CLI prints), calls.log."""
import json, os, sys
d = os.environ["FAKE_DIR"]
args = sys.argv[1:]
open(os.path.join(d, "calls.log"), "a").write(" ".join(args) + "\n")
sf = os.path.join(d, "sessions.txt")
cmd = args[0] if args else ""
def _count(name):
    """How many times `name` was called before this one (a file, so the count survives separate processes)."""
    p = os.path.join(d, name)
    n = int(open(p).read()) if os.path.exists(p) else 0
    open(p, "w").write(str(n + 1))
    return n

if cmd == "sessions":
    # FAKE_SESSIONS_FAIL=exit1|garbage makes the listing unusable, for the first FAKE_SESSIONS_FAIL_TIMES calls
    fail = os.environ.get("FAKE_SESSIONS_FAIL")
    if fail and _count("sessions_calls") < int(os.environ.get("FAKE_SESSIONS_FAIL_TIMES", "999")):
        if fail == "garbage":
            print("Traceback (most recent call last):\n  File \"cli.py\", line 9, in <module>\nRuntimeError: backend list unavailable")
            sys.exit(0)
        print("Error: failed to reach the Colab server (connection reset by peer)")
        sys.exit(1)
    if os.path.exists(sf) and open(sf).read().strip(): print(open(sf).read(), end="")
    else: print("[colab] No active sessions found on server.")   # what the real CLI prints
elif cmd == "new":
    if os.environ.get("FAKE_NEW_PRECONDITION"):
        print("TooManyAssignmentsError:                                    |\n[colab] Allocation refused (precondition failed)."); sys.exit(1)
    if os.environ.get("FAKE_NEW_FAIL"): print("Error: Service Unavailable"); sys.exit(1)
    if os.environ.get("FAKE_NEW_REJECT"):
        print("Error: Backend rejected accelerator L4: quota or entitlement. Try a different one (e.g. --gpu T4)."); sys.exit(1)
    gpu = args[args.index("--gpu") + 1] if "--gpu" in args else "T4"
    name = args[args.index("-s") + 1] if "-s" in args else gpu.lower()
    open(sf, "w").write(f"[{name}] gpu-{gpu.lower()}-fake | Hardware: {gpu} | Shape: Standard | Variant: GPU\n")
elif cmd == "exec":
    script = open(args[args.index("-f") + 1]).read()
    # FAKE_EXEC_DROP=<n>: the first n execs die with what a real dropped channel prints, then behave.
    if os.environ.get("FAKE_EXEC_HANG"):          # never answers: exercises the wall-clock cap
        import time as _t; _t.sleep(600)
    _drops = int(os.environ.get("FAKE_EXEC_DROP", "0") or 0)
    if _drops:
        _n = int(open(os.path.join(d, "exec_drops")).read()) if os.path.exists(os.path.join(d, "exec_drops")) else 0
        if _n < _drops:
            open(os.path.join(d, "exec_drops"), "w").write(str(_n + 1))
            sys.stderr.write("RuntimeError: Connection was lost.\n")
            sys.exit(1)
    if "VS_PROBE" in script:
        p = {"gpu": "Tesla T4", "deps_missing": [], "repo": True, "sha": "abc1234", "models": 7, "cloudflared": True,
             "token_file": bool(os.environ.get("FAKE_TOKEN_FILE")), "uvicorn": bool(os.environ.get("FAKE_UVICORN")), "tunnel": False, "health": False,
             "uvicorn_elapsed": 600 if os.environ.get("FAKE_UVICORN") else None, "uvicorn_env": {"VISOSWAP_PROCESS_WORKERS": "1"} if os.environ.get("FAKE_UVICORN") else {}}
        print("VS_PROBE " + json.dumps(p)); print("VS_OK probe")
    elif os.environ.get("FAKE_LOGS") and "VS_OK logs" in script:
        print("--- /content/uvicorn.log\nINFO started\nVISOSWAP_API_KEY=%s\nJWT eyJhbGciOiJIUzI1NiJ9abcdefghijklmnopqrstuv\nINFO done\nVS_OK logs" % os.environ.get("FAKE_LOG_SECRET", "s3cretvalue123"))
    elif os.environ.get("FAKE_EXEC_FAIL"):
        print("fatal: could not clone"); print("VS_FAIL %s boom" % os.environ["FAKE_EXEC_FAIL"])
    else:
        for step in ("deps", "repo", "models", "start", "logs"):
            if f'"VS_OK {step}"' in script or f"VS_OK {step}" in script:
                print(f"VS_OK {step}")
elif cmd == "usage" and os.path.exists(os.path.expanduser("~/.config/colab-cli/token.json")) and os.environ.get("FAKE_COLAB_EXPIRED"):
    _t = json.load(open(os.path.expanduser("~/.config/colab-cli/token.json")))   # legacy token file: valid only when refresh_token starts with GOOD
    if str(_t.get("refresh_token", "")).startswith("GOOD"): print("Current balance: 12.50 compute units\nUsage rate: 0.00/hr")
    else: print("invalid_grant", file=sys.stderr); sys.exit(1)
elif cmd == "usage":
    if os.environ.get("FAKE_USAGE_LOGIN") and os.environ.get("FAKE_COLAB_EXPIRED"):   # the user finished the login flow
        open(os.path.join(d, "logged_in"), "w").write("1")
    if os.path.exists(os.path.join(d, "logged_in")) or not os.environ.get("FAKE_COLAB_EXPIRED"):
        print("Current balance: %s compute units\nUsage rate: 0.00/hr\nActive assignments: 1" % os.environ.get("FAKE_UNITS", "12.50"))
    else:
        print("To authorize colab-cli, visit this URL:\n  https://accounts.google.com/o/oauth2/auth?client_id=abc&redirect_uri=urn%3Aietf&scope=x&state=s1", file=sys.stderr, flush=True)
        _code = sys.stdin.readline().strip()   # piped by the relay login; EOF (no stdin) -> fails like the real CLI
        if _code == "GOODCODE-123456789":
            open(os.path.join(d, "logged_in"), "w").write("1")
            print("Current balance: 12.50 compute units\nUsage rate: 0.00/hr")
            sys.exit(0)
        print("EOFError" if not _code else "invalid_grant", file=sys.stderr); sys.exit(1)
elif cmd == "stop":
    # The real CLI exits 0 even for an unknown session, and its row is gone afterwards. FAKE_STOP_KEEP=1
    # leaves the row in place (a stop that silently did nothing).
    name = args[args.index("-s") + 1] if "-s" in args else ""
    if not os.environ.get("FAKE_STOP_KEEP") and os.path.exists(sf):
        keep = [l for l in open(sf).read().splitlines() if f"[{name}]" not in l]
        open(sf, "w").write("\n".join(keep) + ("\n" if keep else ""))
    print("ok")
elif cmd == "upload":
    print("ok")
