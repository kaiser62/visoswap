"""colab_cli.common stub: the module-level `state` singleton the adoption child reads."""
from __future__ import annotations

import json
import os
from datetime import datetime, timezone

from colab_cli.state import Store


class Accelerator:
    """Real one is a str enum whose value is the label ("L4")."""


class _Enum(str):
    def __new__(cls, value):
        return str.__new__(cls, value)

    @property
    def value(self):
        return str(self)


class _IntEnum(int):
    @property
    def value(self):
        return int(self)


class RuntimeProxyInfo:
    def __init__(self, token="stub-proxy-token", url="https://runtime.stub/", expires_in=3600):
        self.token, self.url, self.token_expires_in_seconds = token, url, expires_in

    def expires_at(self) -> datetime:
        from datetime import timedelta
        return datetime.now(timezone.utc) + timedelta(seconds=self.token_expires_in_seconds)


class ListedAssignment:
    def __init__(self, endpoint, accelerator="L4", variant=1, machine_shape=0, runtime_proxy_info=None):
        self.endpoint = endpoint
        self.accelerator = _Enum(accelerator)
        self.variant = _IntEnum(variant)
        self.machine_shape = _IntEnum(machine_shape)
        self.runtime_proxy_info = runtime_proxy_info or RuntimeProxyInfo()


class Client:
    def list_assignments(self):
        if os.environ.get("FAKE_LIST_FAIL"):
            raise RuntimeError(os.environ["FAKE_LIST_FAIL"])
        path = os.path.join(os.environ["FAKE_DIR"], "assignments.json")
        try:
            with open(path) as fh:
                rows = json.load(fh)
        except (OSError, ValueError):
            rows = []
        return [ListedAssignment(r["endpoint"], r.get("accelerator", "L4"), r.get("variant", 1), r.get("machine_shape", 0))
                for r in rows]


class State:
    def __init__(self):
        self.client = Client()
        self.store = Store()


state = State()
