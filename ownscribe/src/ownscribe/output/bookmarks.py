"""Bookmarks: moments the user marked as important while recording (TeamsWatcher's
"Bookmark This Moment").

A bookmark is an offset in seconds from the start of the recording. People press the
shortcut just after hearing something, so each bookmark points at the segment that was
being spoken a couple of seconds earlier.

A bookmark can carry a note the user typed during the call (TeamsWatcher's Live Captions
panel). Notes ride on the offset itself (Mark, a float with a .note), so everything that
passes bookmarks along keeps them.
"""

from __future__ import annotations

from ownscribe.transcription.models import Segment, TranscriptResult

# How far back from the key press a bookmark reaches.
REACTION_SECONDS = 2.0


class Mark(float):
    """A bookmark offset in seconds, with the note typed for it ("" for none)."""

    note: str

    def __new__(cls, value: float, note: str = "") -> Mark:
        obj = super().__new__(cls, value)
        obj.note = " ".join(str(note or "").split())
        return obj


def note_of(offset: float) -> str:
    return getattr(offset, "note", "") or ""

SUMMARY_HINT = (
    "Lines starting with ★ were bookmarked by {me} during the call as important. "
    "Make sure the summary covers each of them. Text in [note: ...] is what {me} typed "
    "about that moment; use it."
)


def _format_time(seconds: float) -> str:
    m, s = divmod(int(max(0.0, seconds)), 60)
    h, m = divmod(m, 60)
    return f"{h:02d}:{m:02d}:{s:02d}" if h else f"{m:02d}:{s:02d}"


def clean_offsets(offsets: list[float] | None, duration: float = 0.0) -> list[float]:
    """Sorted, de-duplicated (within 3 s), non-negative offsets, clamped to the duration."""
    result: list[float] = []
    valid = [v for v in (offsets or []) if isinstance(v, int | float) and not isinstance(v, bool)]
    for raw in sorted(valid, key=float):
        value = max(0.0, float(raw))
        if duration > 0:
            value = min(value, duration)
        note = note_of(raw)
        if result and value - result[-1] < 3.0:
            if note:  # keep both notes on the one bookmark
                kept = note_of(result[-1])
                result[-1] = Mark(result[-1], f"{kept} {note}" if kept and note not in kept else (kept or note))
            continue
        result.append(Mark(value, note) if note else value)
    return result


def anchor_index(segments: list[Segment], offset: float) -> int | None:
    """Index of the segment a bookmark at *offset* points at, or None without segments."""
    spoken = [i for i, seg in enumerate(segments) if seg.text.strip()]
    if not spoken:
        return None
    target = offset - REACTION_SECONDS
    best = spoken[0]
    for i in spoken:
        if segments[i].start <= target:
            best = i
        else:
            break
    return best


def anchors(segments: list[Segment], offsets: list[float]) -> dict[int, list[float]]:
    """Segment index -> the bookmark offsets pointing at it."""
    found: dict[int, list[float]] = {}
    for offset in offsets:
        index = anchor_index(segments, offset)
        if index is not None:
            found.setdefault(index, []).append(offset)
    return found


def marker_line(offset: float) -> str:
    note = note_of(offset)
    return f"> ★ Bookmark [{_format_time(offset)}]" + (f" — {note}" if note else "")


def is_marker_line(line: str) -> bool:
    return line.lstrip().startswith("> ★")


def _excerpt(segments: list[Segment], index: int, max_chars: int = 240) -> str:
    """The anchor segment's text, plus the next one from the same speaker if it is short."""
    seg = segments[index]
    text = seg.text.strip()
    if len(text.split()) < 15 and index + 1 < len(segments):
        nxt = segments[index + 1]
        if nxt.speaker == seg.speaker and nxt.text.strip():
            text = f"{text} {nxt.text.strip()}"
    if len(text) > max_chars:
        text = text[: max_chars - 1].rsplit(" ", 1)[0] + "…"
    return text


def format_bookmarks_section(result: TranscriptResult, offsets: list[float]) -> str:
    """A '## Bookmarks' list for the notes file; '' when there are none."""
    offsets = clean_offsets(offsets)
    if not offsets:
        return ""
    lines = ["## Bookmarks", ""]
    for offset in offsets:
        note = note_of(offset)
        mine = f" — *{note}*" if note else ""
        index = anchor_index(result.segments, offset)
        if index is None:
            lines.append(f"- **[{_format_time(offset)}]**{mine}")
            continue
        seg = result.segments[index]
        who = f"{seg.speaker}: " if seg.speaker else ""
        lines.append(f"- **[{_format_time(seg.start)}]** {who}{_excerpt(result.segments, index)}{mine}")
    return "\n".join(lines)


def annotated_speaker_text(result: TranscriptResult, offsets: list[float], me: str = "the user") -> str:
    """result.speaker_text, with bookmarked lines starting with ★ and a note explaining them."""
    offsets = clean_offsets(offsets)
    if not offsets:
        return result.speaker_text
    marked = anchors(result.segments, offsets)

    def star(index: int) -> str:
        notes = [note_of(o) for o in marked.get(index, []) if note_of(o)]
        return "★ " + "".join(f"[note: {n}] " for n in notes)

    if not result.has_speakers:
        parts = [(star(i) if i in marked else "") + seg.reading_text for i, seg in enumerate(result.segments)]
        body = " ".join(p for p in parts if p.strip("★ "))
    else:
        lines: list[str] = []
        current: str | None = None
        parts: list[str] = []
        starred = ""
        for i, seg in enumerate(result.segments):
            text = seg.reading_text
            if not text:
                continue
            # A bookmark starts a new line so the ★ sits right before what was marked.
            if parts and (seg.speaker != current or i in marked):
                lines.append(f"{starred}{current or 'Unknown'}: {' '.join(parts)}")
                parts, starred = [], ""
            current = seg.speaker
            if i in marked:
                starred = starred or star(i)
            parts.append(text)
        if parts:
            lines.append(f"{starred}{current or 'Unknown'}: {' '.join(parts)}")
        body = "\n".join(lines)
    return SUMMARY_HINT.format(me=me) + "\n\n" + body
