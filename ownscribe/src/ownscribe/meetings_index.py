"""One index of every meeting: its decisions, open questions, chapters, action items and
people. TeamsWatcher's Decisions, People and Topics pages, the brief before a recurring
meeting and the weekly digest all read it.

Built from what's already in each recording folder (Summary.md, chapters.json,
actions.json, Transcript.md), with no model, and cached in ~/.cache/ownscribe so only
meetings that changed are read again. `ownscribe index --json` prints it.
"""

from __future__ import annotations

import contextlib
import json
import re
from dataclasses import asdict, dataclass, field
from datetime import datetime
from pathlib import Path

from ownscribe.files import write_text
from ownscribe.summarization.tidy import is_attendance

CACHE_VERSION = 4
_GENERIC_SPEAKER = re.compile(r"^(speaker \d+|unknown|them|me|you|speaker)$", re.IGNORECASE)
_DECISION_HEADINGS = ("decisions", "key decisions", "decisions made", "what we committed to")
_QUESTION_HEADINGS = ("open questions", "questions", "unresolved questions")
_NOTHING = re.compile(r"^(none|n/a|nothing|no (decisions|open questions)[^.]*)\.?$", re.IGNORECASE)


@dataclass
class Item:
    text: str
    at: float | None = None  # seconds into the meeting, where it was said


@dataclass
class MeetingEntry:
    folder: str
    title: str
    started: str  # ISO, minutes
    kind: str = "call"  # call, room, memo
    template: str = ""
    decisions: list[Item] = field(default_factory=list)
    questions: list[Item] = field(default_factory=list)
    chapters: list[dict] = field(default_factory=list)
    actions: list[dict] = field(default_factory=list)
    people: list[str] = field(default_factory=list)
    duration: float = 0.0
    attendees: list[str] = field(default_factory=list)  # invited, from the calendar
    manual_project: str | None = None  # set by hand ("" = none); None = automatic
    project: str = ""  # see projects.py

    @property
    def started_at(self) -> datetime:
        return datetime.fromisoformat(self.started)


def summary_section(summary: str, headings: tuple[str, ...]) -> list[str]:
    """Bullets under the first "## Heading" of *summary* that matches one of *headings*."""
    items: list[str] = []
    inside = False
    for raw in summary.splitlines():
        line = raw.strip()
        if line.startswith("#"):
            name = line.lstrip("#").strip().strip(":").lower()
            if inside:
                break
            inside = name in headings
            continue
        if not inside or not line:
            continue
        text = re.sub(r"^([-*•]|\d+[.)])\s+", "", line).strip()
        text = text.replace("**", "").strip()
        if text and not _NOTHING.match(text):
            items.append(text)
    return items


def _spoken_words(segments) -> list[tuple[float, set[str]]]:
    """Each line's start and words, worked out once for all of a summary's bullets."""
    from ownscribe.meeting_qa import tokenize

    return [(seg.start, set(tokenize(seg.reading_text or seg.text))) for seg in segments]


def _anchor(text: str, spoken: list[tuple[float, set[str]]]) -> float | None:
    """When *text* (a summary bullet) was said: the transcript line sharing the most words."""
    from ownscribe.meeting_qa import tokenize

    words = set(tokenize(text))
    if len(words) < 2 or not spoken:
        return None
    best, best_score = None, 1
    for start, said in spoken:
        score = len(words & said)
        if score > best_score:
            best, best_score = start, score
    return best


def people_in(segments, record_names: list[str], me: str, them: str) -> list[str]:
    """Named people in a meeting (not you, not "Speaker 2"), most talkative first."""
    from collections import Counter

    counts: Counter = Counter()
    for seg in segments:
        name = (seg.speaker or "").strip()
        if name:
            counts[name] += len(seg.text.split())
    for name in record_names:
        counts.setdefault(name, 0)
    skip = {me.lower(), them.lower()}
    return [n for n, _ in counts.most_common() if n.lower() not in skip and not _GENERIC_SPEAKER.match(n)]


def read_meeting(folder: Path, title: str, started: datetime, me: str, them: str) -> MeetingEntry:
    from ownscribe.actions import read_actions
    from ownscribe.chapters import read_chapters
    from ownscribe.meeting_info import read_info
    from ownscribe.output.markdown import parse_transcript
    from ownscribe.output.naming import find_summary, find_transcript
    from ownscribe.speakers.assign import read_record

    info = read_info(folder)
    entry = MeetingEntry(folder=str(folder), title=title, started=started.isoformat(timespec="minutes"),
                         kind=str(info.get("kind") or "call"), template=str(info.get("template") or ""))
    transcript = find_transcript(folder, ("md",))
    result = parse_transcript(transcript.read_text(errors="replace")) if transcript else None
    segments = result.segments if result else []
    if segments:
        entry.duration = segments[-1].start
    summary_path = find_summary(folder, ("md",))
    summary = summary_path.read_text(errors="replace") if summary_path else ""
    decisions = [t for t in summary_section(summary, _DECISION_HEADINGS) if not is_attendance(t)]
    questions = summary_section(summary, _QUESTION_HEADINGS)
    spoken = _spoken_words(segments) if decisions or questions else []
    entry.decisions = [Item(t, _anchor(t, spoken)) for t in decisions]
    entry.questions = [Item(t, _anchor(t, spoken)) for t in questions]
    entry.chapters = [asdict(c) for c in read_chapters(folder)]
    entry.actions = [
        {"id": a.id, "text": a.text, "owner": a.owner, "due": a.due, "due_date": a.due_date, "at": a.at,
         "done": a.done}
        for a in read_actions(folder)
        if not a.dismissed
    ]
    record = read_record(folder) or {}
    names = [str(s.get("label")) for s in record.get("speakers", []) if isinstance(s, dict) and s.get("named")]
    entry.people = people_in(segments, names, me, them)
    entry.attendees = [str(a).strip() for a in info.get("attendees", []) if str(a).strip()]
    if isinstance(info.get("project"), str):
        entry.manual_project = info["project"].strip()
    for action in entry.actions:
        owner = (action.get("owner") or "").strip()
        if owner and owner.lower() not in {me.lower(), them.lower()} and owner not in entry.people \
                and not _GENERIC_SPEAKER.match(owner):
            entry.people.append(owner)
    return entry


def _signature(folder: Path) -> list:
    """Changes when any file the index reads changes."""
    sig = []
    for name in ("Summary.md", "summary.md", "Transcript.md", "transcript.md", "chapters.json", "actions.json",
                 "speakers.json", "meeting.json"):
        path = folder / name
        try:
            stat = path.stat()
            sig.append([name, stat.st_mtime_ns, stat.st_size])
        except OSError:
            continue
    return sig


def _cache_path() -> Path:
    return Path.home() / ".cache" / "ownscribe" / "meetings-index.json"


def _cached_entry(cached, sig: list) -> MeetingEntry | None:
    """The entry kept for a folder, if it's still the same as then (*sig*)."""
    try:
        if cached["sig"] != sig:
            return None
        data = cached["entry"]
        return MeetingEntry(**{**data, "decisions": [Item(**d) for d in data["decisions"]],
                               "questions": [Item(**q) for q in data["questions"]]})
    except (KeyError, TypeError):  # none kept, or one that can't be used
        return None


def build_index(output_dir: Path, me: str = "Me", them: str = "Them", cache: Path | None = None) -> list[MeetingEntry]:
    """Every meeting under *output_dir*, newest first, reading only folders changed since last time."""
    from ownscribe.output.naming import recording_folders

    cache = cache or _cache_path()
    try:
        stored = json.loads(cache.read_text())
        if stored.get("version") != CACHE_VERSION or stored.get("me") != me:
            stored = {}
    except (OSError, ValueError, AttributeError):
        stored = {}
    old = stored.get("meetings") if isinstance(stored, dict) else None
    old = old if isinstance(old, dict) else {}
    changed = False
    fresh: dict[str, dict] = {}
    entries: list[MeetingEntry] = []
    for folder, parsed in recording_folders(Path(output_dir)):
        try:
            started = parsed.started
        except ValueError:
            continue
        key = str(folder)
        sig = _signature(folder)
        if not sig:
            continue
        entry = _cached_entry(old.get(key), sig)
        if entry is not None:
            fresh[key] = old[key]
        else:
            try:
                entry = read_meeting(folder, parsed.title or "Recording", started, me, them)
            except Exception:
                continue
            fresh[key] = {"sig": sig, "entry": asdict(entry)}
            changed = True
        entries.append(entry)
    if changed or fresh.keys() != old.keys():
        with contextlib.suppress(OSError):
            cache.parent.mkdir(parents=True, exist_ok=True)
            write_text(cache, json.dumps({"version": CACHE_VERSION, "me": me, "meetings": fresh}))
    entries.sort(key=lambda e: e.started, reverse=True)
    from ownscribe.projects import assign_projects

    assign_projects(entries)
    return entries


def to_json(entries: list[MeetingEntry]) -> list[dict]:
    return [asdict(e) for e in entries]


# -- Series: the same meeting week after week ------------------------------------

_SERIES_NOISE = re.compile(
    r"\b(19|20)\d{2}\b|\b\d{1,2}[/.-]\d{1,2}([/.-]\d{2,4})?\b|\b(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)"
    r"[a-z]*\b|\b(mon|tue|wed|thu|fri|sat|sun)[a-z]*\b|\b(week|wk)\s*\d+\b|#?\b\d+(st|nd|rd|th)?\b",
    re.IGNORECASE,
)


def series_key(title: str) -> str:
    """The title without dates and numbers: "Weekly sync – 3 Dec", "Weekly sync 10/12" and
    "Sprint review 14" / "Sprint review 15" match."""
    text = _SERIES_NOISE.sub(" ", title.lower())
    text = re.sub(r"[^a-z0-9&]+", " ", text)
    return " ".join(text.split())


def same_series(entries: list[MeetingEntry], title: str, before: str | None = None) -> list[MeetingEntry]:
    """Earlier meetings with the same title (ignoring dates), newest first."""
    key = series_key(title)
    if not key or key in {"recording", "meeting", "call", "microsoft teams call", "voice memo"}:
        return []
    return [e for e in entries if series_key(e.title) == key and (before is None or e.started < before)]
