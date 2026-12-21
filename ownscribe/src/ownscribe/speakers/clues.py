"""Names the conversation gives away for unnamed speakers, with the lines that show it.

Two kinds of clue, found with plain text matching (no model):

- addressed: someone says a name to another person ("hey Mike, …", "…, Mike?", "thanks, Priya")
  and the next person to speak is an unnamed speaker: that speaker is probably Mike.
- introduced: an unnamed speaker says who they are ("this is Sarah", "my name is Sarah").

Each clue keeps the line it came from, so TeamsWatcher can show why it suggests a name. When
the same name points at the same speaker more than once, and at nobody else, the speaker can be
named automatically (`apply_clues`); a single clue stays a suggestion for you to confirm.
"""

from __future__ import annotations

import json
import re
from collections import Counter, defaultdict
from dataclasses import asdict, dataclass
from pathlib import Path

from ownscribe.speakers.assign import RECORD_FILE, read_record

# Words that look like names at the start of a sentence or after "hey" but aren't.
_NOT_NAMES = {
    'I', 'Im', "I'm", "I'll", "I've", "I'd", 'Okay', 'Ok', 'OK', 'Yeah', 'Yes', 'Yep', 'Nope', 'No', 'So',
    'Well', 'Thanks', 'Thank', 'Hi', 'Hey', 'Hello', 'Right', 'Good', 'Great', 'Sorry', 'Sure', 'Alright',
    'All', 'Guys', 'Everyone', 'Everybody', 'Folks', 'Team', 'Sir', 'Madam', 'Man', 'Dude', 'Buddy', 'Bro',
    'Mate', 'Hon', 'Honey', 'Dear', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday',
    'Sunday', 'January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October',
    'November', 'December', 'Today', 'Tomorrow', 'Yesterday', 'Morning', 'Afternoon', 'Evening', 'Night', 'The',
    'A', 'An', 'And', 'But', 'Or', 'If', 'Then', 'Now', 'Just', 'Also', 'What', 'Why', 'How', 'When', 'Where',
    'Who', 'Which', 'This', 'That', 'These', 'Those', 'It', 'Its', 'We', 'You', 'They', 'He', 'She', 'Him',
    'Her', 'Them', 'Us', 'Our', 'Your', 'Their', 'My', 'Me', 'Let', 'Lets', "Let's", 'Can', 'Could', 'Would',
    'Should', 'Will', 'Do', 'Does', 'Did', 'Is', 'Are', 'Was', 'Were', 'Be', 'Been', 'Have', 'Has', 'Had', 'Go',
    'Going', 'Come', 'Look', 'See', 'Wait', 'Please', 'Maybe', 'Actually', 'Basically', 'Anyway', 'Exactly',
    'Perfect', 'Awesome', 'Cool', 'Nice', 'Fine', 'Totally', 'Absolutely', 'Definitely', 'Oh', 'Uh', 'Um',
    'Hmm', 'Mm', 'Ah', 'Wow', 'Teams', 'Zoom', 'Webex', 'Outlook', 'Excel', 'Slack', 'Google', 'Microsoft',
    'Apple', 'Amazon', 'Mexico', 'London', 'Spanish', 'English',
}

_NAME = r"([A-Z][a-z]{1,15}(?:-[A-Z][a-z]+)?)"
_ADDRESS = [
    # "hey Mike", "thanks, Mike", "over to you, Mike", "go ahead Priya"
    re.compile(r"\b(?i:hey|hi|hello|thanks|thank you|thx|cheers|over to you|go ahead|morning|afternoon)"
               r",?\s+" + _NAME + r"\b"),
    # "Mike, can you …" at the start of a sentence
    re.compile(r"(?:^|[.!?]\s+)" + _NAME + r",\s+(?i:can|could|would|will|do|did|are|is|have|what|how|when|"
               r"where|why|any|please|go|you|I|we|thoughts)\b"),
    # "… right, Mike?" / "… for you, Mike." at the end
    re.compile(r",\s+" + _NAME + r"\s*[?.!]?\s*$"),
]
# The lead-in in any case, the name capitalized as spoken names are in transcripts.
_INTRO = re.compile(r"\b(?i:this is|my name is|i'm|i am)\s+" + _NAME +
                    r"(?=\s+(?:from|here|with|speaking|on)\b|[,.!]|\s*$)")

_HEADER = re.compile(r"^\*\*(.+?)\*\*\s+\[(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\]\s*$")
_STAMP = re.compile(r"^\[(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\]\s*(.*)$")


@dataclass
class Turn:
    speaker: str
    start: float
    text: str


@dataclass
class Clue:
    speaker: str  # the unnamed speaker it points to
    name: str
    kind: str  # "addressed" or "introduced"
    at: float  # when the telling line was said
    said_by: str
    text: str  # the telling line


def _seconds(h: str | None, m: str, s: str) -> float:
    return int(h or 0) * 3600 + int(m) * 60 + int(s)


def parse_transcript(markdown: str) -> list[Turn]:
    """Speaker turns from a Transcript.md: "**Speaker 2** [00:06]" headers, then lines."""
    turns: list[Turn] = []
    for raw in markdown.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or line.startswith("**Duration") or line.startswith("**Language"):
            continue
        if line.startswith(">"):  # bookmarks and translations
            continue
        if m := _HEADER.match(line):
            turns.append(Turn(m.group(1).strip(), _seconds(m.group(2), m.group(3), m.group(4)), ""))
            continue
        text = line
        if m := _STAMP.match(line):
            text = m.group(4)
        if turns:
            turns[-1].text = (turns[-1].text + " " + text).strip()
    return [t for t in turns if t.text]


def _name_ok(name: str, known: set[str]) -> bool:
    if name in _NOT_NAMES:
        return False
    return len(name) >= 3 or name in known


def find_clues(turns: list[Turn], unnamed: set[str], *, me: str = "", known: set[str] | None = None) -> list[Clue]:
    """Clues in *turns* pointing at the *unnamed* speakers."""
    known = known or set()
    clues: list[Clue] = []
    for i, turn in enumerate(turns):
        # Introduced: an unnamed speaker saying their own name.
        if turn.speaker in unnamed:
            for m in _INTRO.finditer(turn.text):
                name = m.group(1)
                if _name_ok(name, known) and name != me:
                    clues.append(Clue(turn.speaker, name, "introduced", turn.start, turn.speaker,
                                      _snippet(turn.text, m)))
        # Addressed: a name said at the end of a turn, answered by the next speaker.
        nxt = next((t for t in turns[i + 1:] if t.speaker != turn.speaker), None)
        if nxt is None or nxt.speaker not in unnamed:
            continue
        sentences = re.split(r"(?<=[.!?])\s+", turn.text)
        tail = " ".join(sentences[-2:])  # what was said just before the other person answered
        found: set[str] = set()
        for pattern in _ADDRESS:
            for m in pattern.finditer(tail):
                name = m.group(1)
                # "Detroit, Michigan": a capitalized word before the comma makes it a place.
                before = tail[:m.start(1)].rstrip(" ,")
                last_word = before.split()[-1] if before.split() else ""
                if last_word[:1].isupper() and last_word not in _NOT_NAMES and not last_word.endswith((".", "?", "!")):
                    continue
                if _name_ok(name, known) and name not in found and name != me and name != turn.speaker:
                    found.add(name)
                    clues.append(Clue(nxt.speaker, name, "addressed", turn.start, turn.speaker, _snippet(tail, m)))
    return clues


def _snippet(text: str, m: re.Match, width: int = 90) -> str:
    start = max(0, m.start() - width // 2)
    end = min(len(text), m.end() + width // 2)
    return ("…" if start else "") + text[start:end].strip() + ("…" if end < len(text) else "")


@dataclass
class Verdict:
    speaker: str
    name: str
    count: int  # weight of the clues for this name (an introduction counts double)
    lines: int  # separate lines that show it
    auto: bool  # strong enough to name the speaker without asking
    clues: list[Clue]


def weigh(clues: list[Clue], taken: set[str] | None = None) -> list[Verdict]:
    """The best name for each speaker. Automatic only when at least two separate lines point
    this name at this speaker, it beats any other name for them two to one (an introduction
    counts double), points at no other speaker as strongly, and isn't someone already named."""
    taken = taken or set()
    score: dict[str, Counter] = defaultdict(Counter)
    by_pair: dict[tuple[str, str], list[Clue]] = defaultdict(list)
    for c in clues:
        weight = 2 if c.kind == "introduced" else 1
        score[c.speaker][c.name] += weight
        by_pair[(c.speaker, c.name)].append(c)
    verdicts: list[Verdict] = []
    for speaker, names in score.items():
        (best, n), *rest = names.most_common()
        runner = rest[0][1] if rest else 0
        elsewhere = max((score[o][best] for o in score if o != speaker), default=0)
        evidence = by_pair[(speaker, best)]
        lines = len({(round(c.at), c.text) for c in evidence})
        # Two separate lines at least: one line can hold more than one person's speech.
        auto = lines >= 2 and n >= 2 * runner and elsewhere < n and best not in taken
        verdicts.append(Verdict(speaker, best, n, lines, auto, evidence[:3]))
    # A name can only be one person: keep it for the speaker it fits best.
    by_name: dict[str, list[Verdict]] = defaultdict(list)
    for v in verdicts:
        by_name[v.name].append(v)
    result = []
    for same in by_name.values():
        same.sort(key=lambda v: v.count, reverse=True)
        result.append(same[0])
        if len(same) > 1 and same[1].count == same[0].count:
            same[0].auto = False
    return result


def _known_names(folder: Path) -> set[str]:
    names: set[str] = set()
    info = folder / "meeting.json"
    if info.is_file():
        try:
            for a in json.loads(info.read_text()).get("attendees") or []:
                names.update(p for p in str(a).replace(",", " ").split() if p[:1].isupper())
        except (OSError, ValueError):
            pass
    try:
        from ownscribe.speakers.library import VoiceLibrary

        for n in VoiceLibrary().names():
            names.update(n.split())
    except Exception:
        pass
    return names


def folder_clues(folder: Path) -> tuple[dict | None, list[Verdict]]:
    """The speakers record and the verdicts for its unnamed speakers."""
    from ownscribe.output.naming import find_transcript

    record = read_record(folder)
    transcript = find_transcript(folder, ("md",))
    if record is None or transcript is None:
        return record, []
    speakers = record["speakers"]
    unnamed = {s["label"] for s in speakers
               if not s.get("named") and not s.get("ignored") and s.get("label") != record.get("them")}
    if not unnamed:
        return record, []
    turns = parse_transcript(transcript.read_text(errors="replace"))
    taken = {s["label"] for s in speakers if s.get("named")} | {record.get("me", "")}
    clues = find_clues(turns, unnamed, me=record.get("me", ""), known=_known_names(folder))
    return record, weigh(clues, taken)


def save_clues(folder: Path, record: dict, verdicts: list[Verdict]) -> None:
    """Writes each unnamed speaker's best name and its evidence into speakers.json."""
    by_speaker = {v.speaker: v for v in verdicts}
    for s in record["speakers"]:
        v = by_speaker.get(s.get("label"))
        if v is None or s.get("named") or s.get("ignored"):
            continue
        s["suggestion"] = v.name
        s["suggestion_source"] = "conversation"
        s["clues"] = [{"at": round(c.at, 1), "said_by": c.said_by, "text": c.text, "kind": c.kind} for c in v.clues]
        s["clue_count"] = v.lines
    (folder / RECORD_FILE).write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n")


def apply_clues(folder: Path, auto: bool = True, extra_notes: list[Path] | None = None) -> dict:
    """Finds clues in a recording, saves them as suggestions with their evidence, and (with
    *auto*) names the speakers the evidence is strong for. Returns what it did."""
    from ownscribe.speakers.rename import rename_speakers

    record, verdicts = folder_clues(folder)
    if record is None or not verdicts:
        return {"named": {}, "suggested": {}}
    save_clues(folder, record, verdicts)
    named = {v.speaker: v.name for v in verdicts if v.auto} if auto else {}
    if named:
        rename_speakers(folder, named, remember=False, extra_notes=extra_notes)
        # Mark them as named from the conversation (undo-able), keeping the evidence.
        record = read_record(folder) or record
        evidence = {v.name: v for v in verdicts if v.auto}
        for s in record["speakers"]:
            if s.get("label") in evidence:
                v = evidence[s["label"]]
                s["auto_named"] = True
                s["named_from"] = v.speaker
                s["clues"] = [{"at": round(c.at, 1), "said_by": c.said_by, "text": c.text, "kind": c.kind}
                              for c in v.clues]
                s["clue_count"] = v.lines
        (folder / RECORD_FILE).write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n")
    return {
        "named": named,
        "suggested": {v.speaker: v.name for v in verdicts if v.speaker not in named},
        "verdicts": [{**asdict(v), "clues": [asdict(c) for c in v.clues]} for v in verdicts],
    }


def condensed_for_names(speaker_text: str, max_chars: int) -> str:
    """For long calls: just the stretches where a name is said, a line either side, so the
    model sees every clue instead of only the start of the call."""
    if len(speaker_text) <= max_chars:
        return speaker_text
    lines = speaker_text.splitlines()
    keep: set[int] = set()
    mention = re.compile(
        r"\b(?:hey|hi|thanks|thank you|this is|my name is|i'm|go ahead)\b|,\s+[A-Z][a-z]+\s*[?.!]?$", re.IGNORECASE)
    for i, line in enumerate(lines):
        if mention.search(line):
            keep.update(range(max(0, i - 1), min(len(lines), i + 2)))
    out: list[str] = []
    last = -2
    for i in sorted(keep):
        if i != last + 1:
            out.append("…")
        out.append(lines[i])
        last = i
    text = "\n".join(out)
    return text[:max_chars] if len(text) > max_chars else (text or speaker_text[:max_chars])


def undo_auto(folder: Path, name: str, extra_notes: list[Path] | None = None) -> bool:
    """Puts back a speaker named automatically from the conversation: "Mike" goes back to
    "Speaker 2", with Mike as a suggestion again."""
    from ownscribe.speakers.rename import rename_speakers

    record = read_record(folder)
    if record is None:
        return False
    speaker = next((s for s in record["speakers"] if s.get("label") == name and s.get("auto_named")), None)
    if speaker is None or not speaker.get("named_from"):
        return False
    original = speaker["named_from"]
    clues, count = speaker.get("clues"), speaker.get("clue_count")
    rename_speakers(folder, {name: original}, remember=False, extra_notes=extra_notes)
    record = read_record(folder) or record
    for s in record["speakers"]:
        if s.get("label") == original:
            s["named"] = False
            s.pop("auto_named", None)
            s.pop("named_from", None)
            s["suggestion"] = name
            s["suggestion_source"] = "conversation"
            if clues:
                s["clues"] = clues
                s["clue_count"] = count
    (folder / RECORD_FILE).write_text(json.dumps(record, indent=2, ensure_ascii=False) + "\n")
    return True
