"""Drafting text from your meetings: a reply to a message, or a rewrite of your own text.

TeamsWatcher's ⌃⇧W panel runs `ownscribe draft --json --mode reply --text-file F`. For a reply,
the passages of your recent meetings that best match the message are given to the local model,
which drafts an answer from what was actually said and agreed; the meetings used come back as
sources. The other modes (rewrite, shorten, fix) only touch the text itself.

Output with --json is the same JSON lines as `ownscribe ask`: status, token, answer, sources, error.
"""

from __future__ import annotations

from datetime import date, timedelta

from ownscribe.config import Config
from ownscribe.meeting_qa import (
    _answer,
    _Output,
    discover_meetings,
    format_excerpts,
    order_for_prompt,
    rank_passages,
    select_passages,
    source_entry,
)
from ownscribe.meeting_qa import (
    build_passages as _build_passages,
)

MODES = ("reply", "rewrite", "shorten", "fix", "polish")

# Long email threads: the newest message is at the top in Outlook, so keep the start.
MAX_TEXT_CHARS = 6000

REPLY_SYSTEM = """You draft replies for {me}, using what was said in {me}'s own work meetings.
In the meeting excerpts, "{me}" is the person you write for; "{them}" means the other people on the call.
Each excerpt starts with its number in brackets, then the meeting's date, time and title.

Rules:
- Write only the reply itself, ready to paste: no subject line, no "Here is a draft", no notes after it.
- Answer what the message asks, using what the excerpts say was agreed, decided or promised. Prefer the \
most recent meeting when they disagree.
- When the excerpts don't settle something, don't invent it: say {me} will check and follow up.
- Don't put excerpt numbers, meeting titles or timestamps in the reply.
- Match the message's language and tone. Keep it short: a greeting, a few sentences, a sign-off without a name.
Today is {today}."""

REPLY_PROMPT = """The message to reply to:

\"\"\"
{text}
\"\"\"
{note}
Meeting excerpts:

{excerpts}

Write the reply."""

REPLY_NO_MEETINGS_PROMPT = """The message to reply to:

\"\"\"
{text}
\"\"\"
{note}
No meeting covers this. Write a short, polite reply that answers what you can from the message alone \
and says {me} will check the rest and follow up."""

EDIT_SYSTEM = """You edit text for {me}. Return only the edited text, ready to paste: no preamble, no quotes \
around it, no notes after it. Keep the language, meaning, names, numbers and dates of the original."""

EDIT_TASKS = {
    "rewrite": "Rewrite this so it reads clearly and professionally, keeping about the same length.",
    "shorten": "Shorten this to about half its length, keeping every request, date and decision.",
    "fix": "Fix spelling, grammar and punctuation only. Change nothing else.",
    "polish": "This was dictated. Turn it into clean written text: drop filler words (um, uh, like, you know), "
              "false starts and repeated words, fix punctuation and capitals, and split it into sentences and "
              "paragraphs. Keep the speaker's words, meaning and tone; don't add anything.",
}

EDIT_PROMPT = """{task}{note}

\"\"\"
{text}
\"\"\""""


def _note_line(note: str, me: str) -> str:
    note = note.strip()
    return f"\nWhat {me} wants to say: {note}\n" if note else ""


def reply_passages(config: Config, text: str, token_budget: int, days: int = 180, today: date | None = None):
    """The passages of the last *days* days of meetings that best match *text*, in prompt order."""
    meetings = discover_meetings(config.output.resolved_dir)
    since = (today or date.today()) - timedelta(days=days)
    meetings = [m for m in meetings if m.started.date() >= since]
    passages = [p for doc in meetings for p in _build_passages(doc)]
    chosen = select_passages(rank_passages(text, passages), token_budget, max_passages=10, max_per_meeting=3)
    # Weak matches (a word or two in common) mislead more than they help.
    if chosen:
        best = chosen[0].score
        chosen = [p for p in chosen if p.score >= best * 0.35]
    return order_for_prompt(chosen)


def meeting_sources(passages) -> list[dict]:
    """One source per meeting used (its first passage), newest meeting first, numbered from 1."""
    seen: dict = {}
    for p in passages:
        seen.setdefault(p.meeting.folder, p)
    firsts = sorted(seen.values(), key=lambda p: p.meeting.started, reverse=True)
    return [source_entry(i, p) for i, p in enumerate(firsts, 1)]


def draft(config: Config, text: str, mode: str = "reply", note: str = "", as_json: bool = False,
          summarizer=None) -> int:
    """Drafts a reply to *text* from your meetings, or rewrites it. Returns an exit status."""
    out = _Output(as_json)
    text = text.strip()
    if not text:
        out.emit("error", message="Select some text first.")
        return 2
    if mode not in MODES:
        out.emit("error", message=f"Unknown mode: {mode}")
        return 2
    text = text[:MAX_TEXT_CHARS]
    me = config.speakers.me_label or "the user"
    them = config.speakers.them_label or "Them"

    if mode != "reply":
        system = _with_vocabulary(config, EDIT_SYSTEM.format(me=me))
        prompt = EDIT_PROMPT.format(task=EDIT_TASKS[mode], note=_note_line(note, me), text=text)
        out.emit("status", message="Writing…")
        answer = _answer(config, out, system, prompt, summarizer)
        if answer is None:
            return 1
        out.emit("answer", text=_unquote(answer))
        out.emit("sources", sources=[])
        return 0

    context = config.summarization.context_size or 8192
    budget = max(1500, min(6000, context - 3500))
    out.emit("status", message="Looking through your meetings…")
    passages = reply_passages(config, text, budget)
    system = _with_vocabulary(config, REPLY_SYSTEM.format(me=me, them=them, today=f"{date.today():%A %Y-%m-%d}"))
    note_line = _note_line(note, me)
    if passages:
        count = len({p.meeting.folder for p in passages})
        out.emit("status", message=f"Drafting from {count} meeting{'s' if count != 1 else ''}…")
        prompt = REPLY_PROMPT.format(text=text, note=note_line, excerpts=format_excerpts(passages))
    else:
        out.emit("status", message="No meeting covers this. Drafting from the message alone…")
        prompt = REPLY_NO_MEETINGS_PROMPT.format(text=text, note=note_line, me=me)
    answer = _answer(config, out, system, prompt, summarizer)
    if answer is None:
        return 1
    out.emit("answer", text=_unquote(answer))
    out.emit("sources", sources=meeting_sources(passages))
    return 0


def _unquote(text: str) -> str:
    """Drops quotes a model sometimes wraps the whole text in."""
    t = text.strip()
    for q in ('"""', '"', "“"):
        end = "”" if q == "“" else q
        if t.startswith(q) and t.endswith(end) and len(t) > len(q) + len(end):
            return t[len(q):-len(end)].strip()
    return t


def _with_vocabulary(config: Config, system: str) -> str:
    """Adds the "Spell these correctly" words, so names come out right."""
    from ownscribe.summarization import vocabulary_terms

    terms = vocabulary_terms(config)
    if not terms:
        return system
    return f"{system}\nSpell these names and terms exactly like this: {', '.join(terms[:80])}."
