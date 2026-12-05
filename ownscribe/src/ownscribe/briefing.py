"""Before a meeting and at the end of the week.

- brief(): for a meeting you've had before (same title, ignoring dates), what happened last
  time: decisions, questions left open, and action items from the series still open.
  TeamsWatcher shows it when a call starts and on a meeting's page.
- digest(): a week of meetings: how many and how long, who you met, decisions, open
  questions and action items, optionally with highlights written by the local model.
  Saved as Digests/2026-W49.md in the recordings folder.

Both read the meetings index (meetings_index.py); only the highlights use a model.
"""

from __future__ import annotations

from collections import Counter
from dataclasses import asdict
from datetime import date, datetime, timedelta
from pathlib import Path

from ownscribe.meetings_index import MeetingEntry, same_series


def _meeting_ref(e: MeetingEntry) -> dict:
    return {"folder": e.folder, "title": e.title, "started": e.started}


def brief(entries: list[MeetingEntry], title: str, before: str | None = None) -> dict | None:
    """What to know before a meeting called *title*, from earlier ones. None when it's new."""
    series = same_series(entries, title, before)
    if not series:
        return None
    last = series[0]
    open_actions = []
    for e in series[:8]:
        for a in e.actions:
            if not a.get("done"):
                open_actions.append({**a, "meeting": _meeting_ref(e)})
    people = list(dict.fromkeys(p for e in series[:4] for p in e.people))
    return {
        "title": title,
        "times": len(series),
        "last": _meeting_ref(last),
        "decisions": [asdict(d) for d in last.decisions],
        "questions": [asdict(q) for q in last.questions],
        "topics": [c["title"] for c in last.chapters],
        "open_actions": open_actions,
        "people": people,
    }


def brief_markdown(b: dict) -> str:
    when = datetime.fromisoformat(b["last"]["started"]).strftime("%a %-d %b")
    lines = [f"# Before {b['title']}", "", f"Last time: {when}" + (f" · with {', '.join(b['people'][:5])}"
                                                                  if b["people"] else ""), ""]
    for heading, rows in (("Decided last time", [d["text"] for d in b["decisions"]]),
                          ("Still open", [q["text"] for q in b["questions"]]),
                          ("Open action items", [a["text"] + (f" ({a['owner']})" if a.get("owner") else "")
                                                 for a in b["open_actions"]]),
                          ("Talked about", b["topics"])):
        if rows:
            lines += [f"## {heading}", *[f"- {r}" for r in rows], ""]
    return "\n".join(lines).rstrip() + "\n"


# -- The week ---------------------------------------------------------------------


def week_of(value: str | None = None, today: date | None = None) -> date:
    """The Monday of a week: "2026-W49", any date in it ("2026-12-04"), or this week."""
    today = today or date.today()
    if value:
        value = value.strip()
        if "-W" in value.upper():
            year, week = value.upper().split("-W")
            return date.fromisocalendar(int(year), int(week), 1)
        day = date.fromisoformat(value)
    else:
        day = today
    return day - timedelta(days=day.weekday())


def week_label(monday: date) -> str:
    year, week, _ = monday.isocalendar()
    return f"{year}-W{week:02d}"


def digest(entries: list[MeetingEntry], monday: date) -> dict:
    """A week of meetings, from *monday*."""
    start = datetime.combine(monday, datetime.min.time())
    end = start + timedelta(days=7)
    week = sorted((e for e in entries if start <= e.started_at < end), key=lambda e: e.started)
    people: Counter = Counter(p for e in week for p in e.people)
    actions = [{**a, "meeting": _meeting_ref(e)} for e in week for a in e.actions]
    return {
        "week": week_label(monday),
        "from": monday.isoformat(),
        "to": (monday + timedelta(days=6)).isoformat(),
        "meetings": [{**_meeting_ref(e), "duration": e.duration, "kind": e.kind,
                      "topics": [c["title"] for c in e.chapters]} for e in week],
        "hours": round(sum(e.duration for e in week) / 3600, 1),
        "people": [{"name": n, "meetings": c} for n, c in people.most_common(10)],
        "decisions": [{**asdict(d), "meeting": _meeting_ref(e)} for e in week for d in e.decisions],
        "questions": [{**asdict(q), "meeting": _meeting_ref(e)} for e in week for q in e.questions],
        "actions_open": [a for a in actions if not a.get("done")],
        "actions_done": [a for a in actions if a.get("done")],
        "highlights": "",
    }


def digest_markdown(d: dict) -> str:
    first = date.fromisoformat(d["from"]).strftime("%-d %b")
    last = date.fromisoformat(d["to"]).strftime("%-d %b %Y")
    count = len(d["meetings"])
    lines = [f"# Week {d['week'][-2:]}: {first} – {last}", "",
             f"{count} meeting{'s' if count != 1 else ''}, {d['hours']:g} hours."
             + (" Most time with " + ", ".join(p["name"] for p in d["people"][:3]) + "." if d["people"] else ""), ""]
    if d.get("highlights"):
        lines += ["## Highlights", d["highlights"].strip(), ""]

    def by_meeting(rows: list[dict], text) -> list[str]:
        return [f"- {text(r)} — *{r['meeting']['title']}*" for r in rows]

    sections = (
        ("Decisions", by_meeting(d["decisions"], lambda r: r["text"])),
        ("Still open", by_meeting(d["questions"], lambda r: r["text"])),
        ("Open action items", by_meeting(d["actions_open"], lambda r: r["text"] + (
            f" ({r['owner']}" + (f", {r['due']}" if r.get("due") else "") + ")" if r.get("owner") else ""))),
        ("Done", by_meeting(d["actions_done"], lambda r: r["text"])),
    )
    for heading, rows in sections:
        if rows:
            lines += [f"## {heading}", *rows, ""]
    if d["meetings"]:
        lines.append("## Meetings")
        for m in d["meetings"]:
            when = datetime.fromisoformat(m["started"]).strftime("%a %H:%M")
            topics = f": {', '.join(m['topics'][:4])}" if m["topics"] else ""
            lines.append(f"- {when} · {m['title']}{topics}")
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


HIGHLIGHTS_SYSTEM = "You write short, factual weekly summaries of someone's work meetings. You never invent anything."
HIGHLIGHTS_PROMPT = """Write the 3 to 5 most important highlights of this week of meetings, as short bullet points
("- "). Lead with decisions and anything that changed. Use only what's below.

{facts}"""


def write_highlights(summarizer, d: dict) -> str:
    """Highlights for digest *d* from the local model, from its decisions, topics and open items."""
    facts = digest_markdown({**d, "highlights": ""})
    budget = summarizer._input_budget(HIGHLIGHTS_SYSTEM, HIGHLIGHTS_PROMPT)
    from ownscribe.summarization.chunking import truncate_to_tokens
    from ownscribe.summarization.prompts import clean_response

    facts = truncate_to_tokens(facts, budget, summarizer.count_tokens)
    reply = summarizer.chat(HIGHLIGHTS_SYSTEM, HIGHLIGHTS_PROMPT.format(facts=facts))
    lines = [line.strip() for line in clean_response(reply or "").splitlines() if line.strip().startswith(("-", "*"))]
    return "\n".join("- " + line.lstrip("-* ").strip() for line in lines[:5])


def digest_path(output_dir: Path, week: str) -> Path:
    return Path(output_dir) / "Digests" / f"{week}.md"
