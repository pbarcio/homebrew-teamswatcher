"""Fetches a big model file so that it carries on where it stopped.

huggingface_hub throws a partly downloaded file away (since 1.x: every try gets a new name), which for
a 21 GB model means starting over after a lost connection or a closed lid. So the big file is fetched
here, checked against its published SHA-256 and put in huggingface_hub's own cache, where it finds it.
"""

from __future__ import annotations

import errno
import fcntl
import hashlib
import os
import re
import ssl
import time
import urllib.request
from collections.abc import Callable
from pathlib import Path

BIG = 50_000_000  # smaller ones are left to huggingface_hub
_CHUNK = 1 << 20
_TRIES = 5  # in a row without anything new


class DownloadStoppedError(OSError):
    """The connection was lost; what's there is kept."""


def _metadata(repo: str, filename: str):
    from huggingface_hub import get_hf_file_metadata, hf_hub_url

    return get_hf_file_metadata(hf_hub_url(repo, filename))


def _blob(repo: str, sha256: str) -> Path:
    from huggingface_hub import constants

    return Path(constants.HF_HUB_CACHE) / f"models--{repo.replace('/', '--')}" / "blobs" / sha256


def _open(url: str, start: int):
    import certifi

    context = ssl.create_default_context(cafile=os.environ.get("SSL_CERT_FILE") or certifi.where())
    request = urllib.request.Request(url, headers={"Range": f"bytes={start}-"} if start else {})
    return urllib.request.urlopen(request, timeout=30, context=context)


def _sha256(path: Path) -> str:
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def fetch(repo: str, filename: str, on_bytes: Callable[[int, int], None] | None = None) -> None:
    """Get *filename* of *repo* into the cache, from where the last try stopped. Does nothing for a small
    file, or when Hugging Face can't be asked about it: huggingface_hub then says what's wrong."""
    try:
        meta = _metadata(repo, filename)
    except Exception:
        return
    sha256, size = meta.etag or "", meta.size or 0
    if size < BIG or not re.fullmatch(r"[0-9a-f]{64}", sha256):
        return
    blob = _blob(repo, sha256)
    if blob.exists():
        return
    blob.parent.mkdir(parents=True, exist_ok=True)
    part = blob.with_name(f"{sha256}.part")
    with part.open("ab") as file:
        fcntl.flock(file, fcntl.LOCK_EX)  # another ownscribe may be getting the same one
        if blob.exists():
            return
        if file.seek(0, os.SEEK_END) > size:
            file.truncate(0)
        failures = 0
        while (have := file.seek(0, os.SEEK_END)) < size:
            if failures:
                time.sleep(2**failures)
            problem = "the connection was closed"
            try:
                if failures:
                    meta = _metadata(repo, filename)  # its address is only good for a while
                    if meta.etag != sha256:
                        return  # a new version came out just now
                with _open(meta.location, have) as response:
                    if have and response.status != 206:  # it sends all of it again
                        file.truncate(0)
                        have = 0
                    while chunk := response.read(_CHUNK):
                        file.write(chunk)
                        have += len(chunk)
                        failures = 0
                        if on_bytes is not None:
                            on_bytes(have, size)
                file.flush()
            except Exception as exc:
                if getattr(exc, "errno", None) == errno.ENOSPC:
                    raise
                problem = str(exc)
            if have < size:
                failures += 1
                if failures >= _TRIES:
                    raise DownloadStoppedError(f"the download stopped: {problem}")
        file.flush()
        if file.tell() != size or _sha256(part) != sha256:
            part.unlink()
            raise DownloadStoppedError(f"{filename} arrived damaged; try again")
        os.replace(part, blob)


def fetch_repo(repo: str, on_bytes: Callable[[int, int], None] | None = None) -> None:
    """The big files of a whole model."""
    from huggingface_hub import HfApi

    try:
        files = HfApi().model_info(repo, files_metadata=True).siblings or []
    except Exception:
        return
    for file in files:
        if (file.size or 0) >= BIG:
            fetch(repo, file.rfilename, on_bytes)
