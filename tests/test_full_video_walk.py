"""Full-video mode must plan the whole clip, not only the first queue-full."""

from __future__ import annotations

import asyncio

import pytest

from backend.config import get_settings
from backend.models.database import (
    STATUS_COMPLETED,
    STATUS_PENDING,
    STATUS_PROCESSING,
    Database,
)
from backend.services.scheduler import (
    MAX_ENQUEUE_PER_TICK,
    ProjectScheduler,
    targets_for_rate,
)

PID = "a1b2c3d4e5f60718293a4b5c6d7e8f90"


class _Recorder:
    def __init__(self) -> None:
        self.finished_at: int | None = None
        self.ticks = 0

    def set_frontier(self, _: float) -> None:
        pass

    def finish(self) -> None:
        if self.finished_at is None:
            self.finished_at = self.ticks


async def _drive(scheduler, db, recorder, expected: int) -> int:
    """Tick the planner with a still playhead and instant workers.

    Returns the largest queue seen."""
    largest = 0
    for tick in range(200):
        recorder.ticks = tick
        project = await db.get_project(PID)
        await scheduler._plan_once(project)
        counts = await db.counts(PID)
        await scheduler._advance_recorder(counts, project)
        outstanding = counts[STATUS_PENDING] + counts[STATUS_PROCESSING]
        largest = max(largest, outstanding)
        if outstanding == 0:
            break
        if counts[STATUS_COMPLETED] < expected:
            assert recorder.finished_at is None
        for row in await db.list_frames(PID):
            if row["status"] == STATUS_PENDING:
                await db.set_frame_status(PID, row["timestamp"], STATUS_COMPLETED)
    return largest


@pytest.mark.parametrize(("fps", "duration"), [(24.0, 120.0), (60.0, 60.0)])
def test_every_frame_is_planned_with_a_still_playhead(tmp_path, monkeypatch, fps, duration):
    monkeypatch.setenv("DATA_DIR", str(tmp_path))
    get_settings.cache_clear()
    wanted = int(fps * duration) + 1
    assert wanted > MAX_ENQUEUE_PER_TICK

    async def run():
        db = Database(tmp_path / "w.db")
        await db.connect()
        try:
            await db.create_project(id=PID, name="p", fps=fps, duration=duration,
                                    full_video_mode=True)
            scheduler = ProjectScheduler(PID, db)
            scheduler.full_video_mode = True
            # The registry reuses the object: a second run must plan from 0 again.
            for _ in range(2):
                await db.delete_frames(PID)
                scheduler._range_cursor = None
                recorder = scheduler.recorder = _Recorder()
                largest = await _drive(scheduler, db, recorder, wanted)
                rows = await db.list_frames(PID)
                assert len(rows) == wanted
                assert {r["status"] for r in rows} == {STATUS_COMPLETED}
                # The near-playhead pass plus one background queue-full.
                assert largest <= 2 * MAX_ENQUEUE_PER_TICK
                assert recorder.finished_at is not None
        finally:
            await db.close()

    asyncio.run(run())
    get_settings.cache_clear()
