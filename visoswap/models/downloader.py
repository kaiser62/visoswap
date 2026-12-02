# Vendored from VisoMaster (https://github.com/visomaster/VisoMaster).
# VisoMaster is licensed GPLv3; this vendored copy inherits that license.
# This file was vendored into VisoSwap and may have been modified from upstream.
# See NOTICE for vendoring provenance and LICENSE for the full GPLv3 text.

import os
import shutil
import subprocess
from pathlib import Path

import requests
from tqdm import tqdm

from visoswap.models.integrity_checker import check_file_integrity

#: Connections aria2c opens against one host. The previous path was one
#: ``requests`` stream in 64 KB chunks, which measured ~16 kB/s from a Colab L4
#: host -- a 261 MB file with a four-hour ETA. The server was not slow; one TCP
#: stream on a high-latency path is. 16 is aria2's own per-host default ceiling
#: and Hugging Face tolerates it.
CONNECTIONS = int(os.environ.get("VISOSWAP_DL_CONNECTIONS", "16"))

#: aria2's internal retry count. Left at zero because ``download_file`` already
#: retries and re-verifies between attempts; a nested retry loop only hides which
#: attempt failed and doubles the time spent on a genuinely dead URL.
ARIA2_RETRIES = 0

USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) VisoSwap/1.0"


def _aria2c() -> "str | None":
    """The aria2c binary, installing it when missing. ``None`` means fall back to requests."""
    found = shutil.which("aria2c")
    if found:
        return found
    # Best effort, never fatal: this runs inside a notebook and inside `colab exec`,
    # where apt may be unavailable. The requests path below is the safety net.
    #
    # `apt-get update` first is not optional. A freshly created Colab VM has empty package
    # lists, so a bare install fails with "Unable to locate package aria2" and the whole
    # thing quietly falls back to one stream -- the exact case this exists to avoid.
    for apt in (["apt-get"], ["sudo", "apt-get"]):
        if not shutil.which(apt[0]):
            continue
        try:
            subprocess.run(apt + ["update", "-qq"], capture_output=True, timeout=600, check=False)
            subprocess.run(apt + ["install", "-y", "-qq", "aria2"], capture_output=True, timeout=600, check=False)
        except (OSError, subprocess.SubprocessError):
            continue
        found = shutil.which("aria2c")
        if found:
            print("aria2c installed")
            return found
    # A local desktop host is not a Colab VM: brew on macOS, and on Windows the package
    # managers are winget/choco. Same best-effort rule -- never block a download on this.
    for cmd in (
        ["brew", "install", "aria2"],
        ["winget", "install", "-e", "--id", "aria2.aria2"],
        ["choco", "install", "-y", "aria2"],
    ):
        if not shutil.which(cmd[0]):
            continue
        try:
            subprocess.run(cmd, capture_output=True, timeout=900, check=False)
        except (OSError, subprocess.SubprocessError):
            continue
        found = shutil.which("aria2c")
        if found:
            print("aria2c installed")
            return found
    return None


def _download_aria2(binary: str, url: str, file_path: str, model_name: str, total_size: int) -> bool:
    """Fetch ``url`` to ``file_path`` with several connections. Returns True on aria2's exit 0."""
    part = file_path + ".aria2"
    argv = [
        binary,
        "--continue=true",                  # resume a half-downloaded file, do not restart from zero
        "--max-connection-per-server=%d" % CONNECTIONS,
        "--split=%d" % CONNECTIONS,
        "--min-split-size=1M",
        "--max-tries=%d" % ARIA2_RETRIES,
        "--retry-wait=0",
        "--user-agent=" + USER_AGENT,
        "--allow-overwrite=true",
        "--auto-file-renaming=false",       # keep the exact name: the integrity check runs against it
        "--file-allocation=none",
        "--console-log-level=warn",
        "--summary-interval=0",
        "--download-result=hide",
        # -o names the file relative to -d, so the last path component is all aria2 needs.
        "-d", str(Path(file_path).parent),
        "-o", Path(file_path).name,
        url,
    ]
    try:
        proc = subprocess.run(argv, capture_output=True, text=True, timeout=7200, check=False)
    except (OSError, subprocess.SubprocessError) as e:
        print(f"aria2c could not run ({e}); falling back to a single stream")
        return False
    finally:
        # aria2 writes <name>.aria2 as its resume journal. Leaving it behind makes the
        # next attempt continue a corrupt file instead of starting clean.
        if os.path.exists(part):
            os.remove(part)

    if proc.returncode == 0 and Path(file_path).is_file() and Path(file_path).stat().st_size > 0:
        return True
    err = (proc.stderr or proc.stdout or "").strip().splitlines()
    print(f"aria2c failed (exit {proc.returncode}): {err[-1][:200] if err else 'no output'}")
    return False


def _download_stream(url: str, file_path: str, model_name: str) -> None:
    """The original single-stream download. The fallback when aria2c is unavailable or failed."""
    headers = {"User-Agent": USER_AGENT}
    block_size = 65536  # 64KB chunks
    response = requests.get(url, stream=True, timeout=30, headers=headers)
    response.raise_for_status()

    total_size = int(response.headers.get("content-length", 0))

    with tqdm(total=total_size, unit="B", unit_scale=True, desc=model_name) as progress_bar:
        with open(file_path, "wb") as file:
            for data in response.iter_content(chunk_size=block_size):
                if data:
                    progress_bar.update(len(data))
                    file.write(data)


def download_file(model_name: str, file_path: str, correct_hash: str, url: str) -> bool:
    """
    Downloads a file and verifies its integrity.

    Parameters:
    - model_name (str): Name of the model being downloaded.
    - file_path (str): Path where the file will be saved.
    - correct_hash (str): Expected hash value of the file for integrity check.
    - url (str): URL to download the file from.

    Returns:
    - bool: True if the file is downloaded and verified successfully, False otherwise.
    """
    # Remove the file if it already exists and restart download
    if Path(file_path).is_file():
        if check_file_integrity(file_path, correct_hash):
            print(f"\nSkipping {model_name} as it is already downloaded!")
            return True
        else:
            print(f"\n{file_path} already exists, but its file integrity couldn't be verified. Re-downloading it!")
            os.remove(file_path)

    # Ensure parent directory exists (e.g. for subfolders like liveportrait_onnx/)
    Path(file_path).parent.mkdir(parents=True, exist_ok=True)

    print(f"\nDownloading {model_name} from {url}")

    # Only a verified file may carry the real name: the fast start-up check accepts any non-empty one.
    part = file_path + ".part"
    Path(part).unlink(missing_ok=True)

    binary = _aria2c()
    max_attempts = 3
    attempt = 1

    while attempt <= max_attempts:
        try:
            # Fall back inside the same attempt, not on the next one: aria2 can fail for
            # reasons a plain GET survives (a proxy that refuses parallel ranges, a server
            # that caps connections), and burning an attempt to learn that is wasted time.
            if not binary or not _download_aria2(binary, url, part, model_name, 0):
                _download_stream(url, part, model_name)

            # Verify file integrity. This runs for the aria2 path too: a parallel
            # download that silently lost a range still produces a file of the right
            # size often enough that only the hash can be trusted.
            if Path(part).is_file() and check_file_integrity(part, correct_hash):
                os.replace(part, file_path)
                print("File integrity verified successfully!")
                print(f"File saved at: {file_path}")
                return True

            print(f"Integrity check failed for {file_path}. Retrying download (Attempt {attempt}/{max_attempts})...")
            Path(part).unlink(missing_ok=True)
            attempt += 1
        except requests.exceptions.Timeout:
            print("Connection timed out! Retrying download...")
            attempt += 1
        except Exception as e:
            print(f"An error occurred during download: {e}")
            attempt += 1

    Path(part).unlink(missing_ok=True)
    print(f"Failed to download {model_name} after {max_attempts} attempts.")
    return False
