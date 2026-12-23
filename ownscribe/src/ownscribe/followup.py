"""Follow-up email drafts: what you'd send the others after a meeting, written by the local model.

Each recording folder can hold Follow-up.md:

    Subject: Spec handoff: decisions and next steps

    Hi Sarah and Dev, thanks for today. ...

TeamsWatcher shows it in the meeting's Follow-up Email tab, copies it, or opens it as a new
email. Nothing is ever sent by itself.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path

from ownscribe.files import write_text

FOLLOWUP_FILE = "Follow-up.md"
STYLES = ("", "shorter", "formal", "friendly", "detailed")


@dataclass
class FollowUp:
    subject: str
    body: str

    def to_markdown(self) -> str:
        return f"Subject: {self.subject}\n\n{self.body.strip()}\n"


def parse_followup(text: str, default_subject: str = "") -> FollowUp | None:
    """Splits a model reply (or Follow-up.md) into subject and body. None when it's empty."""
    from ownscribe.summarization.prompts import clean_response

    text = clean_response(text or "").strip()
    # Some models wrap the whole thing in a code fence.
    text = re.sub(r"^```[a-z]*\n|\n```$", "", text).strip()
    if not text:
        return None
    subject = default_subject
    match = re.match(r"^\**subject\**\s*:\s*(.+?)\s*(?:\n|$)", text, re.IGNORECASE)
    if match:
        subject = match.group(1).strip().strip("*").strip()
        text = text[match.end():].strip()
    if not text:
        return None
    return FollowUp(subject=subject or "Follow-up", body=text)


def read_followup(folder: Path) -> FollowUp | None:
    try:
        return parse_followup((Path(folder) / FOLLOWUP_FILE).read_text())
    except OSError:
        return None


def write_followup(folder: Path, followup: FollowUp) -> Path:
    path = Path(folder) / FOLLOWUP_FILE
    write_text(path, followup.to_markdown())
    return path


def notes_for_followup(summary: str | None, actions: list | None = None, transcript: str = "",
                       chapters: list | None = None, detailed: bool = False) -> str:
    """What the model writes the email from: the summary and action items, else the transcript.
    *detailed* adds the chapters and the transcript too (cut to fit), for the specifics."""
    parts: list[str] = []
    if summary and summary.strip():
        parts.append(re.sub(r"^# Meeting Summary\s*", "", summary.strip()))
    if actions:
        lines = []
        for item in actions:
            who = f"{item.owner}: " if getattr(item, "owner", None) else ""
            when = f" (by {item.due})" if getattr(item, "due", None) else ""
            lines.append(f"- {who}{item.text}{when}")
        parts.append("Action items:\n" + "\n".join(lines))
    if detailed and chapters:
        lines = [f"- {c.title}" + (f": {c.gist}" if getattr(c, "gist", None) else "") for c in chapters]
        parts.append("Topics, in order:\n" + "\n".join(lines))
    if (detailed or not parts) and transcript.strip():
        parts.append("Transcript:\n" + transcript.strip())
    return "\n\n".join(parts)


def compact_transcript(markdown: str) -> str:
    """The transcript as "Name: what they said" lines, without times and headers, so more of a
    long call fits in the model's window."""
    out: list[str] = []
    speaker = ""
    for raw in markdown.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or line.startswith(("**Duration", "**Language", ">")):
            continue
        m = re.match(r"^\*\*(.+?)\*\*\s*(\[[\d:]+\])?\s*$", line)
        if m:
            speaker = m.group(1)
            continue
        text = re.sub(r"^\[[\d:]+\]\s*", "", line)
        if out and out[-1].startswith(f"{speaker}: "):
            out[-1] += " " + text
        else:
            out.append(f"{speaker}: {text}" if speaker else text)
    return "\n".join(out)


def draft_followup(
    summarizer,
    *,
    notes: str,
    title: str,
    me: str,
    people: list[str],
    style: str = "",
) -> FollowUp | None:
    """A follow-up email from *me* to *people*, or None when there's nothing to write from."""
    from ownscribe.summarization.chunking import truncate_to_tokens
    from ownscribe.summarization.prompts import (
        FOLLOWUP_DETAILED_PROMPT,
        FOLLOWUP_DETAILED_SYSTEM,
        FOLLOWUP_PROMPT,
        FOLLOWUP_STYLES,
        FOLLOWUP_SYSTEM,
    )

    if not notes.strip():
        return None
    detailed = style == "detailed"
    system = (FOLLOWUP_DETAILED_SYSTEM if detailed else FOLLOWUP_SYSTEM).format(me=me)
    if hasattr(summarizer, "_with_vocabulary"):
        system = summarizer._with_vocabulary(system)
    others = [p for p in people if p and p != me]
    template = (FOLLOWUP_DETAILED_PROMPT if detailed else FOLLOWUP_PROMPT).format(
        me=me,
        title=title or "Meeting",
        people=", ".join(others) if others else "the other attendees (names unknown)",
        style=FOLLOWUP_STYLES.get(style, FOLLOWUP_STYLES[""]) + "\n",
        notes="{notes}",
    )
    budget = summarizer._input_budget(system, template.replace("{notes}", ""))
    text = truncate_to_tokens(notes, budget, summarizer.count_tokens)
    reply = summarizer.chat(system, template.replace("{notes}", text))
    return parse_followup(reply, default_subject=title)


def people_in(record: dict | None, me: str, them: str = "Them") -> list[str]:
    """Named people from a speakers.json record (not "Speaker 2" or "Them"), plus *me* first."""
    names = [me] if me else []
    for speaker in (record or {}).get("speakers", []):
        label = str(speaker.get("label", ""))
        if speaker.get("named") and label and label != them and label not in names:
            names.append(label)
    return names
