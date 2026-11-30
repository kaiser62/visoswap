"""Adopt a server-side Colab assignment into the CLI's own local session store.

Why this exists
---------------
`colab new` is the only way the CLI creates a session, and it fails with HTTP 503
("Service Unavailable") while Google has no L4 capacity. The same Colab account can
still hold a perfectly good L4 that the CLI does not know about -- started from the
Colab web UI, or left behind by an earlier CLI that crashed after assigning. The CLI
prints such a runtime as an ORPHAN row:

    [?] gpu-l4-s-abc123 | Hardware: L4 | Shape: Standard | Variant: GPU

The name is the literal "?" because no local state exists, so every command that takes
`-s <name>` refuses it ("Session '?' not found") and `colab stop` cannot end it either --
the GPU keeps burning compute units with no way to use or release it from the CLI.

`GET /tun/m/assignments` already returns everything needed to adopt: the endpoint plus a
runtime proxy token and URL (`ListedAssignment.runtime_proxy_info`). Writing that into the
CLI's `sessions.json` in the `SessionState` shape makes the runtime a first-class session:
`colab sessions`/`status`/`exec`/`stop` all work, and the CLI re-mints the proxy token by
endpoint match once it is within TOKEN_REFRESH_MARGIN of expiry (colab_cli/common.py).
Adoption therefore costs one listing call and allocates nothing, so it spends no compute
units and never competes with a real allocation.

How it runs
-----------
`colab_cli` is only importable from the interpreter that owns the `colab` console script
(a uv tool venv on macOS, the container python in Docker). The launcher usually runs from
a DIFFERENT interpreter, so this module ships plain source (`ADOPT_SRC`) that the launcher
executes with `interpreter_for()`'s interpreter, not with its own.

Nothing here prints or returns the proxy token: the child writes it straight into the CLI
store and reports only the non-secret fields.
"""
from __future__ import annotations

import json
import re
import shutil
import sys
from pathlib import Path
from typing import Optional

#: Marker the child prints on success (`VS_ADOPT {json}`), matching vs_remote's convention.
MARKER = "VS_ADOPT"

#: Child program: argv = [endpoint or "", session name]. Prints MARKER + a JSON object
#: without secrets, or `VS_ADOPT_ERROR <why>` and exits non-zero.
ADOPT_SRC = r'''
import json, sys

endpoint, name = (sys.argv[1] if len(sys.argv) > 1 else ""), (sys.argv[2] if len(sys.argv) > 2 else "colab")

def fail(why):
    print("VS_ADOPT_ERROR " + str(why))
    raise SystemExit(1)

try:
    from colab_cli.common import state
    from colab_cli.state import SessionState
except Exception as e:                                  # colab_cli not importable here
    fail("cannot import colab_cli: %s" % (e,))

VARIANTS = {0: "DEFAULT", 1: "GPU", 2: "TPU"}
SHAPES = {0: "STANDARD", 1: "HIGH_RAM"}

def flat(v, table):
    """Enum (int or str valued) -> the plain string SessionState stores."""
    raw = getattr(v, "value", v)
    if isinstance(raw, int) and raw in table:
        return table[raw]
    if isinstance(raw, str) and raw in set(table.values()):
        return raw
    return table.get(raw, "DEFAULT" if table is VARIANTS else "STANDARD")

try:
    assignments = state.client.list_assignments()
except SystemExit:
    raise
except Exception as e:
    fail("cannot list assignments: %s" % (e,))

if not assignments:
    fail("no server-side assignment to adopt")
pick = None
if endpoint:
    pick = next((a for a in assignments if a.endpoint == endpoint), None)
    if pick is None:
        fail("assignment %s is gone" % endpoint)
else:
    if len(assignments) > 1:
        fail("%d assignments; name the endpoint" % len(assignments))
    pick = assignments[0]

info = pick.runtime_proxy_info
s = SessionState(
    name=name,
    token=info.token,
    url=info.url,
    endpoint=pick.endpoint,
    token_expires_at=info.expires_at(),
    variant=flat(pick.variant, VARIANTS),
    # Accelerator is a str enum whose value IS the label ("L4"); the int table never applies.
    accelerator=str(getattr(pick.accelerator, "value", pick.accelerator)),
    machine_shape=flat(pick.machine_shape, SHAPES),
)
try:
    state.store.add(s)
except Exception as e:
    fail("cannot write the session store: %s" % (e,))
print("VS_ADOPT " + json.dumps({
    "name": name, "endpoint": pick.endpoint, "url": info.url,
    "accelerator": s.accelerator, "variant": s.variant, "machine_shape": s.machine_shape,
    "expires_at": s.token_expires_at.isoformat() if s.token_expires_at else None,
}))
'''


def interpreter_for(colab_exe: Optional[str]) -> Optional[str]:
    """Interpreter that owns the `colab` console script, from its shebang; None when unknown.

    A uv/pipx console script starts with `#!/path/to/python` or `#!/usr/bin/env python3`.
    That interpreter has `colab_cli` installed; the launcher's own usually does not.
    """
    if not colab_exe:
        return None
    try:
        path = Path(colab_exe).resolve()
        with open(path, "rb") as fh:
            head = fh.readline(256)
    except OSError:
        return None
    if not head.startswith(b"#!"):
        return None
    parts = head[2:].decode("utf-8", "replace").strip().split()
    if not parts:
        return None
    exe, rest = parts[0], parts[1:]
    if Path(exe).name == "env":
        if not rest or rest[0].startswith("-"):
            return None
        found = shutil.which(rest[0])
        return found or None
    return exe if Path(exe).exists() else None


def python_for(colab_exe: Optional[str]) -> str:
    """Interpreter to run ADOPT_SRC with: the CLI's own, else this process (true when pip-installed
    alongside the launcher, which is the Docker image's layout)."""
    return interpreter_for(colab_exe) or sys.executable


def parse_result(out: str) -> dict:
    """-> the adopted-session dict, or {'ok': False, 'error': why}. Never raises."""
    for line in (out or "").splitlines():
        line = line.strip()
        if line.startswith(MARKER + " "):
            try:
                d = json.loads(line[len(MARKER) + 1:])
            except ValueError:
                continue
            if isinstance(d, dict) and d.get("endpoint"):
                return {"ok": True, **d}
        elif line.startswith("VS_ADOPT_ERROR "):
            return {"ok": False, "error": line[len("VS_ADOPT_ERROR "):][:300]}
    return {"ok": False, "error": (out or "").strip().splitlines()[-1][:300] if (out or "").strip() else "no output"}


def is_orphan(session: dict) -> bool:
    """True for a listed assignment the CLI has no local state for (the `[?]` row)."""
    return str(session.get("name", "")).strip() in ("", "?")


def _strip_env_noise(out: str) -> str:
    return re.sub(r"\x1b\[[0-9;]*m", "", out or "")
