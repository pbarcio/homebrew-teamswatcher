"""Rename a recording: its folder ("2026-10-19 Mon 14.05 – New title"), the matching audio
folder when audio is kept separately, the title in its notes file and the extra copy of the
notes, and what points at the folder by name (items waiting for one of its items, and
"not done" answers)."""

from __future__ import annotations

import json
import re
from pathlib import Path

from ownscribe.config import Config
from ownscribe.files import write_json, write_text
from ownscribe.output.naming import NOTES_FILE, folder_name, parse_folder_name, safe_title, unique_path

_TITLE_LINE = re.compile(r'^title: .*$', re.MULTILINE)


def rename_recording(folder: Path, title: str, config: Config | None = None) -> Path:
    """Gives the recording in *folder* a new *title*; returns the folder's new path."""
    target = _rename_one(folder, title, config)
    if config is not None and target.name != Path(folder).name:
        follow_renames(config.output.resolved_dir, {Path(folder).name: target.name})
    return target


def rename_recordings(pairs: list[tuple[Path, str]], config: Config) -> list[dict]:
    """Renames several recordings; one that fails doesn't stop the rest. Returns a row for each:
    {"folder": where it is now, "was": where it was, "error": None or why it wasn't renamed}."""
    rows, moved = [], {}
    for folder, title in pairs:
        folder = Path(folder)
        try:
            target = _rename_one(folder, title, config)
        except (OSError, ValueError) as exc:
            rows.append({"folder": str(folder), "was": str(folder), "error": str(exc) or type(exc).__name__})
            continue
        if target.name != folder.name:
            moved[folder.name] = target.name
        rows.append({"folder": str(target), "was": str(folder), "error": None})
    follow_renames(config.output.resolved_dir, moved)
    return rows


def follow_items(output_dir: Path, old: str, new: str, prefix: str) -> None:
    """Points items that wait for one in the folder named *old* at *new*, where its id has *prefix*."""
    _follow_links(Path(output_dir), lambda name, item_id: f"{new}|{prefix}{item_id}" if name == old else None)


def _follow_links(output_dir: Path, follow) -> None:
    """Changes every "waiting on" link ("<folder name>|<item id>") to what *follow* gives for it."""
    from ownscribe.actions import ACTIONS_FILE
    from ownscribe.commitments import typed_folder
    from ownscribe.emails import all_emails
    from ownscribe.output.naming import recording_folders

    folders = [folder for folder, _ in recording_folders(output_dir)]
    folders += [folder for folder, _ in all_emails(output_dir)]
    for path in (folder / ACTIONS_FILE for folder in [*folders, typed_folder(output_dir)]):
        try:
            text = path.read_text()
            if '"blocked_by"' not in text:
                continue
            data = json.loads(text)
            changed = False
            for item in data.get("items", []):
                name, bar, item_id = (item.get("blocked_by") or "").partition("|")
                if bar and (link := follow(name, item_id)):
                    item["blocked_by"] = link
                    changed = True
            if changed:
                write_json(path, data)
        except (OSError, ValueError, AttributeError):
            continue


def follow_renames(output_dir: Path, names: dict[str, str]) -> None:
    """Points what refers to a recording by its folder's name (*names*: old to new) at the new one."""
    from ownscribe.commitments import SUGGESTIONS_FILE, typed_folder

    if not names:
        return
    output_dir = Path(output_dir)
    _follow_links(output_dir, lambda name, item_id: f"{names[name]}|{item_id}" if name in names else None)

    def follow(part: str) -> str:
        new = names.get(Path(part).name) if "/" in part else None
        return str(Path(part).with_name(new)) if new else part

    path = typed_folder(output_dir) / SUGGESTIONS_FILE
    try:
        data = json.loads(path.read_text())
        rejected = sorted({"|".join(follow(p) for p in key.split("|")) for key in data.get("rejected", [])})
        if rejected != data.get("rejected"):
            data["rejected"] = rejected
            write_json(path, data)
    except (OSError, ValueError, AttributeError):
        pass


def _rename_one(folder: Path, title: str, config: Config | None) -> Path:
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
    if config is not None:
        _rename_copy(config, folder, target, title.strip())
    return target


def _rename_copy(config: Config, folder: Path, target: Path, title: str) -> None:
    """The extra copy of the notes (OneDrive or another folder) is named after the recording's folder."""
    from ownscribe.output.export import resolve_export_dir
    from ownscribe.speakers.rename import notes_copy_path

    try:
        copy_dir = resolve_export_dir(config.export.copy_target)
        old, new = notes_copy_path(copy_dir, folder), notes_copy_path(copy_dir, target)
        if old is not None and new is not None and old.is_file() and not new.exists():
            _retitle_notes(old, title)
            old.rename(new)
    except OSError:
        pass  # the copy keeps its old name (OneDrive may hold it)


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
        write_text(notes, front + rest)
