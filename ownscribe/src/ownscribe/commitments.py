"""Commitments: who owes what to whom, across every meeting and project.

A commitment is an action item from a meeting (actions.json in its folder) or one typed in
by hand. Typed items live in the same format in ``<notes folder>/.commitments/actions.json``,
so TeamsWatcher reads and edits both the same way.

Direction comes from the owner: you ("I owe"), someone else ("waiting on"), or nobody yet.
The project is the one set on the item by hand, else its meeting's project.
Nothing here closes or changes an item on its own.
"""

from __future__ import annotations

import json
import uuid
from dataclasses import asdict
from datetime import date
from pathlib import Path

from ownscribe.actions import ACTIONS_FILE, ActionItem, all_actions, read_actions

TYPED_DIR = ".commitments"

MINE, THEIRS, NOBODY = "mine", "theirs", "nobody"


def typed_folder(output_dir: Path) -> Path:
    return Path(output_dir) / TYPED_DIR


def my_names(me_label: str) -> set[str]:
    """Lowercase names that mean "me" as an owner: the configured name, its first word, and
    the words the model uses for the person recording."""
    names = {"me", "you", "i", "myself"}
    label = (me_label or "").strip().lower()
    if label:
        names.add(label)
        names.add(label.split()[0])
    return names


def direction(owner: str | None, mine: set[str]) -> str:
    name = (owner or "").strip().lower()
    if not name:
        return NOBODY
    return MINE if name in mine else THEIRS


def _write(folder: Path, items: list[ActionItem]) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    (folder / ACTIONS_FILE).write_text(
        json.dumps({"version": 1, "items": [asdict(i) for i in items]}, indent=2, ensure_ascii=False)
    )


def add(output_dir: Path, text: str, owner: str | None = None, project: str | None = None,
        due_date: str | None = None) -> ActionItem:
    """Adds a typed commitment and returns it."""
    text = text.strip()
    if not text:
        raise ValueError("A commitment needs some text.")
    folder = typed_folder(output_dir)
    items = read_actions(folder)
    item = ActionItem(text=text, owner=(owner or "").strip() or None, due_date=due_date or None,
                      project=(project or "").strip() or None, created=date.today().isoformat(),
                      id=uuid.uuid4().hex[:8])
    items.append(item)
    _write(folder, items)
    return item


def update(folder: Path, item_id: str, **fields) -> bool:
    """Sets fields (owner, due_date, project, done, dismissed) on one item, in a meeting's
    folder or the typed folder. Unknown fields are refused."""
    allowed = {"owner", "due_date", "project", "done", "dismissed", "text"}
    unknown = set(fields) - allowed
    if unknown:
        raise ValueError(f"Can't set {', '.join(sorted(unknown))}")
    folder = Path(folder)
    items = read_actions(folder)
    for item in items:
        if item.id == item_id:
            for key, value in fields.items():
                setattr(item, key, value)
            _write(folder, items)
            return True
    return False


def _projects_by_folder(output_dir: Path, me: str) -> dict[str, str]:
    try:
        from ownscribe.meetings_index import build_index

        return {e.folder: e.project for e in build_index(Path(output_dir), me=me)}
    except Exception:  # the index is optional here: no projects rather than no list
        return {}


def all_commitments(output_dir: Path, me_label: str, open_only: bool = False,
                    projects: dict[str, str] | None = None) -> list[dict]:
    """Every commitment, from meetings, emails and typed in, each with "direction", "source"
    (meeting, email or typed) and "project". Meetings first (newest first), then emails, then typed."""
    output_dir = Path(output_dir)
    mine = my_names(me_label)
    if projects is None:
        projects = _projects_by_folder(output_dir, me_label)
    rows = []
    for row in all_actions(output_dir, open_only=open_only):
        row["source"] = "meeting"
        row["project"] = row.get("project") if row.get("project") is not None else projects.get(row["folder"], "")
        row["direction"] = direction(row.get("owner"), mine)
        rows.append(row)
    from ownscribe.emails import email_actions

    for row in email_actions(output_dir, open_only=open_only):
        row["source"] = "email"
        row["project"] = row["project"] if row.get("project") is not None else row.pop("email_project", "")
        row.pop("email_project", None)
        row["direction"] = direction(row.get("owner"), mine)
        rows.append(row)
    folder = typed_folder(output_dir)
    typed = [i for i in read_actions(folder) if not i.dismissed and not (open_only and i.done)]
    typed.sort(key=lambda i: i.created or "", reverse=True)
    for item in typed:
        row = asdict(item)
        row.update(source="typed", folder=str(folder), meeting=None, started=item.created, notes=None,
                   project=item.project or "", direction=direction(item.owner, mine))
        rows.append(row)
    return rows
