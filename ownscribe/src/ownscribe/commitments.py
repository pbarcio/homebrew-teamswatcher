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
    allowed = {"owner", "due_date", "project", "done", "dismissed", "text", "blocked_by", "done_note", "done_at",
               "snoozed_until", "touched", "kept", "added"}
    unknown = set(fields) - allowed
    if unknown:
        raise ValueError(f"Can't set {', '.join(sorted(unknown))}")
    folder = Path(folder)
    items = read_actions(folder)
    for item in items:
        if item.id == item_id:
            # What the model had said, so later lists learn from the change (corrections.py).
            if "owner" in fields and item.owner_was is None and (fields["owner"] or "") != (item.owner or ""):
                item.owner_was = item.owner or ""
            if "due_date" in fields and item.due_was is None and (fields["due_date"] or "") != (item.due_date or ""):
                item.due_was = item.due_date or ""
            for key, value in fields.items():
                setattr(item, key, value)
            if fields.get("done") is True and not item.done_at:
                item.done_at = date.today().isoformat()
            elif fields.get("done") is False:
                item.done_at = None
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


# -- Closing the loop: "looks done?" suggestions -------------------------------------------
#
# Plain matching, no model: an open item looks settled when a later meeting summary or email
# has a sentence that shares most of the item's key words and says it happened ("sent",
# "attached", "done"...). TeamsWatcher only ever shows these as a question; you confirm or
# say no, and a "no" is remembered in .commitments/suggestions.json.

import re as _re  # noqa: E402
from datetime import datetime as _datetime  # noqa: E402
from datetime import timedelta as _timedelta  # noqa: E402

SUGGESTIONS_FILE = "suggestions.json"

_STOP = set("""a an and are as at be been but by can could did do does for from get got had has have
he her here him his how i if in into is it its just let me more my no not now of on or our out over
please she should so some than that the their them then there these they this those to up us was we
were what when where which who will with would you your yours about after again also any back before
still very via per re fw fwd need needs make sure""".split())  # noqa: SIM905

_DONE_CUES = _re.compile(
    r"\b(sent|attached|attaching|done|finished|completed|complete|shared|signed|approved|uploaded|"
    r"delivered|booked|confirmed|fixed|resolved|submitted|published|merged|closed|here is|here's|"
    r"went out|took care|taken care|sorted)\b", _re.I)


def _key_words(text: str) -> set[str]:
    words = {w for w in _re.findall(r"[a-z0-9]+", text.lower()) if len(w) > 2 and w not in _STOP}
    # Light stemming so "invoices" matches "invoice", "reviewed" matches "review".
    return {_re.sub(r"(ing|ed|es|s)$", "", w) or w for w in words}


def _sentences(text: str) -> list[str]:
    parts = _re.split(r"(?<=[.!?])\s+|\n+", text)
    return [p.strip(" -*•\t") for p in parts if len(p.strip()) > 8]


def _rejected(output_dir: Path) -> set[str]:
    try:
        data = json.loads((typed_folder(output_dir) / SUGGESTIONS_FILE).read_text())
    except (OSError, ValueError):
        return set()
    return set(data.get("rejected", [])) if isinstance(data, dict) else set()


def reject(output_dir: Path, folder: str, item_id: str, source: str) -> None:
    """Remembers "no, not done" for one item and one piece of evidence."""
    keys = _rejected(output_dir)
    keys.add(f"{folder}|{item_id}|{source}")
    path = typed_folder(output_dir)
    path.mkdir(parents=True, exist_ok=True)
    (path / SUGGESTIONS_FILE).write_text(json.dumps({"rejected": sorted(keys)}, indent=2, ensure_ascii=False))


def _sources(output_dir: Path, since: _datetime) -> list[dict]:
    """Recent meeting summaries and emails: {"kind", "ref", "title", "date", "text", "sender"}."""
    from ownscribe.emails import MESSAGE_FILE, all_emails, parse_email
    from ownscribe.output.naming import find_summary, recording_folders

    found = []
    for folder, parsed in recording_folders(Path(output_dir)):
        try:
            started = parsed.started
        except ValueError:
            continue
        if started < since:
            continue
        summary = find_summary(folder, ("md",))
        if summary:
            found.append({"kind": "meeting", "ref": str(folder), "title": parsed.title or "Recording",
                          "date": started.isoformat(timespec="minutes"),
                          "text": summary.read_text(errors="replace"), "sender": None})
    for folder, info in all_emails(output_dir):
        sent = info.get("sent") or info.get("imported") or ""
        try:
            when = _datetime.fromisoformat(sent).replace(tzinfo=None)
        except ValueError:
            continue
        if when < since:
            continue
        try:
            body = parse_email((folder / MESSAGE_FILE).read_bytes()).body
        except OSError:
            body = info.get("preview") or ""
        found.append({"kind": "email", "ref": str(folder), "title": info.get("subject") or "Email",
                      "date": when.isoformat(timespec="minutes"), "text": body, "sender": info.get("from")})
    return found


def suggest(output_dir: Path, me_label: str, days: int = 45, today: _datetime | None = None) -> list[dict]:
    """Open commitments that a later meeting or email seems to settle, with the sentence that
    says so. Never changes anything."""
    today = today or _datetime.now()
    since = today - _timedelta(days=days)
    rejected = _rejected(output_dir)
    # Each source's sentences that say something happened, with their words: worked out once, not per item.
    sources = []
    for source in sorted(_sources(output_dir, since), key=lambda s: s["date"], reverse=True):
        said = [(sentence, _key_words(sentence)) for sentence in _sentences(source["text"])
                if _DONE_CUES.search(sentence)]
        if said:
            sources.append((source, said))
    out = []
    for row in all_commitments(output_dir, me_label, open_only=True, projects={}):
        words = _key_words(row["text"])
        if len(words) < 2:
            continue
        created = (row.get("started") or "")[:16]
        best = None
        owner = (row.get("owner") or "").split(" ")[0].lower()
        for source, said in sources:
            if source["date"] <= created:
                break  # newest first: the rest are older too
            if source["ref"] == row["folder"]:
                continue
            if f"{row['folder']}|{row['id']}|{source['ref']}" in rejected:
                continue
            for sentence, theirs in said:
                shared = words & theirs
                score = len(shared) / len(words)
                if owner and source["sender"] and source["sender"].lower().startswith(owner):
                    score += 0.15  # the person who owed it wrote the email
                if len(shared) >= 2 and score >= 0.6 and (best is None or score > best["score"]):
                    best = {"score": round(score, 2), "evidence": sentence[:300], "source_kind": source["kind"],
                            "source_ref": source["ref"], "source_title": source["title"],
                            "source_date": source["date"]}
        if best:
            out.append({"folder": row["folder"], "id": row["id"], "text": row["text"], "owner": row.get("owner"),
                        "direction": row["direction"], **best})
    return out
