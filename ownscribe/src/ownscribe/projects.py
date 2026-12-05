"""Projects: put meetings under a client or project.

A meeting's project is, in order:
1. the one set on it by hand (meeting.json "project"; "" means "no project", on purpose),
2. the first rule whose keywords appear in its title (~/.config/ownscribe/projects.json),
3. the project set by hand on an earlier meeting of the same series (same title, ignoring dates).

projects.json is written by TeamsWatcher's Settings:
{"projects": [{"name": "Northwind", "keywords": ["northwind", "nw cutover"]}]}
"""

from __future__ import annotations

import json
import re
from pathlib import Path

PROJECTS_FILE = Path.home() / ".config" / "ownscribe" / "projects.json"


def load_rules(path: Path | None = None) -> list[tuple[str, list[str]]]:
    """(project, lowercase keywords) pairs, in the order given."""
    try:
        data = json.loads((path or PROJECTS_FILE).read_text())
    except (OSError, ValueError):
        return []
    rules = []
    for item in data.get("projects", []) if isinstance(data, dict) else []:
        if not isinstance(item, dict):
            continue
        name = str(item.get("name") or "").strip()
        words = [str(w).strip().lower() for w in item.get("keywords", []) if str(w).strip()]
        if name:
            rules.append((name, words))
    return rules


def match_rules(title: str, rules: list[tuple[str, list[str]]]) -> str:
    """The first project whose keyword is in *title* (whole words, any case), or ""."""
    text = title.lower()
    for name, words in rules:
        for word in words or [name.lower()]:
            if re.search(r"(?<!\w)" + re.escape(word) + r"(?!\w)", text):
                return name
    return ""


def assign_projects(entries, rules: list[tuple[str, list[str]]] | None = None) -> None:
    """Set .project on index entries (newest first), from their .manual_project, the rules,
    or the series."""
    from ownscribe.meetings_index import series_key

    rules = load_rules() if rules is None else rules
    by_series: dict[str, str] = {}
    for e in sorted(entries, key=lambda e: e.started):  # oldest first, so later ones inherit
        key = series_key(e.title)
        if e.manual_project is not None:
            e.project = e.manual_project
            if key:
                by_series[key] = e.manual_project
            continue
        e.project = match_rules(e.title, rules) or (by_series.get(key, "") if key else "")


def set_project(folder: Path, name: str | None) -> None:
    """Put a meeting under *name*; "" means no project; None goes back to automatic."""
    from ownscribe.meeting_info import update_info

    update_info(folder, project=None if name is None else name.strip())


def project_folders(entries, name: str) -> set[str]:
    return {e.folder for e in entries if e.project.lower() == name.strip().lower()}
