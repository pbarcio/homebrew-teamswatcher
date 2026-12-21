"""Before a call: one page on the people you're about to meet.

From the calendar event's title and invitees: what you owe them, what they owe you, their
emails since last time, the questions still open, and what was decided last time. Plain
matching on names, the meeting's series and its project, with no model, so it's instant.
"""

from __future__ import annotations

from datetime import date, datetime, timedelta
from pathlib import Path

from ownscribe.meetings_index import MeetingEntry, same_series

LIMIT = 8


def _key(name: str) -> str:
    from ownscribe.speakers.library import _name_key

    return _name_key(name)


def _is(name: str | None, people: list[str]) -> bool:
    """Whether *name* ("Dana", "Dana Cole", "Cole, Dana") is one of *people* (keys)."""
    from ownscribe.speakers.library import _same_person

    key = _key(name or "")
    return bool(key) and any(key == p or _same_person(key, p) for p in people)


def _set_aside(row: dict, today: str, fresh_start: str | None) -> bool:
    """Snoozed, or from before the fresh-start date and never touched: out of the lists."""
    if (row.get("snoozed_until") or "") > today:
        return True
    if fresh_start and row["source"] != "typed" and not row.get("kept"):
        return (row.get("started") or "")[:10] < fresh_start and (row.get("touched") or "") < fresh_start
    return False


def prep(entries: list[MeetingEntry], output_dir: Path, me: str, title: str, attendees: list[str] | None = None,
         before: str | None = None, fresh_start: str | None = None, today: date | None = None) -> dict | None:
    """What to know before *title* with *attendees*. None when there's nothing."""
    from ownscribe.briefing import _meeting_ref
    from ownscribe.commitments import MINE, THEIRS, all_commitments
    from ownscribe.emails import all_emails
    from ownscribe.meeting_qa import _local_time, tokenize
    from ownscribe.projects import load_rules, match_rules

    now = (today or date.today()).isoformat()
    series = same_series(entries, title, before)
    folders = {e.folder for e in series}
    names = [a for a in (attendees or []) if a.strip()] or list(
        dict.fromkeys(p for e in series[:3] for p in e.people))
    people = [k for k in map(_key, names) if k and k != _key(me)]
    project = (series[0].project if series else "") or match_rules(title, load_rules())
    projects = {e.folder: e.project for e in entries}
    first_names = {p.split()[0] for p in people if len(p.split()[0]) > 2}

    owe, owed = [], []
    for row in all_commitments(output_dir, me, open_only=True, projects=projects):
        if _set_aside(row, now, fresh_start):
            continue
        in_series = row["folder"] in folders
        in_project = bool(project) and row["project"] == project
        if row["direction"] == THEIRS:
            if _is(row.get("owner"), people) or (in_series and not people):
                owed.append((not in_series, not in_project, row))
        else:
            named = bool(first_names & set(row["text"].lower().replace("'s", "").replace(",", " ").split()))
            from_them = row["source"] == "email" and _is(row.get("sender"), people)
            if in_series or named or from_them or (in_project and row["direction"] == MINE):
                owe.append((not (named or from_them), not in_series, row))

    def tidy(rows: list) -> list[dict]:
        rows.sort(key=lambda r: (r[0], r[1], r[2].get("due_date") or "9999", r[2].get("started") or ""))
        return [{"id": r["id"], "folder": r["folder"], "text": r["text"], "owner": r.get("owner"),
                 "due_date": r.get("due_date"), "at": r.get("at"), "source": r["source"],
                 "from": r.get("meeting") or "", "started": (r.get("started") or "")[:16]} for _, _, r in rows]

    last = series[0] if series else None
    since = last.started_at if last else datetime.fromisoformat(now) - timedelta(days=14)
    emails = []
    for folder, info in all_emails(output_dir):
        sent = _local_time(info.get("sent"))
        if sent is None or sent < since:
            continue
        theirs = _is(info.get("from"), people) or any(_is(n, people) for n in info.get("to") or [])
        if theirs or (project and info.get("project") == project):
            emails.append({"folder": str(folder), "subject": info.get("subject") or "Email",
                           "from": info.get("from") or "", "sent": sent.isoformat(timespec="minutes"),
                           "preview": " ".join((info.get("preview") or "").split())[:160]})

    questions, seen = [], []
    for e in series[:3]:
        for q in e.questions:
            words = set(tokenize(q.text))
            if any(words and len(words & s) >= 0.6 * min(len(words), len(s) or 1) for s in seen):
                continue
            seen.append(words)
            questions.append({"text": q.text, "at": q.at, "meeting": _meeting_ref(e)})

    owe, owed = tidy(owe), tidy(owed)
    if not (owe or owed or emails or questions or last):
        return None
    return {
        "title": title, "project": project, "people": names[:12], "times": len(series),
        "last": _meeting_ref(last) if last else None,
        "decisions": [{"text": d.text, "at": d.at} for d in last.decisions] if last else [],
        "topics": [c["title"] for c in last.chapters] if last else [],
        "you_owe": owe[:LIMIT], "you_owe_count": len(owe), "they_owe": owed[:LIMIT], "they_owe_count": len(owed),
        "emails": emails[:LIMIT], "emails_count": len(emails), "questions": questions[:LIMIT],
    }


def prep_markdown(p: dict) -> str:
    lines = [f"# Before {p['title']}", ""]
    if p["people"]:
        lines += ["With " + ", ".join(p["people"]), ""]
    for heading, rows in (
        ("You owe", [i["text"] + (f" (due {i['due_date']})" if i["due_date"] else "") for i in p["you_owe"]]),
        ("They owe you", [f"{i['owner']}: {i['text']}" for i in p["they_owe"]]),
        ("Emails since last time", [f"{e['from']}: {e['subject']}" for e in p["emails"]]),
        ("Still open", [q["text"] for q in p["questions"]]),
        ("Decided last time", [d["text"] for d in p["decisions"]]),
    ):
        if rows:
            lines += [f"## {heading}", *[f"- {r}" for r in rows], ""]
    return "\n".join(lines).rstrip() + "\n"
