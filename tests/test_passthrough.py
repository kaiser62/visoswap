"""Frames no swap was applied to are marked, and nothing draws them over the source."""

from __future__ import annotations

import asyncio
import sqlite3

import pytest

from backend.config import get_settings
from backend.models.database import STATUS_COMPLETED, Database
from backend.services import cache
from backend.services.composer import ComposePass
from backend.services.engine_backend import EngineFrameGenerator
from backend.services.generator import FrameGenerator, GenerationResult
from backend.services.recorder import Recorder
from backend.workers import generation_worker

PID = "a1b2c3d4e5f60718293a4b5c6d7e8f90"


@pytest.fixture()
def data_dir(tmp_path, monkeypatch):
    monkeypatch.setenv("DATA_DIR", str(tmp_path))
    get_settings.cache_clear()
    cache.ensure_project_dirs(PID)
    yield tmp_path
    get_settings.cache_clear()


class Fixed(FrameGenerator):
    decodes_own_source = True

    def __init__(self, passthrough: bool) -> None:
        self.passthrough = passthrough

    async def generate_at(self, timestamp, filename):
        return GenerationResult(b"jpeg", None, 0.01, filename, passthrough=self.passthrough)

    async def generate(self, source_bytes, filename):
        raise AssertionError("not used")

    async def health(self):
        return {}

    async def validate(self):
        return None


async def _run_frame(db, passthrough: bool, events: list) -> dict:
    class Scheduler:
        pass

    scheduler = Scheduler()
    scheduler.db = db
    scheduler.note_bind_success = lambda: None
    project = await db.get_project(PID)
    frame = await db.get_frame(PID, 1.0)
    await generation_worker._process_frame(scheduler, project, frame, Fixed(passthrough))
    return await db.get_frame(PID, 1.0)


def test_the_worker_marks_and_unmarks_a_frame(data_dir, monkeypatch):
    events: list = []
    monkeypatch.setattr(generation_worker.hub, "publish", lambda _, e: events.append(e))

    async def run():
        db = Database(data_dir / "w.db")
        await db.connect()
        try:
            await db.create_project(id=PID, name="p")
            await db.enqueue_frames(PID, [1.0], 1)
            key = cache.timestamp_key(1.0)
            for flag in (True, False):
                row = await _run_frame(db, flag, events)
                assert row["status"] == STATUS_COMPLETED
                assert bool(row["passthrough"]) is flag
                assert cache.is_passthrough(PID, key) is flag
                done = [e for e in events if e["type"] == "generation_completed"][-1]
                assert done["passthrough"] is flag
                assert done["filled"] is False
            # A gap fill's frame says so, for the client that is watching it.
            await db.enqueue_gap_fill(PID, [1.0], 1)
            await _run_frame(db, False, events)
            done = [e for e in events if e["type"] == "generation_completed"][-1]
            assert done["filled"] is True
        finally:
            await db.close()

    asyncio.run(run())


def test_an_older_database_gains_the_column(data_dir):
    path = data_dir / "old.db"

    async def make():
        db = Database(path)
        await db.connect()
        await db.create_project(id=PID, name="p")
        await db.enqueue_frames(PID, [1.0], 1)
        await db.close()

    asyncio.run(make())
    with sqlite3.connect(path) as raw:
        raw.execute("ALTER TABLE frames DROP COLUMN passthrough")

    async def reopen():
        db = Database(path)
        await db.connect()
        try:
            return await db.get_frame(PID, 1.0)
        finally:
            await db.close()

    assert asyncio.run(reopen())["passthrough"] == 0


@pytest.mark.parametrize("kind", [Recorder, ComposePass])
def test_the_source_picture_is_used_for_a_passthrough_frame(data_dir, kind):
    key = cache.timestamp_key(1.0)
    path = cache.generated_dir(PID) / f"{key}.jpg"
    path.write_bytes(b"not a picture")
    cache.mark_passthrough(PID, 1.0, True)

    session = kind.__new__(kind)
    session.project_id = PID
    session.frames_substituted = 0
    session._generated_for = lambda t: path

    assert asyncio.run(session._compose(1.0, b"source")) == b"source"
    assert session.frames_substituted == 0


def test_clearing_frames_removes_the_marks(data_dir):
    cache.mark_passthrough(PID, 1.0, True)
    cache.clear_frames(PID)
    assert not cache.is_passthrough(PID, cache.timestamp_key(1.0))


@pytest.mark.parametrize("flag", [True, False])
def test_the_engine_flag_reaches_the_result(data_dir, flag):
    import numpy as np

    class Engine:
        last_passthrough = flag

        def swap(self, *args, **kwargs):
            return np.zeros((4, 4, 3), dtype=np.uint8)

    generator = EngineFrameGenerator.__new__(EngineFrameGenerator)
    generator._get_engine = lambda: Engine()
    generator._media = {"fps": 24.0}
    generator._project = {"id": PID, "source_face_path": "face.jpg", "processing_scale": 1.0}

    result = asyncio.run(generator.generate_at(1.0, "frame.jpg"))
    assert result.passthrough is flag


class PipeGenerator:
    """Stands in for the engine inside the child process."""

    def __init__(self, provider):
        self._media = {}

    async def bind(self, project):
        self._media = {"fps": 24.0}

    async def generate_at(self, timestamp, filename):
        return GenerationResult(b"jpeg", None, 0.01, filename, passthrough=timestamp > 1)

    async def close(self):
        pass


def test_the_flag_crosses_the_worker_process_pipe(monkeypatch):
    from backend.services.process_generator import ProcessEngineGenerator

    monkeypatch.setenv("VISOSWAP_PROCGEN_FACTORY", f"{__name__}:PipeGenerator")

    async def run():
        generator = ProcessEngineGenerator("CPU")
        try:
            await generator.bind({"id": PID})
            return [(await generator.generate_at(t, "f.jpg")).passthrough for t in (0.0, 2.0)]
        finally:
            await generator.close()

    assert asyncio.run(run()) == [False, True]
