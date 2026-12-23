"""Writing files so nothing is lost: a crash, a full disk or TeamsWatcher reading at the same
moment sees either the old file or the new one, never half of it."""

from __future__ import annotations

import json
import os
import shutil
import tempfile
from datetime import datetime
from pathlib import Path


def write_text(path: Path | str, text: str) -> Path:
    """Writes *text* to *path* in one step, by way of a temporary file next to it."""
    target = Path(os.path.realpath(path))  # through a link, so the link stays
    fd, tmp = tempfile.mkstemp(dir=target.parent, prefix=f".{target.name[:40]}-", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        try:
            os.chmod(tmp, target.stat().st_mode & 0o777)
        except OSError:  # a new file: what an ordinary write gives it
            umask = os.umask(0)
            os.umask(umask)
            os.chmod(tmp, 0o666 & ~umask)
        os.replace(tmp, target)
    finally:
        Path(tmp).unlink(missing_ok=True)
    return Path(path)


def write_json(path: Path | str, data, *, sort_keys: bool = False) -> Path:
    """Writes *data* as JSON in one step. A file already there that can't be read as JSON is
    kept next to it ("actions.damaged-20261223-101500.json") instead of being written over; one
    that can't be opened at all raises OSError, and nothing is changed."""
    path = Path(path)
    text = json.dumps(data, indent=2, ensure_ascii=False, sort_keys=sort_keys) + "\n"
    try:
        old = path.read_bytes()
    except FileNotFoundError:
        old = b""
    if old.strip():
        try:
            json.loads(old)
        except ValueError:
            stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
            shutil.copyfile(path, path.with_name(f"{path.stem}.damaged-{stamp}{path.suffix}"))
    return write_text(path, text)
