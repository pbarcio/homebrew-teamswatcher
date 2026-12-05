"""One local-model call at a time across ownscribe processes.

Review Older Meetings, a call being written up, a follow-up email, a draft and Ask can all
run at once, each in its own process. Two of them decoding on the GPU together runs Metal
out of memory (llama_decode returned -3), and both fail. Each model call takes this lock
first, so they take turns instead; a call lasts about a minute at most, so nobody waits long.
"""

from __future__ import annotations

import contextlib
import fcntl
import logging
import os
from pathlib import Path

logger = logging.getLogger(__name__)


def _lock_path() -> Path:
    base = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "ownscribe"
    base.mkdir(parents=True, exist_ok=True)
    return base / "model.lock"


_depth = 0  # the lock is per process; nested calls in one process don't wait on themselves


@contextlib.contextmanager
def model_turn():
    global _depth
    if _depth:
        _depth += 1
        try:
            yield
        finally:
            _depth -= 1
        return
    with open(_lock_path(), "a") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            logger.info("Waiting for another ownscribe task to finish with the local model…")
            fcntl.flock(handle, fcntl.LOCK_EX)
        _depth = 1
        try:
            yield
        finally:
            _depth = 0
            fcntl.flock(handle, fcntl.LOCK_UN)
