"""Two workers claiming at once, and what a stop does with a frame in flight."""

from __future__ import annotations

import asyncio

import pytest

from backend.config import get_settings
from backend.models.database import STATUS_PENDING, STATUS_PROCESSING, Database
from backend.services import cache
from backend.services.scheduler import ProjectScheduler
from backend.workers import generation_worker

PID = "b1b2c3d4e5f60718293a4b5c6d7e8f90"


@pytest.fixture
def data_dir(tmp_path, monkeypatch):
    monkeypatch.setenv("DATA_DIR", str(tmp_path))
    get_settings.cache_clear()
    cache.ensure_project_dirs(PID)
    yield tmp_path
    get_settings.cache_clear()


async def _database(data_dir) -> Database:
    db = Database(data_dir / "c.db")
    await db.connect()
    await db.create_project(id=PID, name="p", fps=10.0)
    return db


@pytest.mark.parametrize("playhead", [None, 0.0])
def test_a_lost_claim_takes_the_next_frame_instead_of_none(data_dir, playhead):
    async def run():
        db = await _database(data_dir)
        try:
            await db.enqueue_frames(PID, [0.0, 0.1, 0.2], 1)
            claims = await asyncio.gather(
                *(db.claim_next_frame(PID, playhead=playhead) for _ in range(4))
            )
            # `None` means nothing is left to claim, so only the spare caller gets it.
            assert sorted(c["timestamp"] for c in claims if c) == [0.0, 0.1, 0.2]
            assert claims.count(None) == 1
            assert [c["attempts"] for c in claims if c] == [1, 1, 1]
        finally:
            await db.close()

    asyncio.run(run())


class _StuckGenerator:
    """Holds its frame until it is cancelled."""

    decodes_own_source = True

    def __init__(self):
        self.started = asyncio.Event()

    async def bind(self, project):
        pass

    async def unbind(self):
        pass

    async def close(self):
        pass

    async def generate_at(self, ts, name):
        self.started.set()
        await asyncio.Event().wait()


async def _stop_mid_frame(data_dir, monkeypatch, *, force: bool, filling: bool):
    db = await _database(data_dir)
    try:
        await db.enqueue_frames(PID, [0.0], 1)
        generator = _StuckGenerator()
        monkeypatch.setattr(generation_worker, "build_generator", lambda *a, **k: generator)
        scheduler = ProjectScheduler(PID, db)
        scheduler.running, scheduler.filling = True, filling
        scheduler._workers.append(asyncio.create_task(generation_worker.run_worker(scheduler, 0)))
        await asyncio.wait_for(generator.started.wait(), timeout=2.0)
        await asyncio.wait_for(scheduler.stop(force=force), timeout=2.0)
        # A forced stop's workers finish unwinding after it has returned.
        await scheduler.wait_closed()
        return await db.counts(PID)
    finally:
        await db.close()


@pytest.mark.parametrize(
    "force,filling", [(True, False), (True, True), (False, True)],
    ids=["forced", "forced-fill", "stop-gap-fill"],
)
def test_a_discarded_frame_is_not_handed_back(data_dir, monkeypatch, force, filling):
    counts = asyncio.run(_stop_mid_frame(data_dir, monkeypatch, force=force, filling=filling))
    assert (counts[STATUS_PENDING], counts[STATUS_PROCESSING]) == (0, 0)
    assert counts["cancelled"] == 1


def test_an_ordinary_stop_still_hands_the_frame_back(data_dir, monkeypatch):
    counts = asyncio.run(_stop_mid_frame(data_dir, monkeypatch, force=False, filling=False))
    assert (counts[STATUS_PENDING], counts[STATUS_PROCESSING]) == (1, 0)
