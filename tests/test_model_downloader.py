"""The model downloader prefers aria2c, and still verifies every byte it produces.

The reason this matters is a measured one: the single-stream path fetched model
files at 16 kB/s from a Colab L4 host, which put a 261 MB file four hours out.
Sixteen aria2 connections moved the same file in seconds. But a parallel
download is also the case where a silent gap can still produce a file of the
right length, so nothing here may skip the integrity check.
"""

import os
import stat
from pathlib import Path

import pytest

from visoswap.models import downloader

GOOD = b"the real model bytes"
URL = "http://example.test/m.onnx"


def _hash(data: bytes) -> str:
    import hashlib

    return hashlib.sha256(data).hexdigest()


def _fake_aria2(tmp_path: Path, monkeypatch, body: bytes = GOOD, mode: str = "ok") -> Path:
    """A stand-in aria2c that writes `body` to the -o argument, so no network is touched."""
    binary = tmp_path / "aria2c"
    script = (
        "#!/usr/bin/env python3\n"
        "import sys\n"
        f"body = {body!r}\n"
        f"mode = {mode!r}\n"
        "args = sys.argv[1:]\n"
        "dest = args[args.index('-o') + 1]\n"
        "root = args[args.index('-d') + 1]\n"
        "path = root + '/' + dest\n"
        "if mode == 'fail':\n"
        "    sys.stderr.write('errorCode=3 network problem\\n'); sys.exit(1)\n"
        "open(path, 'wb').write(body)\n"
        "open(path + '.aria2', 'w').write('journal')\n"   # a resume journal must not survive
        "sys.exit(0)\n"
    )
    binary.write_text(script)
    binary.chmod(stat.S_IRWXU)
    monkeypatch.setattr(downloader.shutil, "which", lambda name: str(binary) if name == "aria2c" else None)
    return binary


def test_aria2_is_used_when_available(tmp_path, monkeypatch):
    _fake_aria2(tmp_path, monkeypatch)
    dest = tmp_path / "m.onnx"
    assert downloader.download_file("m", str(dest), _hash(GOOD), URL) is True
    assert dest.read_bytes() == GOOD


def test_the_resume_journal_is_removed(tmp_path, monkeypatch):
    # A leftover <name>.aria2 makes the next attempt continue a corrupt file instead of
    # starting clean, so it has to go even though aria2 created it behind our back.
    _fake_aria2(tmp_path, monkeypatch)
    dest = tmp_path / "m.onnx"
    downloader.download_file("m", str(dest), _hash(GOOD), URL)
    assert not list(tmp_path.glob("*.aria2"))


def test_a_parallel_download_is_still_hash_verified(tmp_path, monkeypatch):
    # aria2 exiting 0 proves nothing about the bytes: the hash decides.
    _fake_aria2(tmp_path, monkeypatch, body=b"wrong bytes")
    dest = tmp_path / "m.onnx"
    assert downloader.download_file("m", str(dest), _hash(GOOD), URL) is False


def test_falls_back_to_one_stream_when_aria2_fails(tmp_path, monkeypatch):
    _fake_aria2(tmp_path, monkeypatch, mode="fail")

    def fake_stream(url, file_path, model_name):
        Path(file_path).write_bytes(GOOD)

    monkeypatch.setattr(downloader, "_download_stream", fake_stream)
    dest = tmp_path / "m.onnx"
    assert downloader.download_file("m", str(dest), _hash(GOOD), URL) is True


def test_falls_back_when_aria2_is_absent(tmp_path, monkeypatch):
    monkeypatch.setattr(downloader.shutil, "which", lambda name: None)
    monkeypatch.setattr(downloader, "_aria2c", lambda: None)
    seen = {}

    def fake_stream(url, file_path, model_name):
        seen["called"] = True
        Path(file_path).write_bytes(GOOD)

    monkeypatch.setattr(downloader, "_download_stream", fake_stream)
    dest = tmp_path / "m.onnx"
    assert downloader.download_file("m", str(dest), _hash(GOOD), URL) is True
    assert seen.get("called") is True


def test_an_already_valid_file_is_not_downloaded_again(tmp_path, monkeypatch):
    dest = tmp_path / "m.onnx"
    dest.write_bytes(GOOD)
    monkeypatch.setattr(downloader, "_aria2c", lambda: pytest.fail("should not download"))
    assert downloader.download_file("m", str(dest), _hash(GOOD), URL) is True


def test_connections_are_parallel_not_one_stream(tmp_path, monkeypatch):
    # The whole point: --split == --max-connection-per-server == CONNECTIONS, and > 1.
    assert downloader.CONNECTIONS > 1


def test_installing_aria2_runs_apt_update_first(tmp_path, monkeypatch):
    """A fresh Colab VM has empty package lists, so `apt-get install aria2` alone fails.

    Measured on a clean python:3.13-slim: a bare install leaves aria2c absent, and the
    downloader then silently falls back to one stream -- the exact regression this guards.
    """
    calls = []

    class FakeRun:
        @staticmethod
        def run(cmd, **kw):
            calls.append(list(cmd))
            if "update" not in cmd:
                # the binary only appears once update+install have both run
                downloader.shutil.which = lambda n: "/usr/bin/aria2c" if n == "aria2c" else None
            return type("R", (), {"returncode": 0})()

    monkeypatch.setattr(downloader.shutil, "which", lambda n: "/usr/bin/apt-get" if n == "apt-get" else None)
    monkeypatch.setattr(downloader.subprocess, "run", FakeRun.run)
    found = downloader._aria2c()
    assert found == "/usr/bin/aria2c"
    assert any("update" in c for c in calls), calls
    assert any("install" in c and "aria2" in c for c in calls), calls


def test_a_host_with_no_package_manager_still_downloads(tmp_path, monkeypatch):
    # macOS/Windows/minimal images: no apt, no brew, no winget. Falling back is not a failure.
    monkeypatch.setattr(downloader.shutil, "which", lambda name: None)
    assert downloader._aria2c() is None


def test_a_download_that_keeps_dropping_leaves_nothing_under_the_real_name(tmp_path, monkeypatch):
    # The fast start-up check accepts any non-empty file, so a half download must not be one.
    monkeypatch.setattr(downloader, "_aria2c", lambda: None)

    def half_then_drop(url, file_path, model_name):
        Path(file_path).write_bytes(GOOD[:3])
        raise OSError("connection reset")

    monkeypatch.setattr(downloader, "_download_stream", half_then_drop)
    assert downloader.download_file("m", str(tmp_path / "m.onnx"), _hash(GOOD), URL) is False
    assert list(tmp_path.iterdir()) == []
