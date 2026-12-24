"""Ask: answer questions across all calls, emails and commitments, entirely on this Mac.

Unlike the upstream two-stage search (search.py), this works without summaries:

1. Every recording's transcript is split into short passages (and its summary, if any,
   is one more passage).
2. The passages are ranked against the question with BM25 keyword scoring and by meaning
   (meaning.py), limited to a date range when the question names one ("yesterday", "last week", ...).
3. Filed emails are passages too, and commitments that fit the question are added as they
   stand now (open or done), so "what do I owe Dana?" is answered from the list itself.
4. The best passages go to the local model, which answers and cites them as [1], [2].

A follow-up ("and who owns that?") is first written out as a question of its own, from the ones
before it, so that the search has something to look for.

Passages and their words are cached (passage_cache.py), so only what changed is read again.

Helper functions return data; ``ask()`` prints (plain text, or JSON lines for apps).
"""

from __future__ import annotations

import json
import math
import re
import sys
from collections import Counter
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from pathlib import Path

from ownscribe.config import Config
from ownscribe.output.naming import find_notes, find_summary, find_transcript, recording_folders
from ownscribe.summarization.base import estimate_tokens

# -- Data -------------------------------------------------------------------


@dataclass
class MeetingDoc:
    folder: Path
    title: str
    started: datetime
    notes: Path | None
    transcript: Path | None
    summary: Path | None
    source: str = "meeting"  # or "email", "commitment"
    extra_files: list[Path] = field(default_factory=list)  # read besides those above (an email's messages)

    @property
    def label(self) -> str:
        return f"{self.started:%Y-%m-%d %H:%M} · {self.title}"


@dataclass
class Passage:
    meeting: MeetingDoc
    text: str  # "Speaker: words" lines
    start: float | None  # seconds into the recording; None for the summary
    kind: str = "transcript"  # or "summary", "email", "commitment"
    tokens: list[str] = field(default_factory=list)
    score: float = 0.0
    # For a commitment: which one, and where it came from ("meeting", "email" or "typed").
    item_id: str = ""
    origin: str = ""
    origin_title: str = ""


# -- Discovery --------------------------------------------------------------


def discover_meetings(output_dir: Path) -> list[MeetingDoc]:
    """Recording folders under *output_dir* that have something to read, newest first."""
    if not output_dir.is_dir():
        return []
    found: list[MeetingDoc] = []
    for folder, parsed in recording_folders(output_dir):
        try:
            started = parsed.started
        except ValueError:
            continue
        transcript = find_transcript(folder, ("md",))
        summary = find_summary(folder, ("md",))
        notes = find_notes(folder)
        doc = MeetingDoc(
            folder=folder,
            title=parsed.title or "Recording",
            started=started,
            notes=notes,
            transcript=transcript,
            summary=summary,
        )
        if doc.transcript or doc.summary or doc.notes:
            found.append(doc)
    found.sort(key=lambda d: d.started, reverse=True)
    return found


def discover_emails(output_dir: Path, project: str | None = None) -> list[MeetingDoc]:
    """Filed emails as documents, newest first (one project's, with *project*)."""
    from ownscribe.emails import EARLIER_DIR, MESSAGE_FILE, all_emails

    found = []
    for folder, info in all_emails(output_dir):
        if project is not None and (info.get("project") or "").lower() != project.strip().lower():
            continue
        started = _local_time(info.get("sent") or info.get("imported"))
        message = folder / MESSAGE_FILE
        if started is None or not message.is_file():
            continue
        earlier = folder / EARLIER_DIR
        files = [message, *(sorted(earlier.glob("*.eml")) if earlier.is_dir() else [])]
        found.append(MeetingDoc(folder, info.get("subject") or "Email", started, None, None, None,
                                source="email", extra_files=files))
    return found


def _local_time(value: str | None) -> datetime | None:
    """An ISO time as local time without a zone, like a meeting's."""
    try:
        when = datetime.fromisoformat(value or "")
    except ValueError:
        return None
    return when.astimezone().replace(tzinfo=None) if when.tzinfo else when


# -- Passages ---------------------------------------------------------------

_PASSAGE_WORDS = 160


def _transcript_text(doc: MeetingDoc) -> str:
    if doc.transcript:
        return doc.transcript.read_text(errors="replace")
    if doc.notes:
        # A notes file carries the transcript under "## Transcript".
        text = doc.notes.read_text(errors="replace")
        marker = text.find("\n## Transcript")
        if marker >= 0:
            return text[marker + 1 :].split("\n", 1)[-1]
    return ""


def _strip_summary(text: str) -> str:
    return re.sub(r"^# Meeting Summary\s*", "", text.strip())


def build_passages(doc: MeetingDoc, words_per_passage: int = _PASSAGE_WORDS) -> list[Passage]:
    from ownscribe.output.markdown import parse_transcript

    if doc.source == "email":
        return _email_passages(doc, words_per_passage)
    passages: list[Passage] = []
    if doc.summary:
        summary = _strip_summary(doc.summary.read_text(errors="replace"))
        if summary:
            passages.append(Passage(doc, summary, None, kind="summary"))

    result = parse_transcript(_transcript_text(doc))
    if result is None:
        return passages

    lines: list[str] = []
    count = 0
    start: float | None = None
    speaker: str | None = None
    for seg in result.segments:
        text = seg.text.strip()
        if seg.translation and seg.translation.strip() != text:
            # Both, so English questions match and the model sees the original wording.
            text = f"{text} ({seg.translation.strip()})"
        if not text:
            continue
        if start is None:
            start = seg.start
        if lines and seg.speaker == speaker:
            lines[-1] += " " + text
        else:
            lines.append(f"{seg.speaker}: {text}" if seg.speaker else text)
            speaker = seg.speaker
        count += len(text.split())
        if count >= words_per_passage:
            passages.append(Passage(doc, "\n".join(lines), start))
            lines, count, start, speaker = [], 0, None, None
    if lines:
        passages.append(Passage(doc, "\n".join(lines), start))
    return passages


def _email_passages(doc: MeetingDoc, words_per_passage: int) -> list[Passage]:
    """The new text of each email in the thread, latest first, each part starting with who wrote it."""
    from ownscribe.emails import parse_email

    passages = []
    for path in doc.extra_files:
        try:
            email = parse_email(path.read_bytes())
        except Exception:  # one unreadable message doesn't lose the thread
            continue
        when = email.sent.astimezone().strftime("%Y-%m-%d") if email.sent else ""
        head = f"From {email.sender} to {', '.join(email.to[:6])}" + (f", {when}" if when else "") + ":\n"
        lines: list[str] = []
        count = 0
        for line in email.body.splitlines():
            lines.append(line)
            count += len(line.split())
            if count >= words_per_passage:
                passages.append(Passage(doc, head + "\n".join(lines).strip(), None, kind="email"))
                lines, count = [], 0
        if any(line.strip() for line in lines):
            passages.append(Passage(doc, head + "\n".join(lines).strip(), None, kind="email"))
    return passages


# -- Commitments ------------------------------------------------------------

_OWE_RE = re.compile(r"\b(owe[sd]?|owing|waiting (on|for)|commit\w*|promis\w*|to-?dos?|action items?|overdue|due|"
                     r"outstanding|on my plate|follow[- ]?ups?|tasks?|asked to do)\b", re.I)
_THEIRS_RE = re.compile(r"\b(waiting (on|for)|owes? me|owed? to me|promised me)\b", re.I)
_MINE_RE = re.compile(r"\b(do i owe|i owe|did i (promise|commit)|have i (promised|committed)|"
                      r"my (to-?dos?|action items?|tasks?)|on my plate|was i asked)\b", re.I)
_DONE_RE = re.compile(r"\b(done|finished|completed?|closed)\b", re.I)
_OWE_WORDS = "owe owes owed waiting commitment commitments promised promise todo todos task tasks item items action " \
             "due overdue open outstanding follow ups done finished completed closed asked plate"


def commitment_passages(output_dir: Path, me: str, question: str, date_range: DateRange | None = None,
                        project: str | None = None, projects: dict[str, str] | None = None,
                        today: date | None = None) -> list[Passage]:
    """Commitments that fit *question*, best first, as they stand now. A question about who owes
    what gets the list (narrowed by the names and topics in it); others only close matches."""
    from ownscribe.commitments import MINE, THEIRS, all_commitments

    rows = all_commitments(output_dir, me, projects=projects)
    if project is not None:
        rows = [r for r in rows if (r["project"] or "").lower() == project.strip().lower()]
    asks = bool(_OWE_RE.search(question))
    text = question.lower().replace(date_range.phrase, " ") if date_range else question.lower()
    words = set(tokenize(text)) - (set(tokenize(_OWE_WORDS, keep_stop_words=True)) if asks else set())
    now = (today or date.today()).isoformat()
    if asks:
        if _THEIRS_RE.search(question):
            rows = [r for r in rows if r["direction"] == THEIRS]
        elif _MINE_RE.search(question):
            rows = [r for r in rows if r["direction"] != THEIRS]
        if not _DONE_RE.search(question):
            rows = [r for r in rows if not r["done"]]
        if re.search(r"\boverdue\b", question, re.I):
            rows = [r for r in rows if r.get("due_date") and r["due_date"] < now and not r["done"]]
    if date_range:
        first, last = date_range.start.isoformat(), date_range.end.isoformat()
        rows = [r for r in rows if first <= (r.get("started") or "")[:10] <= last
                or (r.get("due_date") and first <= r["due_date"] <= last)]
    scored = []
    for r in rows:
        source = "typed in" if r["source"] == "typed" else f"{'email' if r['source'] == 'email' else 'call'}: " \
                                                           f"{r.get('meeting') or ''}"
        who = r.get("owner") or "Nobody yet"
        state = f"done {r.get('done_at') or ''}".strip() if r["done"] else "open"
        line = f"{who} owes: {r['text']} ({state}"
        if r.get("due_date") or r.get("due"):
            line += f"; due {r.get('due_date') or r.get('due')}"
        line += f"; {source}"
        if r["project"]:
            line += f"; project {r['project']}"
        line += ")"
        if r.get("done_note"):
            line += f" What was done: {r['done_note']}"
        shared = words & set(tokenize(line + " " + (r.get("sender") or "")))
        if words and not shared:
            continue
        if not asks and (len(shared) < 2 or len(shared) < 0.5 * len(words)):
            continue
        doc = MeetingDoc(Path(r["folder"]), r["text"], _local_time(r.get("started")) or datetime.min, None, None, None,
                         source="commitment")
        p = Passage(doc, line, r.get("at"), kind="commitment")
        p.score = len(shared) / max(1, len(words))
        p.item_id, p.origin, p.origin_title = r["id"], r["source"], r.get("meeting") or ""
        overdue = r["direction"] == MINE and (r.get("due_date") or "9999") < now
        scored.append((-p.score, r["done"], not overdue, r.get("due_date") or "9999", -doc.started.toordinal(), p))
    scored.sort(key=lambda row: row[:-1])
    return [row[-1] for row in scored]


# -- Words ------------------------------------------------------------------

_STOP_WORDS = """a an the is are was were be been being have has had do does did will would shall should may might
    can could of in to for on with at by from about into through during before after above below between out
    off over under again further then once here there when where why how all each every both few more most
    other some such no nor not only own same so than too very and but or if what which who whom whose this
    that these those i me my myself we our ours ourselves you your yours yourself yourselves he him his
    himself she her hers herself it its itself they them their theirs themselves am s t d ll ve re m don
    didn doesn isn wasn aren weren won any anything something anyone someone
    tell show give find know think get got let us please just also really like okay ok yeah yes
    meeting meetings call calls talk talked talking discuss discussed discussion say said says mention
    mentioned mentions conversation summarize summary recap anybody everyone
    el la los las un una unos unas de del al y o que en es por para con se su sus lo le les me mi"""
_STOP = frozenset(_STOP_WORDS.split())


def _stem(word: str) -> str:
    """A light suffix strip so 'deadlines'/'deadline' and 'migrating'/'migrated' match."""
    for suffix, minimum in (("ies", 5), ("ing", 6), ("ed", 5), ("es", 5), ("s", 4)):
        if word.endswith(suffix) and len(word) >= minimum:
            if suffix == "ies":
                return word[:-3] + "y"
            if suffix == "es" and not word.endswith(("ses", "xes", "zes", "ches", "shes")):
                word = word[:-1]
            else:
                word = word[: -len(suffix)]
            break
    # "decide" / "decided" / "decides" all become "decid".
    if len(word) > 4 and word.endswith("e"):
        word = word[:-1]
    return word


_WORD_RE = re.compile(r"[a-z0-9áéíóúñü]+(?:'[a-z]+)?")


def tokenize(text: str, keep_stop_words: bool = False) -> list[str]:
    words = [w.split("'")[0] for w in _WORD_RE.findall(text.lower())]
    return [_stem(w) for w in words if keep_stop_words or (w not in _STOP and len(w) > 1)]


# -- Dates in questions -----------------------------------------------------

_WEEKDAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]


@dataclass
class DateRange:
    start: date
    end: date  # inclusive
    phrase: str


def parse_date_range(question: str, today: date | None = None) -> DateRange | None:
    """A date range named in the question ("yesterday", "last week", "past 3 days", ...)."""
    today = today or date.today()
    q = question.lower()
    week_start = today - timedelta(days=today.weekday())
    month_start = today.replace(day=1)

    if m := re.search(r"\b(?:past|last)\s+(\d{1,3})\s+(day|week|month)s?\b", q):
        n, unit = int(m.group(1)), m.group(2)
        days = n * {"day": 1, "week": 7, "month": 30}[unit]
        return DateRange(today - timedelta(days=days - 1 if unit == "day" else days), today, m.group(0))
    if m := re.search(r"\btoday\b|\bthis morning\b|\bthis afternoon\b|\bearlier today\b", q):
        return DateRange(today, today, m.group(0))
    if m := re.search(r"\byesterday\b", q):
        day = today - timedelta(days=1)
        return DateRange(day, day, m.group(0))
    if m := re.search(r"\blast week\b|\bprevious week\b", q):
        start = week_start - timedelta(days=7)
        return DateRange(start, start + timedelta(days=6), m.group(0))
    if m := re.search(r"\bthis week\b", q):
        return DateRange(week_start, today, m.group(0))
    if m := re.search(r"\blast month\b|\bprevious month\b", q):
        end = month_start - timedelta(days=1)
        return DateRange(end.replace(day=1), end, m.group(0))
    if m := re.search(r"\bthis month\b", q):
        return DateRange(month_start, today, m.group(0))
    # "on Monday", "last Friday", "Tuesday's call"; a bare "the Friday deadline" is not a date.
    if m := re.search(r"\b(?:on|last|this past)\s+(" + "|".join(_WEEKDAYS) + r")\b|\b("
                      + "|".join(_WEEKDAYS) + r")'s\b", q):
        target = _WEEKDAYS.index(m.group(1) or m.group(2))
        back = (today.weekday() - target) % 7
        if back == 0 and ("last" in m.group(0) or "past" in m.group(0)):
            back = 7
        day = today - timedelta(days=back)
        return DateRange(day, day, m.group(0))
    return None


_COUNT_WORDS = {"two": 2, "three": 3, "four": 4, "five": 5, "couple of": 2, "few": 3}
_RECENT_RE = re.compile(
    r"\b(?:last|latest|most recent|previous|newest|recent)\s+"
    r"(?:(\d{1,2}|two|three|four|five|couple of|few)\s+)?"
    r"(?:meeting|call|recording|session|sync)s?\b"
)


@dataclass
class Recent:
    count: int
    phrase: str


def parse_recent(question: str) -> Recent | None:
    """'the last meeting', 'my latest call', 'last 3 meetings': the newest N recordings."""
    m = _RECENT_RE.search(question.lower())
    if not m:
        return None
    raw = m.group(1)
    if raw is None:
        plural = m.group(0).endswith("s")
        count = 3 if plural else 1
    else:
        count = int(raw) if raw.isdigit() else _COUNT_WORDS[raw]
    return Recent(max(1, min(count, 10)), m.group(0))


# -- Ranking ----------------------------------------------------------------


def rank_passages(
    question: str,
    passages: list[Passage],
    date_range: DateRange | None = None,
) -> list[Passage]:
    """Passages that share words with the question, best first (BM25, title words count double)."""
    query = query_words(question, date_range)
    if not query or not passages:
        return []
    for p in passages:
        p.tokens = tokenize(p.text) + tokenize(p.meeting.title) * 2
    return _bm25(query, passages, len(passages), sum(len(p.tokens) for p in passages))


def query_words(question: str, date_range: DateRange | None = None) -> list[str]:
    text = question.lower()
    if date_range:
        text = text.replace(date_range.phrase, " ")
    return list(dict.fromkeys(tokenize(text)))


def _by_meaning(config: Config, question: str, docs: list[MeetingDoc], date_range: DateRange | None = None,
                embedder=None) -> list[Passage]:
    """The passages closest in meaning to *question*; none when that's off or its model isn't here."""
    from ownscribe import meaning

    if not docs or not meaning.usable(config):
        return []
    if date_range:
        question = question.lower().replace(date_range.phrase, " ")
    return meaning.nearest(" ".join(question.split()), docs, embedder) or []


def search_docs(question: str, docs: list[MeetingDoc], date_range: DateRange | None = None) -> list[Passage]:
    """rank_passages over everything in *docs*, through the passage cache."""
    from ownscribe import passage_cache

    query = query_words(question, date_range)
    if not query or not docs:
        return []
    found = passage_cache.candidates(docs, query, build_passages, tokenize)
    if found is None:
        return rank_passages(question, [p for doc in docs for p in build_passages(doc)], date_range)
    passages, total, words = found
    return _bm25(query, passages, total, words) if passages else []


def _bm25(query: list[str], passages: list[Passage], n: int, words: int) -> list[Passage]:
    """*passages* scored among *n* passages of *words* words in all (those that share no word with
    the question don't have to be given: they score nothing)."""
    from ownscribe.passage_cache import document_counts

    avg_len = words / n or 1.0
    df = document_counts(passages)

    k1, b = 1.2, 0.75
    ranked: list[Passage] = []
    for p in passages:
        counts = Counter(p.tokens)
        score = 0.0
        matched = 0
        for term in query:
            tf = counts.get(term, 0)
            if not tf:
                continue
            matched += 1
            idf = math.log(1 + (n - df[term] + 0.5) / (df[term] + 0.5))
            score += idf * tf * (k1 + 1) / (tf + k1 * (1 - b + b * len(p.tokens) / avg_len))
        if matched:
            # Passages matching more of the question's words beat ones repeating a single word.
            p.score = score * (1 + 0.5 * (matched - 1) / max(1, len(query) - 1))
            ranked.append(p)
    ranked.sort(key=lambda p: (p.score, p.meeting.started), reverse=True)
    return ranked


def select_passages(
    ranked: list[Passage],
    token_budget: int,
    max_passages: int = 12,
    max_per_meeting: int = 4,
) -> list[Passage]:
    """The best passages that fit the budget, at most *max_per_meeting* from one meeting."""
    chosen: list[Passage] = []
    used = 0
    per_meeting: Counter = Counter()
    for p in ranked:
        if len(chosen) >= max_passages:
            break
        if per_meeting[p.meeting.folder] >= max_per_meeting:
            continue
        cost = estimate_tokens(p.text) + 30
        if used + cost > token_budget:
            continue
        chosen.append(p)
        used += cost
        per_meeting[p.meeting.folder] += 1
    return chosen


def _spread(passages: list[Passage], budget: int) -> list[Passage]:
    """Passages from start to end of a meeting that fit *budget*: all of them if they fit,
    else evenly spaced ones, so the whole meeting is represented and not just its opening."""
    costs = [estimate_tokens(p.text) + 30 for p in passages]
    if sum(costs) <= budget:
        return passages
    average = max(1, sum(costs) // len(costs))
    keep = max(1, min(len(passages), budget // average))
    picked: list[Passage] = []
    used = 0
    for i in range(keep):
        # From the first passage to the last, evenly spaced.
        j = round(i * (len(passages) - 1) / (keep - 1)) if keep > 1 else 0
        if used + costs[j] > budget:
            break
        picked.append(passages[j])
        used += costs[j]
    return picked


def overview_passages(meetings: list[MeetingDoc], token_budget: int, limit: int = 6) -> list[Passage]:
    """For questions without searchable words ("what happened yesterday?", "what was the last
    meeting about?"): each meeting's summary if it has one, else passages spread across its
    transcript, newest meetings first."""
    chosen: list[Passage] = []
    meetings = meetings[:limit]
    per_meeting = max(400, token_budget // max(1, len(meetings)))
    for doc in meetings:
        passages = build_passages(doc)
        summary = [p for p in passages if p.kind == "summary"]
        if summary:
            chosen.extend(_spread(summary[:1], per_meeting))  # a summary covers the whole meeting
        else:
            chosen.extend(_spread(passages, per_meeting))
    return chosen


# -- Prompt -----------------------------------------------------------------

ANSWER_SYSTEM = """You answer questions about {me}'s own work, using only the excerpts provided: from meetings, \
emails and {me}'s list of commitments.
In the excerpts, "{me}" is the person asking you; "{them}" means the other people on the call.
Each excerpt starts with its number in brackets, then the date, time and title, and where it is from. \
A commitment says who owes what and whether it is open or done now: for that, trust it over what was said earlier.

Rules:
- Answer directly in the first sentence, then add short supporting details or bullet points if useful.
- After each statement, cite the excerpts it comes from by number, like [2] or [1][3].
- Use only what the excerpts say. If they don't answer the question, say you couldn't find it \
and stop; don't guess.
- When excerpts from different days disagree, prefer the most recent one and say what changed.
- Refer to meetings by date and title, not by folder names.
- Don't comment on the excerpts themselves (which one is newer, what they leave out); just answer.
- Keep it brief. Today is {today}."""

ANSWER_PROMPT = """Question: {question}

Excerpts:

{excerpts}

Answer the question from these excerpts, citing them by number."""


def _clock(seconds: float | None) -> str:
    if seconds is None:
        return "summary"
    m, s = divmod(int(seconds), 60)
    h, m = divmod(m, 60)
    return f"{h:d}:{m:02d}:{s:02d}" if h else f"{m:d}:{s:02d}"


def format_excerpts(passages: list[Passage]) -> str:
    blocks = []
    for i, p in enumerate(passages, 1):
        if p.kind == "commitment":
            blocks.append(f"[{i}] commitment, from {p.meeting.started:%Y-%m-%d}\n{p.text}")
            continue
        where = {"summary": "meeting summary", "email": "email"}.get(p.kind) or f"at {_clock(p.start)}"
        blocks.append(f"[{i}] {p.meeting.started:%a %Y-%m-%d %H:%M} · {p.meeting.title} ({where})\n{p.text}")
    return "\n\n".join(blocks)


def order_for_prompt(passages: list[Passage]) -> list[Passage]:
    """Oldest meeting first and in recording order, so the model reads events as they happened."""
    return sorted(passages, key=lambda p: (p.meeting.started, -1 if p.start is None else p.start))


def cited_numbers(answer: str, count: int) -> list[int]:
    found: list[int] = []
    for group in re.findall(r"\[([\d,\s]+)\]", answer):
        for part in re.split(r"[,\s]+", group.strip()):
            if part.isdigit() and 1 <= int(part) <= count and int(part) not in found:
                found.append(int(part))
    return found


def source_entry(number: int, p: Passage) -> dict:
    return {
        "ref": number,
        "title": p.meeting.title,
        "date": f"{p.meeting.started:%Y-%m-%d}",
        "time": f"{p.meeting.started:%H:%M}",
        "at": _clock(p.start) if p.start is not None else "",
        "start": p.start,
        "item": p.item_id,
        "origin": p.origin or p.meeting.source,
        "kind": p.kind,
        "folder": str(p.meeting.folder),
        "notes": str(p.meeting.notes or p.meeting.transcript or p.meeting.folder),
    }


# -- Running ----------------------------------------------------------------


@dataclass
class Prepared:
    passages: list[Passage]  # in prompt order, numbered from 1
    meetings_searched: int
    date_range: DateRange | None
    recent: Recent | None = None


def prepare(
    config: Config,
    question: str,
    token_budget: int,
    since: str | None = None,
    until: str | None = None,
    today: date | None = None,
    folder: str | None = None,
    folders: set[str] | None = None,
    project: str | None = None,
    everything: bool = False,
) -> Prepared:
    """The passages that answer *question*. With *everything*, filed emails and commitments are
    searched as well as meetings (unless the question is about one recording or "the last call")."""
    meetings = discover_meetings(config.output.resolved_dir)
    if folders is not None:  # one project's meetings
        meetings = [m for m in meetings if str(m.folder) in folders]
    if folder:
        # One meeting: no dates or "last meeting" filtering, and the whole meeting if nothing matches.
        target = Path(folder).resolve()
        meetings = [m for m in meetings if m.folder.resolve() == target]
        passages = [p for doc in meetings for p in build_passages(doc)]
        chosen = select_passages(rank_passages(question, passages), token_budget)
        if alike := _by_meaning(config, question, meetings) if query_words(question) else []:
            chosen = _with_meaning(chosen, alike, meetings, token_budget, overview=len(chosen) < 3)
        elif len(chosen) < 3:
            chosen = overview_passages(meetings, token_budget)
        return Prepared(order_for_prompt(chosen), len(meetings), None)
    date_range = parse_date_range(question, today)
    start = date.fromisoformat(since) if since else (date_range.start if date_range else None)
    end = date.fromisoformat(until) if until else (date_range.end if date_range else None)
    if start:
        meetings = [m for m in meetings if m.started.date() >= start]
    if end:
        meetings = [m for m in meetings if m.started.date() <= end]

    recent = parse_recent(question)
    query = question
    if recent:
        meetings = meetings[: recent.count]  # newest first
        query = query.lower().replace(recent.phrase, " ")

    docs = list(meetings)
    commitments: list[Passage] = []
    if everything and not recent:
        docs += [d for d in discover_emails(config.output.resolved_dir, project)
                 if (not start or d.started.date() >= start) and (not end or d.started.date() <= end)]
        asked = date_range or (DateRange(start or date.min, end or date.max, "") if start or end else None)
        if asked and not asked.phrase:
            asked = DateRange(asked.start, asked.end, "\0")  # from options: nothing to cut from the question
        commitments = commitment_passages(config.output.resolved_dir, config.speakers.me_label or "Me", question,
                                          asked, project, _projects(config), today)
        # A question about who owes what gets the list; otherwise a few close matches beside the passages.
        commitments = commitments[: 30 if _OWE_RE.search(question) else 4]
        token_budget -= sum(estimate_tokens(p.text) + 30 for p in commitments)
    has_words = bool(query_words(query, date_range))
    found = search_docs(query, docs, date_range) if has_words else []
    if has_words and (alike := _by_meaning(config, query, docs, date_range)):
        scoped = bool(start or end or recent)
        chosen = _with_meaning(found, alike, meetings, token_budget, overview=scoped and not found, per_meeting=4)
    else:
        chosen = select_passages(found, token_budget)
    if not chosen and (start or end or recent or not has_words):
        chosen = overview_passages(meetings, token_budget)
    return Prepared(order_for_prompt(chosen) + commitments, len(docs), date_range, recent)


def _with_meaning(found: list[Passage], alike: list[Passage], meetings: list[MeetingDoc], budget: int,
                  overview: bool, per_meeting: int = 12) -> list[Passage]:
    """The best of what words and meaning found. With *overview* (hardly any words matched, in a few
    meetings), what the meetings were about comes first, in half the room."""
    from ownscribe.meaning import blend

    # One word in common ("send") is no reason to read a passage when others match far better.
    found = [p for p in found if p.score >= 0.4 * found[0].score]
    chosen = overview_passages(meetings, budget // 2) if overview else []
    have = {(p.meeting.folder, p.start, p.text) for p in chosen}
    rest = [p for p in blend(found, alike) if (p.meeting.folder, p.start, p.text) not in have]
    left = budget - sum(estimate_tokens(p.text) + 30 for p in chosen)
    # A smaller model (they get a smaller window) finds the answer more often among fewer passages.
    return chosen + select_passages(rest, left, max_passages=16 if budget > 8000 else 8, max_per_meeting=per_meeting)


def _projects(config: Config) -> dict[str, str]:
    """Each meeting's project, from the index."""
    try:
        from ownscribe.meetings_index import build_index

        return {e.folder: e.project for e in build_index(config.output.resolved_dir, me=config.speakers.me_label,
                                                         them=config.speakers.them_label)}
    except Exception:  # projects only label commitments here
        return {}


class _Output:
    """Plain text for people, or one JSON object per line for apps (--json)."""

    def __init__(self, as_json: bool) -> None:
        self.as_json = as_json

    def emit(self, event: str, **data) -> None:
        if self.as_json:
            sys.stdout.write(json.dumps({"event": event, **data}, ensure_ascii=False) + "\n")
            sys.stdout.flush()
        elif event == "status":
            sys.stderr.write(data["message"] + "\n")
            sys.stderr.flush()
        elif event == "token":
            sys.stdout.write(data["text"])
            sys.stdout.flush()
        elif event == "question":
            sys.stderr.write(f"Looking for: {data['text']}\n")
            sys.stderr.flush()
        elif event == "error":
            sys.stderr.write("Error: " + data["message"] + "\n")
        elif event == "sources" and data["sources"]:
            lines = ["", "", "Sources:"]
            for s in data["sources"]:
                at = f" at {s['at']}" if s["at"] and s["kind"] == "transcript" else f" ({s['kind']})"
                lines.append(f"  [{s['ref']}] {s['date']} {s['time']} · {s['title']}{at}")
            sys.stdout.write("\n".join(lines) + "\n")
        elif event == "answer" and data.get("final_only"):
            sys.stdout.write(data["text"] + "\n")


def _stream_answer(summarizer, system: str, prompt: str, on_token) -> str:
    """The model's answer, streamed token by token when the backend supports it."""
    from ownscribe.summarization.prompts import clean_response

    get_llm = getattr(summarizer, "_get_llm", None)
    if get_llm is None:
        text = summarizer.chat(system, prompt)
        on_token(text)
        return text
    from ownscribe.summarization.model_lock import model_turn

    llm = get_llm()
    parts: list[str] = []
    with model_turn():  # the whole stream: tokens are decoded as they're read
        stream = llm.create_chat_completion(
            messages=[{"role": "system", "content": system}, {"role": "user", "content": prompt}],
            stream=True,
            max_tokens=700,
            temperature=0.2,
        )
        for chunk in stream:
            delta = chunk["choices"][0].get("delta", {}).get("content")
            if delta:
                parts.append(delta)
                on_token(delta)
    return clean_response("".join(parts))


# -- Follow-up questions ----------------------------------------------------

#: Questions before this one that a follow-up can refer to, and how much of each answer is read.
_TURNS = 4
_TURN_CHARS = 1200

FOLLOW_UP_SYSTEM = """You prepare questions for a search through someone's meeting notes. You get the conversation \
so far and the person's next question. Write that next question so it makes sense to someone who hasn't seen the \
conversation: replace words like "that", "it", "they", "he", "she" and "the second one" with the names and topics \
they stand for, and add the topic when it's left out.
If the next question already makes sense alone, or is about something new, repeat it exactly as it is.
Keep any dates and names in it. Don't answer it. Write only the question."""


# What makes a question lean on the one before: "it", "that" (not "this week"), "and …", "why?".
_LEANS_RE = re.compile(
    r"\b(that|those|these|it|its|they|them|their|he|him|his|she|her|hers|ones?|same|former|latter|else|there|instead)\b"
    r"|\bthis\b(?!\s+(?:morning|afternoon|week|month|quarter|year)\b)"
    r"|^(and|but|so|or|then|also|what about|how about)\b", re.I)
_MINE_WORD_RE = re.compile(r"\b(i|me|my|mine|we|us|our)\b", re.I)
# About the last answer rather than the meetings: "shorter please", "in bullet points".
_RESTYLE_RE = re.compile(
    r"^(please |can you |could you )*(make (it|that) |say (it|that) |put (it|that) )?(a bit |much |even )?"
    r"(shorter|longer|simpler|(in )?more detail(ed|s)?|(as |in )?(a )?(bullets?( points?)?|list|table)|"
    r"in one sentence|in plain english|rephrase( (it|that))?|shorten( (it|that))?)( please)?[.!?]*$", re.I)


def leans_on_earlier(question: str) -> bool:
    return len(question.split()) <= 3 or bool(_LEANS_RE.search(question))


@dataclass
class Turn:
    question: str
    answer: str


def read_history(data) -> list[Turn]:
    """The conversation so far, from the app's JSON: [{"question", "answer"}, …], oldest first."""
    turns = []
    for row in data if isinstance(data, list) else []:
        if not isinstance(row, dict):
            continue
        question, answer = str(row.get("question") or "").strip(), str(row.get("answer") or "")
        answer = re.sub(r"\s*\[[\d,\s]+\]", "", answer).strip()  # its source numbers mean nothing here
        if question and answer:
            turns.append(Turn(question, answer[:_TURN_CHARS] + ("…" if len(answer) > _TURN_CHARS else "")))
    return turns[-_TURNS:]


def _conversation(history: list[Turn]) -> str:
    return "\n\n".join(f"Question: {t.question}\nAnswer: {t.answer}" for t in history)


def stand_alone(question: str, history: list[Turn], summarizer) -> str:
    """*question* written out so it can be searched for; as it is when that doesn't work out."""
    if not leans_on_earlier(question):
        return question
    try:
        text = summarizer.chat(FOLLOW_UP_SYSTEM, f"The conversation so far:\n\n{_conversation(history)}\n\n"
                                                 f"The next question: {question}\n\nWrite it out:")
    except Exception:
        return question
    lines = [line.strip() for line in (text or "").splitlines() if line.strip()]
    if len(lines) != 1:  # it answered, or explained
        return question
    written = re.sub(r"^(the )?(next |rewritten )?question:\s*", "", lines[0], flags=re.I).strip().strip('"“”').strip()
    if not written or len(written) > max(300, 3 * len(question)):
        return question
    if _MINE_WORD_RE.search(question) and not _MINE_WORD_RE.search(written):  # it made it about someone else
        return question
    return written


def _model_cached(model: str) -> bool:
    from ownscribe.summarization import model_is_cached

    return model_is_cached(model)


def ask(
    config: Config,
    question: str,
    since: str | None = None,
    until: str | None = None,
    as_json: bool = False,
    summarizer=None,
    folder: str | None = None,
    folders: set[str] | None = None,
    project: str | None = None,
    history: list[Turn] | None = None,
) -> int:
    """Answer *question* from the meetings in the output folder (or just *folders*). *history* is the
    conversation it may be a follow-up in. Returns an exit status."""
    owns_summarizer = bool(history) and summarizer is None  # used twice, so loaded once
    if owns_summarizer:
        summarizer = _open_model(config, _Output(as_json))
        if summarizer is None:
            return 1
    try:
        return _ask(config, question, since, until, as_json, summarizer, folder, folders, project, history or [])
    finally:
        if owns_summarizer:
            summarizer.close()


def _ask(config: Config, question: str, since: str | None, until: str | None, as_json: bool, summarizer,
         folder: str | None, folders: set[str] | None, project: str | None, history: list[Turn]) -> int:
    out = _Output(as_json)
    question = question.strip()
    if not question:
        out.emit("error", message="Ask a question.")
        return 2

    again = ""
    if history and _RESTYLE_RE.match(question):  # the last question once more, put differently
        question, again = history[-1].question, question
        history = history[-1:]
    elif history:
        out.emit("status", message="Reading your question…")
        written = stand_alone(question, history, summarizer)
        if written.rstrip("?. ").lower() != question.rstrip("?. ").lower():
            question = written
            out.emit("question", text=question)
        history = []  # it's all in the question now; the rest would only get in the way

    context = config.summarization.context_size or 8192
    # Passages the model reads. A large window (the 32k default) lets it see more of the
    # matching meetings, which matters more for good answers than anything else here.
    cap = 16000 if context >= 32768 else 7000
    budget = max(1500, min(cap, context - 2500 - sum(estimate_tokens(t.question + t.answer) for t in history)))
    out.emit("status", message="Searching your meetings…" if folder else "Searching your calls and emails…")
    prepared = prepare(config, question, budget, since=since, until=until, folder=folder, folders=folders,
                       project=project, everything=not folder)

    if not prepared.passages:
        if prepared.meetings_searched == 0:
            message = "There are no meetings to search yet" + (
                " in that time range." if prepared.date_range or since or until else "."
            )
        else:
            message = (f"I couldn't find anything about that in your {prepared.meetings_searched} calls and emails, "
                       "or in your commitments.")
        out.emit("sources", sources=[])
        out.emit("answer", text=message, final_only=True)
        return 0

    meetings_used = len({p.meeting.folder for p in prepared.passages})
    out.emit(
        "status",
        message=f"Reading {len(prepared.passages)} excerpts from {meetings_used} "
        f"source{'s' if meetings_used != 1 else ''}…",
    )

    system = ANSWER_SYSTEM.format(
        me=config.speakers.me_label or "the user",
        them=config.speakers.them_label or "Them",
        today=f"{date.today():%A %Y-%m-%d}",
    )
    prompt = ANSWER_PROMPT.format(question=question, excerpts=format_excerpts(prepared.passages))
    if again:
        prompt = (f"You answered this question before:\n\n{history[-1].answer}\n\n{prompt}\n"
                  f"Answer it again the way {config.speakers.me_label or 'the user'} now asks: {again}")
    answer = _answer(config, out, system, prompt, summarizer)
    if answer is None:
        return 1

    numbers = cited_numbers(answer, len(prepared.passages))
    sources = [source_entry(n, prepared.passages[n - 1]) for n in numbers]
    out.emit("answer", text=answer or "The model returned no answer.")
    out.emit("sources", sources=sources)
    return 0


def _open_model(config: Config, out: _Output):
    """The local model; None after an "error" when there isn't one."""
    from ownscribe.summarization import create_summarizer

    if config.summarization.backend == "local" and not _model_cached(config.summarization.model):
        out.emit("status", message="Downloading the local model (first time only)…")
    try:
        summarizer = create_summarizer(config)
    except ImportError as exc:
        out.emit("error", message=str(exc))
        return None
    if not summarizer.is_available():
        out.emit("error", message="The local model isn't available. Check the summarization settings.")
        return None
    return summarizer


def _answer(config: Config, out: _Output, system: str, prompt: str, summarizer=None) -> str | None:
    """Streams the local model's answer as "token" events; None (after an "error") on failure."""
    owns_summarizer = summarizer is None
    if owns_summarizer:
        summarizer = _open_model(config, out)
        if summarizer is None:
            return None

    first = True

    def on_token(text: str) -> None:
        nonlocal first
        if first:
            out.emit("status", message="Writing the answer…")
            first = False
        out.emit("token", text=text)

    try:
        return _stream_answer(summarizer, system, prompt, on_token).strip()
    except Exception as exc:  # model load or generation failure
        out.emit("error", message=f"The local model failed: {exc}")
        return None
    finally:
        if owns_summarizer:
            summarizer.close()


LIVE_SYSTEM = """You help {me} follow a call that is happening right now, using only the live transcript provided.
The transcript comes from live captions: "{me}" is {me}'s microphone and "{them}" is everyone else on the call. \
Captions can have recognition mistakes; read past them. Lines may end with an English translation in (→ ...).
Answer briefly and directly, in English, in a few sentences or short bullets. Mention the time [m:ss] of the lines \
you rely on. When the transcript doesn't cover the question, say so in one sentence. Don't comment on the \
transcript itself."""

LIVE_PROMPT = """Live transcript so far (oldest first, the end is what was just said):

{transcript}

Question: {question}"""

# Asked by "What did I miss?" in TeamsWatcher.
CATCH_UP_QUESTION = (
    "Catch me up on the last few minutes: what's being discussed, anything decided, "
    "and anything I was asked or need to respond to."
)


# The other buttons on TeamsWatcher's live call page. {value} is the question argument:
# a time for "since", what you were asked for "reply".
LIVE_TASKS = {
    "catchup": CATCH_UP_QUESTION,
    "whole": (
        "Catch me up on this whole call so far: the topics in order, what was decided, what's still "
        "open, and anything I was asked or promised."
    ),
    "since": (
        "Catch me up on what was said since [{value}]: what was discussed, anything decided, and "
        "anything I was asked or need to respond to."
    ),
    "suggest": (
        "Suggest three short, useful questions I could ask right now, based on the last few minutes. "
        "A numbered list, one line each, nothing else."
    ),
    "reply": (
        'I was just asked: "{value}". Suggest a short reply I could give, using only what has been said '
        "in this call. If I'd need to check something first, say what."
    ),
}


def live_question(task: str, value: str = "") -> str:
    """The question for one of the live page's buttons."""
    template = LIVE_TASKS.get(task)
    if template is None:
        raise ValueError(f"Unknown task: {task}")
    return template.format(value=value.strip())


def recent_transcript(text: str, max_chars: int) -> str:
    """The end of *text*, cut at a line boundary, at most *max_chars* long."""
    text = text.strip()
    if len(text) <= max_chars:
        return text
    tail = text[-max_chars:]
    newline = tail.find("\n")
    return ("…\n" + tail[newline + 1 :]) if 0 <= newline < len(tail) - 1 else tail


def ask_live(config: Config, question: str, transcript: str, as_json: bool = False, summarizer=None,
             task: str = "") -> int:
    """Answer *question* from the live transcript of a call in progress, or do one of the live
    page's *task*s (LIVE_TASKS) with *question* as its value. Returns an exit status."""
    out = _Output(as_json)
    question = live_question(task, question) if task else (question.strip() or CATCH_UP_QUESTION)
    if not transcript.strip():
        out.emit("answer", text="Nothing has been captioned yet.", final_only=True)
        return 0
    context = config.summarization.context_size or 8192
    # About 4 characters a token; leave room for the prompt and the answer.
    max_chars = max(4000, (context - 2500) * 3)
    out.emit("status", message="Reading the call so far…")
    me = config.speakers.me_label or "Me"
    them = config.speakers.them_label or "Them"
    system = LIVE_SYSTEM.format(me=me, them=them)
    prompt = LIVE_PROMPT.format(transcript=recent_transcript(transcript, max_chars), question=question)
    answer = _answer(config, out, system, prompt, summarizer)
    if answer is None:
        return 1
    out.emit("answer", text=answer or "The model returned no answer.")
    out.emit("sources", sources=[])
    return 0
