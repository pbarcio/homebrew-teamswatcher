"""Rename a recording: its folder ("2026-10-19 Mon 14.05 – New title"), the matching audio
folder when audio is kept separately, and the title in its notes file."""

from __future__ import annotations

import json
import re
from pathlib import Path

from ownscribe.config import Config
from ownscribe.output.naming import NOTES_FILE, folder_name, parse_folder_name, safe_title, unique_path

_TITLE_LINE = re.compile(r'^title: .*$', re.MULTILINE)


def rename_recording(folder: Path, title: str, config: Config | None = None) -> Path:
    """Gives the recording in *folder* a new *title*; returns the folder's new path."""
    folder = Path(folder)
    cleaned = safe_title(title)
    if not cleaned:
        raise ValueError("Give the meeting a name.")
    parsed = parse_folder_name(folder.name)
    if parsed is None:
        raise ValueError(f"{folder.name} isn't a recording folder.")

    _retitle_notes(folder / NOTES_FILE, title.strip())
    new_name = folder_name(parsed.stamp, cleaned)
    if new_name == folder.name:
        return folder
    target = unique_path(folder.parent / new_name)
    folder.rename(target)

    if config is not None and config.output.uses_separate_audio_dir:
        from ownscribe.output.naming import relative_to_base

        try:
            audio = config.output.resolved_audio_dir / relative_to_base(folder, config.output.resolved_dir)
        except ValueError:
            audio = None
        if audio is not None and audio.is_dir():
            audio.rename(unique_path(audio.parent / target.name))
    return target


def _retitle_notes(notes: Path, title: str) -> None:
    """Sets the title in the notes file's front matter, leaving the rest as it is."""
    try:
        text = notes.read_text()
    except OSError:
        return
    if not text.startswith("---"):
        return
    end = text.find("\n---", 3)
    if end < 0:
        return
    front, rest = text[:end], text[end:]
    line = f"title: {json.dumps(title, ensure_ascii=False)}"
    front, count = _TITLE_LINE.subn(lambda _: line, front, count=1)
    if count:
        notes.write_text(front + rest)
