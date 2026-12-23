"""Calls that were cut off before they were written up: the Mac restarted, the app or ownscribe
crashed, transcription failed.

While a recording is made and written up, its folder holds a small hidden file with what isn't
in the audio: when it started, and the launcher's options (the call's name, who was invited,
bookmarks and notes typed during it). It's removed once everything is written. One that's left
behind, and that no running ownscribe holds, is a call to finish: `ownscribe recover` does that
(TeamsWatcher runs it when it starts).
"""

from __future__ import annotations

import fcntl
import json
from pathlib import Path

MARK_FILE = ".unfinished.json"
#: A call that can't be written up isn't tried for ever.
MAX_TRIES = 3


class Claim:
    """This process is working on the recording in *folder*. The lock goes when the process does,
    however it ends, so a claim never outlives a crash."""

    def __init__(self, folder: Path, handle, facts: dict) -> None:
        self.folder = Path(folder)
        self.facts = facts
        self._handle = handle

    def update(self, **facts) -> None:
        self.facts.update(facts)
        if self._handle is None:
            return
        try:
            self._handle.seek(0)
            self._handle.write(json.dumps(self.facts, indent=2, ensure_ascii=False))
            self._handle.truncate()
            self._handle.flush()
        except OSError:
            pass  # recording and writing up go on without it

    def release(self) -> None:
        """Not finished: the call stays marked, for another try."""
        if self._handle is not None:
            self._handle.close()
            self._handle = None

    def finish(self, *folders: Path) -> None:
        """Written up (or nothing to write up). *folders*: where the recording is now, if it moved."""
        for folder in {self.folder, *folders}:
            try:
                (Path(folder) / MARK_FILE).unlink(missing_ok=True)
            except OSError:
                continue
        self.release()


def _lock(handle) -> bool:
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return False
    except OSError:  # no locks on this disk
        pass
    return True


def start(folder: Path, **facts) -> Claim:
    """Marks the recording in *folder* as being worked on."""
    try:
        handle = open(Path(folder) / MARK_FILE, "w+", encoding="utf-8")  # noqa: SIM115 - held until finish()
        _lock(handle)
    except OSError:
        handle = None
    claim = Claim(folder, handle, {})
    claim.update(tries=0, **facts)
    return claim


def claim(folder: Path) -> Claim | None:
    """Takes over the unfinished recording in *folder*; None when it isn't one, or is being worked on."""
    try:
        handle = open(Path(folder) / MARK_FILE, "r+", encoding="utf-8")  # noqa: SIM115 - held until finish()
    except OSError:
        return None
    if not _lock(handle):
        handle.close()
        return None
    try:
        facts = json.loads(handle.read())
    except (OSError, ValueError):
        facts = {}
    return Claim(folder, handle, facts if isinstance(facts, dict) else {})


def in_use(folder: Path) -> bool:
    """A running ownscribe is recording or writing up *folder*."""
    if not (Path(folder) / MARK_FILE).exists():
        return False
    found = claim(folder)
    if found is None:
        return True
    found.release()
    return False


def find(output_dir: Path) -> list[Path]:
    """Folders of unfinished recordings, oldest first (some may be in progress)."""
    from ownscribe.output.naming import recording_folders

    found = [folder for folder, _ in recording_folders(Path(output_dir)) if (folder / MARK_FILE).exists()]
    return sorted(found, key=lambda f: f.name)
