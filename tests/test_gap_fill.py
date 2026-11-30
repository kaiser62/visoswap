"""Gap fill: after a stop, render what the generated stretches are missing."""

from __future__ import annotations

import asyncio

from backend.config import get_settings
from backend.models.database import STATUS_COMPLETED, STATUS_PENDING, Database
from backend.services import cache
from backend.services.scheduler import ProjectScheduler, gap_targets

PID = "a1b2c3d4e5f60718293a4b5c6d7e8f90"


def test_only_holes_inside_a_stretch_are_targets():
    # 10 fps: 0.1 to 0.3 is missing 0.2; 0.3 to 9.0 is a seek, not a gap.
    assert gap_targets([0.1, 0.3, 9.0, 9.2], 10.0) == [0.2, 9.1]
    assert gap_targets([1.0], 10.0) == []


def test_a_frame_slightly_off_the_grid_is_not_rendered_twice():
    assert gap_targets([0.0, 0.21, 0.4], 10.0) == [0.1, 0.3]


def test_more_than_one_queue_full_is_all_targeted():
    present = [float(i) for i in range(101)]
    assert len(gap_targets(present, 24.0)) == 100 * 23


def test_fill_keeps_finished_frames_and_a_plain_stop_ends_it(tmp_path, monkeypatch):
    monkeypatch.setenv("DATA_DIR", str(tmp_path))
    get_settings.cache_clear()
    cache.ensure_project_dirs(PID)
    events: list = []
    from backend.services import scheduler as module

    monkeypatch.setattr(module.hub, "publish", lambda _, e: events.append(e))

    async def run():
        db = Database(tmp_path / "g.db")
        await db.connect()
        try:
            await db.create_project(id=PID, name="p", fps=10.0)
            for ts in (0.0, 0.5):
                await db.enqueue_frames(PID, [ts], 1)
                await db.set_frame_status(PID, ts, STATUS_COMPLETED)
            scheduler = ProjectScheduler(PID, db)
            scheduler.running = True  # no workers: the queue stays as the fill left it
            assert await scheduler.begin_fill()
            assert await scheduler.begin_fill()  # a second request changes nothing
            await scheduler.update_playback(30.0, seeked=True)
            counts = await db.counts(PID)
            assert (counts[STATUS_PENDING], counts[STATUS_COMPLETED]) == (4, 2)
            assert scheduler.running and scheduler.filling
            await scheduler.stop()
            assert not scheduler.running and not scheduler.filling
            assert (await db.counts(PID))[STATUS_PENDING] == 0
            assert await db.gap_fill_counts(PID) == {"total": 4, "done": 0, "left": 4}
            assert [e["type"] for e in events].count("scheduler_stopped") == 1
        finally:
            await db.close()

    asyncio.run(run())
    get_settings.cache_clear()


def test_a_finished_fill_stops_the_run_once(tmp_path, monkeypatch):
    monkeypatch.setenv("DATA_DIR", str(tmp_path))
    get_settings.cache_clear()
    cache.ensure_project_dirs(PID)
    events: list = []
    from backend.services import scheduler as module

    monkeypatch.setattr(module.hub, "publish", lambda _, e: events.append(e))

    async def run():
        db = Database(tmp_path / "f.db")
        await db.connect()
        try:
            await db.create_project(id=PID, name="p", fps=10.0)
            for ts in (0.0, 0.3):
                await db.enqueue_frames(PID, [ts], 1)
                await db.set_frame_status(PID, ts, STATUS_COMPLETED)
            scheduler = ProjectScheduler(PID, db)
            scheduler.running = True
            assert await scheduler.begin_fill()
            for ts in (0.1, 0.2):
                await db.set_frame_status(PID, ts, STATUS_COMPLETED)
            scheduler.notify_worker_progress()
            for _ in range(100):
                if any(e["type"] == "scheduler_stopped" for e in events):
                    break
                await asyncio.sleep(0.05)
            await scheduler.stop()
            assert not scheduler.running
            assert await db.gap_fill_counts(PID) == {"total": 2, "done": 2, "left": 0}
        finally:
            await db.close()

    asyncio.run(run())
    get_settings.cache_clear()
