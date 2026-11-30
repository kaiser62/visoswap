"""Video streaming and generated-frame delivery.

Range support matters: without it the browser cannot seek a local file, and
seeking is central to this application.
"""

from __future__ import annotations

import logging
import mimetypes
import re
from collections.abc import AsyncIterator
from pathlib import Path
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from fastapi.responses import FileResponse, Response, StreamingResponse

from backend.api.deps import get_db, get_project
from backend.api.schemas import FramePackRequest
from backend.models.database import STATUS_COMPLETED, Database
from backend.services import cache, frame_variants, framepack, recorder
from backend.services.scheduler import (
    effective_interval,
    grid_rate,
    target_for_rate,
)

log = logging.getLogger(__name__)
router = APIRouter(prefix="/api/projects", tags=["playback"])

RANGE_RE = re.compile(r"bytes=(\d*)-(\d*)")
STREAM_CHUNK = 512 * 1024


def range_response(
    request: Request, path: Path, media_type: str, *, cache_control: str
):
    """Serve `path` honouring the request's Range header.

    Extracted from `stream_video` so other file surfaces (the takes router)
    reuse the exact same semantics instead of carrying their own copy: no
    Range is a plain `FileResponse`, a malformed header is 400, a
    satisfiable range streams 206 with `Content-Range`, and an unsatisfiable
    one answers 416 with the canonical `bytes */<size>`.
    """
    file_size = path.stat().st_size
    range_header = request.headers.get("range")

    if not range_header:
        return FileResponse(
            path,
            media_type=media_type,
            headers={"Accept-Ranges": "bytes", "Cache-Control": cache_control},
        )

    match = RANGE_RE.fullmatch(range_header.strip())
    if not match:
        raise HTTPException(status_code=400, detail="malformed Range header")

    start_raw, end_raw = match.groups()
    if start_raw:
        start = int(start_raw)
        end = int(end_raw) if end_raw else file_size - 1
    else:
        # Suffix range: last N bytes.
        length = int(end_raw or 0)
        start = max(0, file_size - length)
        end = file_size - 1

    if start >= file_size or start > end:
        return StreamingResponse(
            iter(()),
            status_code=416,
            headers={"Content-Range": f"bytes */{file_size}"},
        )
    end = min(end, file_size - 1)

    async def body() -> AsyncIterator[bytes]:
        remaining = end - start + 1
        with path.open("rb") as handle:
            handle.seek(start)
            while remaining > 0:
                chunk = handle.read(min(STREAM_CHUNK, remaining))
                if not chunk:
                    break
                remaining -= len(chunk)
                yield chunk

    return StreamingResponse(
        body(),
        status_code=206,
        media_type=media_type,
        headers={
            "Content-Range": f"bytes {start}-{end}/{file_size}",
            "Content-Length": str(end - start + 1),
            "Accept-Ranges": "bytes",
            "Cache-Control": cache_control,
        },
    )


@router.get("/{project_id}/video")
async def stream_video(
    request: Request, project: dict[str, Any] = Depends(get_project)
):
    """Serve the local source file with Range support.

    Always same-origin, never a redirect to the original URL. Handing the
    browser a cross-origin media URL that carries no CORS headers gets the
    response blocked by Opaque Response Blocking, and the `<video>` element
    surfaces that as an unexplained "Format error"; `/url` therefore downloads
    the source and this endpoint only ever serves a local file.
    """
    raw_path = project.get("video_path")
    if not raw_path:
        raise HTTPException(status_code=404, detail="project has no video")

    path = Path(raw_path)
    # The path came from our own upload/download code; verify anyway.
    try:
        path = cache.assert_within_project(path, project["id"])
    except cache.UnsafePathError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    if not path.is_file():
        raise HTTPException(status_code=404, detail="video file is missing")

    media_type = mimetypes.guess_type(path.name)[0] or "video/mp4"
    return range_response(request, path, media_type, cache_control="no-cache")


@router.get("/{project_id}/output")
async def download_output(project: dict[str, Any] = Depends(get_project)):
    """Serve the composed mp4, finished or still in progress.

    The in-progress `.part` is a valid fragmented mp4 at every instant, so it is
    served exactly like a finished one — that is the whole point of the recorder's
    muxing flags. `complete=0` on the partial lets the caller tell them apart.

    No-store rather than no-cache: the partial file grows underneath the client,
    and a cached copy of an earlier, shorter version is worse than no copy.
    """
    current = recorder.current_recording(project["id"])
    if current is None:
        raise HTTPException(status_code=404, detail="no recording for this project")
    path, complete = current

    return FileResponse(
        path,
        media_type="video/mp4",
        filename=f"{project.get('name') or 'output'}.mp4",
        headers={
            "Cache-Control": "no-store",
            "X-Recording-Complete": "1" if complete else "0",
        },
    )


@router.get("/{project_id}/frames")
async def list_frames(
    project: dict[str, Any] = Depends(get_project),
    db: Database = Depends(get_db),
    status: str | None = Query(default=None),
    start: float | None = Query(default=None, ge=0),
    end: float | None = Query(default=None, ge=0),
) -> dict[str, Any]:
    """Frame index for the timeline. Only metadata — never image payloads."""
    rows = await db.list_frames(project["id"], status=status, start=start, end=end)
    return {
        "project_id": project["id"],
        "interval": effective_interval(project),
        "duration": project.get("duration"),
        "frames": [
            {
                "timestamp": row["timestamp"],
                "status": row["status"],
                "priority": row["priority"],
                "duration": row["generation_duration"],
                "attempts": row["attempts"],
                "passthrough": bool(row["passthrough"]),
                "filled": bool(row["gap_filled"]),
                "error": row["error"],
                "url": (
                    cache.frame_url(
                        project["id"], row["timestamp"], row["updated_at"]
                    )
                    if row["status"] == STATUS_COMPLETED
                    else None
                ),
            }
            for row in rows
        ],
    }


@router.get("/{project_id}/frame/{key}")
async def get_frame(
    key: str,
    project: dict[str, Any] = Depends(get_project),
    db: Database = Depends(get_db),
    w: int | None = Query(default=None, ge=frame_variants.MIN_WIDTH, le=frame_variants.MAX_WIDTH),
    q: int | None = Query(
        default=None, ge=frame_variants.MIN_QUALITY, le=frame_variants.MAX_QUALITY
    ),
):
    """Serve one generated frame. `key` is the canonical `000123.450` form.

    With no `w`/`q` the original bytes are served exactly as before, so existing
    clients keep the exact picture they had. With either one, a downscaled JPEG
    variant is generated once and cached; `w` never upscales. The variant is a
    *preview*: the frame in the recording is always the original.
    """
    try:
        ts = cache.key_to_timestamp(key)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail="invalid timestamp key") from exc

    row = await db.get_frame(project["id"], ts)
    if row is None or row["status"] != STATUS_COMPLETED or not row["generated_frame_path"]:
        raise HTTPException(status_code=404, detail="no generated frame at timestamp")

    path = cache.to_absolute(row["generated_frame_path"])
    try:
        path = cache.assert_within_project(path, project["id"])
    except cache.UnsafePathError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    if not path.is_file():
        raise HTTPException(status_code=404, detail="generated frame is missing")

    # Content at a given timestamp is immutable once generated. A variant is
    # versioned by the same frame row, so the client cannot keep a stale size.
    immutable = {"Cache-Control": "private, max-age=31536000, immutable"}
    if w is None and q is None:
        return FileResponse(
            path,
            media_type=mimetypes.guess_type(path.name)[0] or "image/webp",
            headers=immutable,
        )

    width, quality = frame_variants.clamp(
        w if w is not None else frame_variants.MAX_WIDTH,
        q if q is not None else frame_variants.DEFAULT_QUALITY,
    )
    variant = frame_variants.get_or_create(project["id"], key, path, width, quality)
    if variant is None:
        # The original is still perfectly serviceable: degrade rather than fail
        # playback because a preview could not be encoded.
        log.warning("[VARIANT] project=%s key=%s falling back to original", project["id"], key)
        return FileResponse(
            path,
            media_type=mimetypes.guess_type(path.name)[0] or "image/webp",
            headers=immutable,
        )
    return FileResponse(variant, media_type="image/jpeg", headers=immutable)


@router.post("/{project_id}/frames/pack")
async def pack_frames(
    payload: FramePackRequest,
    project: dict[str, Any] = Depends(get_project),
    db: Database = Depends(get_db),
):
    """Many frames in one response: one round trip instead of one per frame.

    A key that is missing or not generated yet is reported in the header with
    `status: 404` and zero length rather than failing the batch -- during
    playback the next frames are usually still being written, and a client that
    lost the whole pack would stall the video.
    """
    try:
        framepack.check_request(payload.keys)
    except framepack.PackError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    frames: list[framepack.PackedFrame] = []
    for key in payload.keys:
        frames.append(await _pack_one(project["id"], key, db, payload.w, payload.q))

    if framepack.total_bytes(frames) > framepack.MAX_BYTES:
        # Drop from the tail rather than refusing: the client asked for a batch
        # and can use what fit, and a 413 would cost it a second round trip.
        kept: list[framepack.PackedFrame] = []
        running = 0
        for frame in frames:
            size = len(frame.data) if frame.data else 0
            if running + size > framepack.MAX_BYTES:
                kept.append(
                    framepack.PackedFrame(frame.key, 0, 0, 413)
                )
                continue
            running += size
            kept.append(frame)
        frames = kept

    body = framepack.build(frames)
    return Response(
        content=body,
        media_type=framepack.MAGIC_CONTENT_TYPE,
        headers={
            "Cache-Control": "private, no-store",
            "X-Frame-Count": str(len([f for f in frames if f.data])),
        },
    )


async def _pack_one(
    project_id: str, key: str, db: Database, w: int | None, q: int | None
) -> framepack.PackedFrame:
    """One frame's bytes for the pack, or a 404/400 entry explaining why not."""
    try:
        ts = cache.key_to_timestamp(key)
    except ValueError:
        return framepack.PackedFrame(key, 0, 0, 400)

    row = await db.get_frame(project_id, ts)
    if row is None or row["status"] != STATUS_COMPLETED or not row["generated_frame_path"]:
        return framepack.PackedFrame(key, 0, 0, 404)

    path = cache.to_absolute(row["generated_frame_path"])
    try:
        path = cache.assert_within_project(path, project_id)
    except cache.UnsafePathError:
        return framepack.PackedFrame(key, 0, 0, 403)
    if not path.is_file():
        return framepack.PackedFrame(key, 0, 0, 404)

    if w is None and q is None:
        try:
            return framepack.PackedFrame(key, 0, 0, 200, path.read_bytes())
        except OSError:
            return framepack.PackedFrame(key, 0, 0, 404)

    width, quality = frame_variants.clamp(
        w if w is not None else frame_variants.MAX_WIDTH,
        q if q is not None else frame_variants.DEFAULT_QUALITY,
    )
    variant = frame_variants.get_or_create(project_id, key, path, width, quality)
    if variant is None:
        try:
            return framepack.PackedFrame(key, 0, 0, 200, path.read_bytes())
        except OSError:
            return framepack.PackedFrame(key, 0, 0, 404)
    try:
        return framepack.PackedFrame(key, 0, 0, 200, variant.read_bytes())
    except OSError:
        return framepack.PackedFrame(key, 0, 0, 404)


@router.get("/{project_id}/frame-at")
async def frame_at(
    t: float = Query(..., ge=0),
    project: dict[str, Any] = Depends(get_project),
    db: Database = Depends(get_db),
) -> dict[str, Any]:
    """Resolve which generated frame should be shown at playback time `t`.

    Policy: the nearest *previous* target timestamp. A future frame is never
    returned, so the overlay cannot run ahead of the video.
    """
    target = target_for_rate(t, grid_rate(project))
    row = await db.get_frame(project["id"], target)
    if row is None or row["status"] != STATUS_COMPLETED:
        return {"timestamp": target, "available": False, "url": None}
    return {
        "timestamp": target,
        "available": True,
        "url": cache.frame_url(project["id"], target, row["updated_at"]),
        "passthrough": bool(row["passthrough"]),
    }
