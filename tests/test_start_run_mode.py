"""A playback run must not inherit the last export's full-video flag."""

from __future__ import annotations

import asyncio

import pytest

from backend.api import generation as generation_api
from backend.api.schemas import SchedulerStart
from backend.config import get_settings
from backend.models.database import Database
from backend.services.scheduler import ProjectScheduler, grid_rate, registry

PID = "a1b2c3d4e5f60718293a4b5c6d7e8f90"


@pytest.fixture()
def starts(monkeypatch):
    """Record what the route hands the scheduler, without running anything."""

    class _Generator:
        async def validate(self):
            return None

        async def close(self):
            return None

    seen: list[bool | None] = []

    async def start(self, *, full_video=None, target_range=None):
        seen.append(full_video)

    monkeypatch.setattr(generation_api, "build_generator", lambda *a, **k: _Generator())
    monkeypatch.setattr(generation_api, "ffmpeg_available", lambda: True)
    monkeypatch.setattr(ProjectScheduler, "start", start)
    return seen


def _run(tmp_path, monkeypatch, *bodies: dict) -> list[dict]:
    """Send each start body in turn; return the stored project after each."""
    monkeypatch.setenv("DATA_DIR", str(tmp_path))
    get_settings.cache_clear()

    async def run():
        db = Database(tmp_path / "s.db")
        await db.connect()
        try:
            await db.create_project(id=PID, name="p", fps=24.0, duration=600.0)
            await db.update_project(PID, video_path="v.mp4", source_face_path="f.png")
            stored = []
            for body in bodies:
                await generation_api.start_scheduler(
                    SchedulerStart(**body), await db.get_project(PID), db
                )
                stored.append(await db.get_project(PID))
            return stored
        finally:
            registry._schedulers.pop(PID, None)
            await db.close()

    try:
        return asyncio.run(run())
    finally:
        get_settings.cache_clear()


@pytest.mark.parametrize("mode", ["interval", "stream"])
def test_a_playback_run_after_an_export_is_not_a_full_video_run(
    tmp_path, monkeypatch, starts, mode
):
    export, playback = _run(
        tmp_path, monkeypatch,
        {"full_video": True},
        {"current_time": 0.0, "generation_mode": mode},
    )

    assert export["full_video_mode"] is True
    assert starts[-1] is False
    assert playback["full_video_mode"] is False
    if mode == "interval":
        assert grid_rate(playback) == pytest.approx(1.0 / playback["interval"])


def test_a_start_that_names_no_mode_keeps_the_stored_flag(tmp_path, monkeypatch, starts):
    _, bare = _run(tmp_path, monkeypatch, {"full_video": True}, {})

    assert bare["full_video_mode"] is True
    assert starts[-1] is None
