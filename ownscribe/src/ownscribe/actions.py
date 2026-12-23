"""Action items: who agreed to do what, by when, pulled from a meeting by the local model.

Each recording folder can hold actions.json:

    {"version": 1, "items": [{"id": "a1b2c3", "text": "Send the updated runbook",
      "owner": "Robin", "due": "Thursday", "due_date": "2026-12-10", "at": 183.0,
      "done": false}]}

TeamsWatcher ticks items off by setting "done" in place (with "done_at" and, if you typed one,
"done_note": what you did). Extracting again keeps what you set by hand on items that say the
same thing, and keeps items you added, ticked off or dismissed even when the model doesn't list
them this time. What you corrected teaches the next lists (corrections.py).
"""

from __future__ import annotations

import hashlib
import json
import re
import uuid
from dataclasses import asdict, dataclass
from datetime import date
from pathlib import Path

from ownscribe.files import write_json

ACTIONS_FILE = "actions.json"


@dataclass
class ActionItem:
    text: str
    owner: str | None = None
    due: str | None = None  # as said: "Thursday", "end of month"
    due_date: str | None = None  # YYYY-MM-DD when the model could work it out
    at: float | None = None  # seconds into the recording where it was agreed
    done: bool = False
    id: str = ""
    # Set by hand in TeamsWatcher (kept when the list is written again):
    project: str | None = None  # overrides the meeting's project
    dismissed: bool = False  # "Not a commitment": hidden everywhere
    created: str | None = None  # YYYY-MM-DD, for items typed in by hand
    blocked_by: str | None = None  # "<folder name>|<item id>" of the item this one waits for
    done_note: str | None = None  # what you did, typed when closing it ("Sent the runbook to Dev")
    done_at: str | None = None  # YYYY-MM-DD it was ticked off
    snoozed_until: str | None = None  # YYYY-MM-DD: hidden from lists until then
    touched: str | None = None  # YYYY-MM-DD it was last changed by hand (keeps it from going stale)
    kept: bool = False  # brought back from before the fresh-start date
    owner_was: str | None = None  # the owner the model gave ("" = nobody), when you changed it
    due_was: str | None = None  # the date the model gave ("" = none), when you changed it
    added: bool = False  # the model missed it; you typed it in

    @property
    def by_hand(self) -> bool:
        """Something about it was set by you."""
        return bool(self.done or self.dismissed or self.added or self.touched or self.kept or self.done_note
                    or self.snoozed_until or self.blocked_by or self.project is not None
                    or self.owner_was is not None or self.due_was is not None)

    def __post_init__(self) -> None:
        if not self.id:
            self.id = uuid.uuid4().hex[:8]


def read_actions(folder: Path, strict: bool = False) -> list[ActionItem]:
    """The items in *folder*'s list, or none. With *strict* (to change the list and write it back),
    a list that's there but can't be opened raises OSError, so it isn't taken for an empty one."""
    path = Path(folder) / ACTIONS_FILE
    try:
        data = json.loads(path.read_text())
    except FileNotFoundError:
        return []
    except OSError:
        if strict:
            raise
        return []
    except ValueError:  # damaged: write_json keeps a copy before anything is written over it
        return []
    items = []
    for n, raw in enumerate(data.get("items") or [] if isinstance(data, dict) else []):
        if not isinstance(raw, dict) or not str(raw.get("text", "")).strip():
            continue
        items.append(
            ActionItem(
                text=str(raw["text"]).strip(),
                owner=raw.get("owner") or None,
                due=raw.get("due") or None,
                due_date=raw.get("due_date") or None,
                at=float(raw["at"]) if isinstance(raw.get("at"), (int, float)) else None,
                done=bool(raw.get("done", False)),
                # The same one every time it's read, so a tick finds it again.
                id=str(raw.get("id") or "") or hashlib.sha256(f"{n}|{raw['text']}".encode()).hexdigest()[:8],
                project=raw.get("project") if isinstance(raw.get("project"), str) else None,
                dismissed=bool(raw.get("dismissed", False)),
                created=raw.get("created") or None,
                blocked_by=raw.get("blocked_by") or None,
                done_note=raw.get("done_note") or None,
                done_at=raw.get("done_at") or None,
                snoozed_until=raw.get("snoozed_until") or None,
                touched=raw.get("touched") or None,
                kept=bool(raw.get("kept", False)),
                owner_was=raw.get("owner_was") if isinstance(raw.get("owner_was"), str) else None,
                due_was=raw.get("due_was") if isinstance(raw.get("due_was"), str) else None,
                added=bool(raw.get("added", False)),
            )
        )
    return items


def write_actions(folder: Path, items: list[ActionItem]) -> Path:
    """Writes actions.json, keeping what was set by hand from an existing item that says the same
    thing, and existing items you changed that aren't in the new list."""
    path = Path(folder) / ACTIONS_FILE
    left = read_actions(folder, strict=True)
    pairs: list[tuple[ActionItem, ActionItem]] = []
    waiting = []
    for item in items:  # the same words first, so a near match can't take another's place
        old = next((o for o in left if _key(o.text) == _key(item.text)), None)
        if old is None:
            waiting.append(item)
        else:
            left.remove(old)
            pairs.append((item, old))
    for item in waiting:
        near = max(left, key=lambda o: same_item(o.text, item.text), default=None)
        if near is not None and near.by_hand and same_item(near.text, item.text) >= 0.7:
            left.remove(near)
            pairs.append((item, near))
    for item, old in pairs:
        for name in ("done", "id", "project", "dismissed", "blocked_by", "done_note", "done_at", "snoozed_until",
                     "touched", "kept", "owner_was", "due_was", "added"):
            setattr(item, name, getattr(old, name))
        if old.owner_was is not None or old.added:
            item.owner = old.owner
        if old.due_was is not None or old.added:
            item.due_date = old.due_date
    items = [*items, *(o for o in left if o.by_hand)]
    write_json(path, {"version": 1, "items": [asdict(i) for i in items]})
    return path


def same_item(a: str, b: str) -> float:
    """How much two items say the same thing, 0 to 1: the words they share."""
    from ownscribe.meeting_qa import tokenize

    if _key(a) == _key(b):
        return 1.0
    wa, wb = set(tokenize(a)), set(tokenize(b))
    if len(wa) < 2 or len(wb) < 2:
        return 0.0
    return 2 * len(wa & wb) / (len(wa) + len(wb))


def _key(text: str) -> str:
    return re.sub(r"\W+", " ", text.lower()).strip()


def _clock(seconds: float) -> str:
    m, s = divmod(int(seconds), 60)
    h, m = divmod(m, 60)
    return f"{h:d}:{m:02d}:{s:02d}" if h else f"{m:d}:{s:02d}"


def _parse_clock(value) -> float | None:
    if isinstance(value, (int, float)):
        return float(value)
    if not isinstance(value, str):
        return None
    parts = value.strip().strip("[]").split(":")
    if not all(p.isdigit() for p in parts) or not 2 <= len(parts) <= 3:
        return None
    seconds = 0
    for p in parts:
        seconds = seconds * 60 + int(p)
    return float(seconds)


def timed_transcript(result) -> str:
    """'[m:ss] Speaker: words' turns, so the model can say where an item was agreed."""
    lines: list[str] = []
    speaker = object()
    for seg in result.segments:
        text = seg.reading_text
        if not text:
            continue
        if lines and seg.speaker == speaker:
            lines[-1] += " " + text
        else:
            who = f"{seg.speaker}: " if seg.speaker else ""
            lines.append(f"[{_clock(seg.start)}] {who}{text}")
            speaker = seg.speaker
    return "\n".join(lines)


def transcript_parts(result, budget: int, count_tokens) -> list[str]:
    """The timed transcript, whole if it fits in *budget* tokens; a longer call (about two hours up)
    in parts, so what was agreed at the end isn't left out."""
    from ownscribe.summarization.chunking import chunk_text

    text = timed_transcript(result)
    if not text.strip():
        return []
    return [text] if count_tokens(text) <= budget else chunk_text(text, budget, count_tokens)


def extract_actions(summarizer, result, me: str, meeting_date: date | None = None,
                    learned=None) -> list[ActionItem]:
    """Action items in *result*, via the summary model. Empty when there are none. *learned* is
    what you corrected before (corrections.load)."""
    from ownscribe.summarization.prompts import ACTIONS_PROMPT, ACTIONS_SYSTEM
    from ownscribe.summarization.replies import json_items

    system = ACTIONS_SYSTEM.format(me=me)
    if learned is not None:
        system += learned.prompt(" ".join(seg.reading_text or "" for seg in result.segments))
    when = meeting_date.strftime("%A %Y-%m-%d") if meeting_date else "unknown"
    template = ACTIONS_PROMPT.replace("{date}", when)
    budget = summarizer._input_budget(system, template)
    parts = transcript_parts(result, budget, summarizer.count_tokens)
    schema = {
        "type": "object",
        "properties": {
            "items": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": {
                        "task": {"type": "string"},
                        "owner": {"type": ["string", "null"]},
                        "due": {"type": ["string", "null"]},
                        "due_date": {"type": ["string", "null"]},
                        "at": {"type": ["string", "null"]},
                    },
                    "required": ["task", "owner", "due", "due_date", "at"],
                },
            }
        },
        "required": ["items"],
    }
    rows: list[tuple[int, dict]] = []
    for n, part in enumerate(parts):
        reply = summarizer.chat(system, template.format(transcript=part), json_mode=True, json_schema=schema)
        rows += [(n, raw) for raw in json_items(reply, "items")]
    items: list[ActionItem] = []
    part_of: list[int] = []
    for n, raw in rows:
        task = str(raw.get("task") or "").strip()
        # The same words, or nearly the same in another part of a long call: listed once.
        if not task or any(_key(task) == _key(i.text) or (p != n and same_item(task, i.text) >= 0.8)
                           for i, p in zip(items, part_of, strict=True)):
            continue
        part_of.append(n)
        due_date = raw.get("due_date")
        if not (isinstance(due_date, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", due_date)):
            due_date = None
        items.append(
            ActionItem(
                text=task,
                owner=(str(raw.get("owner")).strip() or None) if raw.get("owner") else None,
                due=(str(raw.get("due")).strip() or None) if raw.get("due") else None,
                due_date=due_date,
                at=_parse_clock(raw.get("at")),
            )
        )
    return items


def all_actions(output_dir: Path, open_only: bool = False) -> list[dict]:
    """Every meeting's action items, newest meeting first, each with its meeting."""
    from ownscribe.output.naming import find_notes, recording_folders

    rows = []
    for folder, parsed in recording_folders(Path(output_dir)):
        items = read_actions(folder)
        if not items:
            continue
        try:
            started = parsed.started
        except ValueError:
            continue
        notes = find_notes(folder)
        for item in items:
            if item.dismissed or (open_only and item.done):
                continue
            row = asdict(item)
            row.update(
                meeting=parsed.title or "Recording",
                started=started.isoformat(timespec="minutes"),
                folder=str(folder),
                notes=str(notes) if notes else None,
            )
            rows.append(row)
    rows.sort(key=lambda r: r["started"], reverse=True)
    return rows


def set_done(folder: Path, item_id: str, done: bool = True) -> bool:
    items = read_actions(folder, strict=True)
    for item in items:
        if item.id == item_id:
            item.done = done
            path = Path(folder) / ACTIONS_FILE
            write_json(path, {"version": 1, "items": [asdict(i) for i in items]})
            return True
    return False
