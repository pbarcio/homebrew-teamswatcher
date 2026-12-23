"""Chapters: the topics of a meeting, in order, each with where it starts.

Each recording folder can hold chapters.json:

    {"chapters": [{"start": 0.0, "title": "Q3 budget", "gist": "Agreed to hold spend flat."}, ...]}

TeamsWatcher draws them as a timeline over the transcript and lists them under the summary.
Written by the summary model after each call, or on demand with `ownscribe chapters FOLDER`.
"""

from __future__ import annotations

import json
from dataclasses import asdict, dataclass
from pathlib import Path

from ownscribe.files import write_json

CHAPTERS_FILE = "chapters.json"


@dataclass
class Chapter:
    start: float
    title: str
    gist: str = ""


def read_chapters(folder: Path) -> list[Chapter]:
    try:
        data = json.loads((Path(folder) / CHAPTERS_FILE).read_text())
    except (OSError, ValueError):
        return []
    chapters = []
    for raw in data.get("chapters", []) if isinstance(data, dict) else []:
        if isinstance(raw, dict) and str(raw.get("title") or "").strip():
            try:
                start = float(raw.get("start") or 0)
            except (TypeError, ValueError):
                continue
            chapters.append(Chapter(start, str(raw["title"]).strip(), str(raw.get("gist") or "").strip()))
    return sorted(chapters, key=lambda c: c.start)


def write_chapters(folder: Path, chapters: list[Chapter]) -> Path:
    path = Path(folder) / CHAPTERS_FILE
    return write_json(path, {"chapters": [asdict(c) for c in chapters]})


def clean_chapters(raw_items: list, first: float, last: float) -> list[Chapter]:
    """Model output to chapters: valid times inside the meeting, in order, no repeats, the
    first one moved to where the talking starts."""
    from ownscribe.actions import _parse_clock

    chapters: list[Chapter] = []
    for raw in raw_items:
        if not isinstance(raw, dict):
            continue
        title = str(raw.get("title") or "").strip().strip(".").strip()
        start = _parse_clock(raw.get("start"))
        if not title or start is None or start > last:
            continue
        chapters.append(Chapter(max(start, first), title[:80], str(raw.get("gist") or "").strip()))
    chapters.sort(key=lambda c: c.start)
    out: list[Chapter] = []
    for chapter in chapters:
        if out and (chapter.start <= out[-1].start or chapter.title.lower() == out[-1].title.lower()):
            continue
        out.append(chapter)
    if out:
        out[0].start = first
    return out


def extract_chapters(summarizer, result) -> list[Chapter]:
    """The meeting's chapters, via the summary model. Empty when the transcript is empty."""
    from ownscribe.actions import transcript_parts
    from ownscribe.summarization.prompts import CHAPTERS_PROMPT, CHAPTERS_SYSTEM
    from ownscribe.summarization.replies import json_items

    spoken = [seg for seg in result.segments if seg.reading_text]
    if not spoken:
        return []
    budget = summarizer._input_budget(CHAPTERS_SYSTEM, CHAPTERS_PROMPT)
    parts = transcript_parts(result, budget, summarizer.count_tokens)
    schema = {
        "type": "object",
        "properties": {
            "chapters": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": {
                        "start": {"type": "string"},
                        "title": {"type": "string"},
                        "gist": {"type": "string"},
                    },
                    "required": ["start", "title", "gist"],
                },
            }
        },
        "required": ["chapters"],
    }
    items: list[dict] = []
    for part in parts:
        reply = summarizer.chat(CHAPTERS_SYSTEM, CHAPTERS_PROMPT.format(transcript=part), json_mode=True,
                                json_schema=schema)
        items += json_items(reply, "chapters")
    return clean_chapters(items, spoken[0].start, spoken[-1].start)
