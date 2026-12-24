"""Merge two people: every meeting where "Arthur" talks or owns an item says "Arthur Nettleton".

Uses the same rename as Name Speakers, meeting by meeting, then renames the owner of typed and
email commitments and moves remembered voiceprints. Names in summaries follow
too, unless the old one is still right ("Arthur"); what people said is left as it was.
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path

from ownscribe.files import write_json


@dataclass
class MergeResult:
    meetings: list[str] = field(default_factory=list)
    items: int = 0
    voice_moved: bool = False
    problems: list[str] = field(default_factory=list)


def _rename_owners(folder: Path, old: str, new: str) -> int:
    path = Path(folder) / "actions.json"
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return 0
    count = 0
    for item in data.get("items", []) if isinstance(data, dict) else []:
        if (item.get("owner") or "").strip().lower() == old.lower():
            item["owner"] = new
            count += 1
    if count:
        write_json(path, data)
    return count


def _move_details(output_dir: Path, old: str, new: str) -> None:
    """Company and project set in TeamsWatcher (.people/people.json) go to the new name;
    what the new name already has wins."""
    path = output_dir / ".people" / "people.json"
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return
    people = data.get("people") if isinstance(data, dict) else None
    if not isinstance(people, dict):
        return
    source = next((k for k in people if k.lower() == old.lower()), None)
    if source is None:
        return
    moved = people.pop(source) or {}
    target = next((k for k in people if k.lower() == new.lower()), new)
    kept = people.get(target) or {}
    people[target] = {**moved, **{k: v for k, v in kept.items() if v}}
    write_json(path, {"people": people}, sort_keys=True)


def merge_people(output_dir: Path, old: str, new: str, *, me: str = "Me", them: str = "Them",
                 extra_notes_for=None, library=None, index_cache: Path | None = None) -> MergeResult:
    """Renames *old* to *new* everywhere. *extra_notes_for(folder)* gives a notes copy to update."""
    from ownscribe.commitments import typed_folder
    from ownscribe.emails import all_emails
    from ownscribe.meetings_index import build_index
    from ownscribe.speakers.rename import clean_name, rename_speakers

    old, new = old.strip(), clean_name(new)
    result = MergeResult()
    if not old or not new or old == new:
        result.problems.append("Give two different names.")
        return result
    key = old.lower()
    for entry in build_index(Path(output_dir), me, them, cache=index_cache):
        talks = [p for p in entry.people if p.lower() == key]
        owns = any((a.get("owner") or "").strip().lower() == key for a in entry.actions)
        if not talks and not owns:
            continue
        folder = Path(entry.folder)
        copy = extra_notes_for(folder) if extra_notes_for else None
        # The label as written in this meeting ("arthur" or "Arthur").
        names = {label: new for label in talks} or {old: new}
        renamed = rename_speakers(folder, names, extra_notes=[copy] if copy else [])
        result.problems += renamed.problems
        result.items += _rename_owners(folder, old, new)  # owners whose case differed
        result.meetings.append(entry.folder)
    for folder in [typed_folder(output_dir), *(f for f, _ in all_emails(output_dir))]:
        result.items += _rename_owners(folder, old, new)

    _move_details(Path(output_dir), old, new)

    try:
        import numpy as np

        from ownscribe.speakers.library import VoiceLibrary

        library = library or VoiceLibrary()
        match = next((n for n in library.names if n.lower() == key), None)
        if match:
            for vector in library.prints(match):
                library.add(new, np.asarray(vector, dtype=np.float32))
            library.forget(match)
            library.save()
            result.voice_moved = True
    except Exception as exc:  # the meetings are merged either way
        result.problems.append(f"Remembered voice not moved: {exc}")
    return result
