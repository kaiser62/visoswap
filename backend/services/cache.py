"""Filesystem layout, path derivation and path-safety helpers.

Every path the API can reach is derived from a validated project id plus a
numeric timestamp. User-supplied strings never become path segments.
"""

from __future__ import annotations

import re
import unicodedata
from pathlib import Path

from backend.config import get_settings

PROJECT_ID_RE = re.compile(r"^[0-9a-f]{32}$")
_EXT_BY_FORMAT = {"webp": ".webp", "png": ".png", "jpeg": ".jpg"}


class UnsafePathError(ValueError):
    """Raised when a requested path would escape the project data directory."""


def validate_project_id(project_id: str) -> str:
    """Project ids are uuid4 hex. Anything else never touches the filesystem."""
    if not PROJECT_ID_RE.match(project_id or ""):
        raise UnsafePathError("invalid project id")
    return project_id


def sanitize_filename(name: str, fallback: str = "video") -> str:
    """Reduce an uploaded filename to a safe basename plus extension."""
    name = unicodedata.normalize("NFKD", name or "")
    name = name.replace("\\", "/").split("/")[-1]
    stem, dot, ext = name.rpartition(".")
    if not dot:
        stem, ext = name, ""
    stem = re.sub(r"[^A-Za-z0-9._-]", "_", stem).strip("._-")[:80]
    ext = re.sub(r"[^A-Za-z0-9]", "", ext).lower()[:8]
    if not stem:
        stem = fallback
    return f"{stem}.{ext}" if ext else stem


def timestamp_key(ts: float) -> str:
    """Canonical millisecond-resolution key: 123.45 -> '000123.450'."""
    return f"{round(float(ts), 3):010.3f}"


def key_to_timestamp(key: str) -> float:
    return float(key)


def project_dir(project_id: str) -> Path:
    return get_settings().projects_dir / validate_project_id(project_id)


def source_dir(project_id: str) -> Path:
    return project_dir(project_id) / "source"


def frames_dir(project_id: str) -> Path:
    return project_dir(project_id) / "frames"


def generated_dir(project_id: str) -> Path:
    return project_dir(project_id) / "generated"


def preview_dir(project_id: str) -> Path:
    """One-shot preview frames live here, deliberately separate from
    `generated_dir`: `Recorder._generated_for` bisects the sorted listing of
    `generated_dir` to pick which generated frame covers a timestamp, so
    anything written there is a candidate for muxing into the recording. A
    preview is not part of the video."""
    return project_dir(project_id) / "preview"


def variant_dir(project_id: str) -> Path:
    """Downscaled copies of generated frames, deliberately outside `generated_dir`.

    Both `Recorder._generated_for` and `Composer` bisect the sorted listing of
    `generated_dir` to decide which generated frame covers a timestamp. A variant
    stored next to its original would sort *after* it (`000000.000.w720q70` >
    `000000.000`), so a probe landing between two timestamps would select the
    downscaled preview and mux a 720px picture into the recording. Variants are
    not part of the video, so they get their own tree.
    """
    return project_dir(project_id) / "variants"


def passthrough_dir(project_id: str) -> Path:
    """One empty file per generated frame that no swap was applied to. The
    recorder and composer read the disk, not the database, and use the source
    picture for these. Outside `generated_dir` for the same reason as variants."""
    return project_dir(project_id) / "passthrough"


def mark_passthrough(project_id: str, ts: float, passthrough: bool) -> None:
    marker = passthrough_dir(project_id) / timestamp_key(ts)
    if passthrough:
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.touch()
    else:
        marker.unlink(missing_ok=True)


def is_passthrough(project_id: str, key: str) -> bool:
    return (passthrough_dir(project_id) / key).is_file()


def ensure_project_dirs(project_id: str) -> Path:
    root = project_dir(project_id)
    for sub in ("source", "frames", "generated", "preview", "variants"):
        (root / sub).mkdir(parents=True, exist_ok=True)
    return root


def clear_frames(project_id: str) -> int:
    """Delete every extracted and generated image for a project.

    Generation is not cached across runs: a run may use a different face,
    model or resolution, so an old image at the right timestamp is still the
    wrong image. Only the source video survives.
    """
    removed = 0
    for base in (
        frames_dir(project_id), generated_dir(project_id), variant_dir(project_id),
        passthrough_dir(project_id),
    ):
        if not base.is_dir():
            continue
        for path in base.iterdir():
            if path.is_file():
                path.unlink(missing_ok=True)
                removed += 1
    ensure_project_dirs(project_id)
    return removed


def frame_path(project_id: str, ts: float, *, generated: bool, fmt: str) -> Path:
    base = generated_dir(project_id) if generated else frames_dir(project_id)
    ext = _EXT_BY_FORMAT.get(fmt, ".webp")
    return base / f"{timestamp_key(ts)}{ext}"


def frame_url(project_id: str, ts: float, updated_at: float | None) -> str:
    """The browser-facing URL of one generated frame, versioned by its row.

    The `?v=` is not decoration. Without it the URL is only (project,
    timestamp), and the *same* URL serves different pictures over a project's
    life: a run is started with another face, the timestamps are regenerated,
    and the path a frame is served from has not moved. The response is
    `immutable, max-age=1y`, so the browser keeps handing back the image it
    already had. Some timestamps come from that cache and some come fresh, and
    the overlay shows two different faces in the same take.

    `updated_at` is the frame row's own write time, so it changes exactly when
    the picture behind the URL does -- and no more often than that, which is
    what keeps the year-long immutable caching both safe and worth having.
    """
    version = int((updated_at or 0.0) * 1000)
    return f"/api/projects/{project_id}/frame/{timestamp_key(ts)}?v={version}"


def assert_within_project(path: Path, project_id: str) -> Path:
    """Guard against traversal for any path that came from the database."""
    root = project_dir(project_id).resolve()
    resolved = Path(path).resolve()
    if not resolved.is_relative_to(root):
        raise UnsafePathError("path escapes project directory")
    return resolved


def to_relative(path: Path | str) -> str:
    """Store paths relative to DATA_DIR so the cache survives relocation."""
    p = Path(path)
    data_dir = get_settings().data_dir
    try:
        return p.resolve().relative_to(data_dir.resolve()).as_posix()
    except ValueError:
        return p.as_posix()


def to_absolute(relative: str) -> Path:
    p = Path(relative)
    return p if p.is_absolute() else (get_settings().data_dir / p)


def dir_size_bytes(path: Path) -> int:
    if not path.exists():
        return 0
    return sum(f.stat().st_size for f in path.rglob("*") if f.is_file())
