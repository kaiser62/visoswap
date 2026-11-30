"""colab_cli.state stub: SessionState + a file-backed store, same fields as the real model."""
from __future__ import annotations

import json
import os
from datetime import datetime, timezone
from typing import Optional


class SessionState:
    """Field-for-field copy of colab_cli.state.SessionState (0.8.0)."""

    def __init__(self, name, token, url, endpoint, token_expires_at=None, variant="DEFAULT", accelerator="NONE",
                 machine_shape="STANDARD", kernel_id=None, session_id=None, last_execution=None, running=None):
        self.name, self.token, self.url, self.endpoint = name, token, url, endpoint
        self.token_expires_at = token_expires_at or datetime.now(timezone.utc)
        self.variant, self.accelerator, self.machine_shape = variant, accelerator, machine_shape
        self.kernel_id, self.session_id, self.last_execution, self.running = kernel_id, session_id, last_execution, running

    def as_dict(self) -> dict:
        return {"name": self.name, "token": self.token, "url": self.url, "endpoint": self.endpoint,
                "token_expires_at": self.token_expires_at.isoformat() if self.token_expires_at else None,
                "variant": self.variant, "accelerator": self.accelerator, "machine_shape": self.machine_shape}


def _path(name="adopt_store.json") -> str:
    return os.path.join(os.environ["FAKE_DIR"], name)


class Store:
    """Stands in for StateStore: writes $FAKE_DIR/adopt_store.json instead of ~/.config/colab-cli/sessions.json."""

    def add(self, s: SessionState) -> None:
        if os.environ.get("FAKE_ADOPT_STORE_FAIL"):
            raise OSError(os.environ["FAKE_ADOPT_STORE_FAIL"])
        books = self.list()
        books[s.name] = s.as_dict()
        with open(_path(), "w") as fh:
            json.dump(books, fh)

    def get(self, name):
        return self.list().get(name)

    def list(self) -> dict:
        try:
            with open(_path()) as fh:
                return json.load(fh)
        except (OSError, ValueError):
            return {}

    def remove(self, name) -> None:
        books = self.list()
        books.pop(name, None)
        with open(_path(), "w") as fh:
            json.dump(books, fh)
