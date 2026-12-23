"""Correct a misheard name or term ("Will Rocks" → "Will Rox") in one meeting or all of them.

Whole words only, any capitalisation. Every Markdown file in the meeting folder (transcript,
notes, summary, follow-up email) and the text values of its JSON files (action items, chapters,
speakers) are rewritten; JSON keys and ids are left alone. Optionally the right spelling is
added to "Spell these correctly" so later calls get it right.
"""

from __future__ import annotations

import json
import re
from pathlib import Path

from ownscribe.files import write_json, write_text
from ownscribe.output.naming import parse_folder_name

_JSON_FILES = ("actions.json", "chapters.json", "speakers.json", "Summary.json", "summary.json", "meeting.json")


def pattern(wrong: str) -> re.Pattern:
    words = [re.escape(w) for w in wrong.split()]
    if not words:
        raise ValueError("Say what to replace.")
    return re.compile(r"(?<!\w)" + r"\s+".join(words) + r"(?!\w)", re.IGNORECASE)


def _walk(value, pat: re.Pattern, right: str):
    """(new value, replacements) for every string inside *value*."""
    if isinstance(value, str):
        new, n = pat.subn(lambda _: right, value)
        return new, n
    if isinstance(value, list):
        total = 0
        out = []
        for v in value:
            nv, n = _walk(v, pat, right)
            out.append(nv)
            total += n
        return out, total
    if isinstance(value, dict):
        total = 0
        out = {}
        for k, v in value.items():
            if k in ("id", "blocked_by"):  # ids and links to other items stay as they are, so they keep working
                out[k] = v
                continue
            nv, n = _walk(v, pat, right)
            out[k] = nv
            total += n
        return out, total
    return value, 0


def correct_folder(folder: Path, wrong: str, right: str, dry_run: bool = False) -> int:
    """Replacements made (or that would be made) in one meeting folder."""
    pat = pattern(wrong)
    total = 0
    for path in sorted(folder.glob("*.md")):
        text = path.read_text(errors="replace")
        new, n = pat.subn(lambda _: right, text)
        if n:
            total += n
            if not dry_run:
                write_text(path, new)
    for name in _JSON_FILES:
        path = folder / name
        if not path.is_file():
            continue
        try:
            data = json.loads(path.read_text())
        except ValueError:
            continue
        new, n = _walk(data, pat, right)
        if n:
            total += n
            if not dry_run:
                write_json(path, new)
    return total


def meeting_folders(root: Path) -> list[Path]:
    folders = {p.parent for p in root.rglob("*.md") if parse_folder_name(p.parent.name)}
    return sorted(folders, reverse=True)


def correct(folders: list[Path], wrong: str, right: str, dry_run: bool = False) -> dict:
    if not right.strip():
        raise ValueError("Say what to replace it with.")
    changed = []
    total = 0
    for folder in folders:
        n = correct_folder(folder, wrong, right.strip(), dry_run=dry_run)
        if n:
            changed.append({"folder": str(folder), "replacements": n})
            total += n
    return {"replacements": total, "meetings": len(changed), "changed": changed, "dry_run": dry_run}


def remember(config_path: Path, right: str) -> bool:
    """Adds *right* to "Spell these correctly" (transcription.initial_prompt). False if it's there."""
    from ownscribe.settings_file import apply_changes, current_values

    current = current_values(config_path).get("transcription.initial_prompt", "") or ""
    terms = [t.strip().strip(".") for t in re.split(r"[,;\n]", current) if t.strip()]
    if any(t.casefold() == right.strip().casefold() for t in terms):
        return False
    joined = (current.rstrip().rstrip(",") + ", " if current.strip() else "") + right.strip()
    apply_changes(config_path, {"transcription.initial_prompt": joined})
    return True
