"""A weekly status email for one project, drafted from that week's meetings.

`ownscribe update --project NAME --days 7 --json` gathers what each of the project's recent
meetings decided, left open and assigned (from the summaries and action items) and has the
local model write an update you could send the client. Output is the same JSON lines as Ask.
"""

from __future__ import annotations

import re
from datetime import date, datetime, timedelta
from pathlib import Path

from ownscribe.config import Config
from ownscribe.meeting_qa import _answer, _Output

UPDATE_SYSTEM = """You write short project status emails for {me}, from notes of the week's meetings.
Rules:
- Start with "Subject: " and a subject line, then a blank line, then the email.
- Use exactly these sections, as bold headings, with short bullets: {sections}. No other sections.
- Use only the notes. Don't invent dates, owners or numbers. Refer to people by name, never "Speaker 2".
- Write for the client: professional and plain, no internal chatter, no meeting timestamps.
- End with a one-line sign-off without a name. Today is {today}.{status_rule}"""

UPDATE_PROMPT = """Project: {project}{status_line}
Meetings from {start} to {end}:

{notes}
{extra}
Write the status email."""


def extra_notes(config: Config, project: str, days: int = 7, today: date | None = None) -> str:
    """The plan (set by hand) and the week's commitments from emails and typed items, as notes."""
    from ownscribe.commitments import all_commitments
    from ownscribe.plans import load, plan_notes

    today = today or date.today()
    since = (today - timedelta(days=days)).isoformat()
    lines = plan_notes(load(config.output.resolved_dir, project), today)
    try:
        rows = all_commitments(config.output.resolved_dir, config.speakers.me_label)
    except Exception:  # the update still works from the meetings alone
        rows = []
    for row in rows:
        if (row.get("project") or "") != project:
            continue
        # A meeting's open items are in its notes already; one closed this week shows what was done.
        if row["source"] == "meeting" and not (row.get("done") and (row.get("done_at") or "") >= since):
            continue
        if row.get("done") and (row.get("done_at") or (row.get("started") or ""))[:10] < since:
            continue
        who = row.get("owner") or "someone"
        due = row.get("due_date") or row.get("due")
        state = "Done" if row.get("done") else f"To do ({who}{', by ' + due if due else ''})"
        origin = {"email": f"email “{row.get('meeting')}”", "meeting": f"meeting “{row.get('meeting')}”"}.get(
            row["source"], "noted by hand")
        note = f" (what was done: {row['done_note'].strip()})" if row.get("done") and row.get("done_note") else ""
        lines.append(f"- {state}: {row['text']}{note} [{origin}]")
    if not lines:
        return ""
    heading = "Also this week (plan, commitments and what was done, set by hand or from emails):"
    return f"\n{heading}\n" + "\n".join(lines) + "\n"


def week_notes(config: Config, project: str, days: int = 7, today: date | None = None) -> tuple[str, list[dict]]:
    """Notes from the project's meetings in the last *days* days, and the meetings used."""
    from ownscribe.meetings_index import build_index, summary_section
    from ownscribe.output.naming import find_summary

    today = today or date.today()
    since = today - timedelta(days=days)
    entries = build_index(config.output.resolved_dir, config.speakers.me_label, config.speakers.them_label)
    chosen = [e for e in entries if e.project == project
              and since <= datetime.fromisoformat(e.started).date() <= today]
    chosen.sort(key=lambda e: e.started)
    blocks: list[str] = []
    used: list[dict] = []
    for e in chosen:
        summary_path = find_summary(Path(e.folder), ("md",))
        summary = summary_path.read_text(errors="replace") if summary_path else ""
        gist = summary_section(summary, ("summary", "overview"))
        points = summary_section(summary, ("key points", "highlights", "discussion"))
        lines = [f"## {datetime.fromisoformat(e.started):%a %b %d} · {e.title}"]
        if gist:
            lines.append(" ".join(gist)[:700])
        lines += [f"- {p}" for p in points[:6]]
        lines += [f"- Decided: {d.text}" for d in e.decisions[:6] if not _NOTHING.match(d.text)]
        lines += [f"- Open question: {q.text}" for q in e.questions[:4] if not _NOTHING.match(q.text)]
        for a in e.actions:
            if a.get("done"):
                continue
            who = a.get("owner") or "someone"
            due = a.get("due_date") or a.get("due")
            lines.append(f"- To do ({who}{', by ' + due if due else ''}): {a.get('text', '')}")
        blocks.append("\n".join(lines))
        used.append({"title": e.title, "date": e.started[:10], "folder": e.folder})
    return "\n\n".join(blocks), used


def draft_update(config: Config, project: str, days: int = 7, as_json: bool = False, summarizer=None,
                 status: str | None = None) -> int:
    out = _Output(as_json)
    out.emit("status", message="Reading this week's meetings…")
    notes, used = week_notes(config, project, days)
    extra = extra_notes(config, project, days)
    if status is None:
        from ownscribe.plans import load_status

        status = load_status(project)
    if not used and not extra:
        out.emit("sources", sources=[])
        out.emit("answer", text=f"No meetings in {project} in the last {days} days.", final_only=True)
        return 0
    today = date.today()
    out.emit("status", message=f"Writing from {len(used)} meeting{'s' if len(used) != 1 else ''}…")
    from ownscribe.draft import _with_vocabulary

    sections = ["What happened this week"]
    if "- Decided:" in notes:
        sections.append("Decisions")
    if "- To do (" in notes:
        sections.append("Next steps (who and by when)")
    if "- Open question:" in notes:
        sections.append("Open questions")
    if "Milestone (" in extra:
        sections.append("Milestones")
    if "- Open risk" in extra or "- Open issue" in extra:
        sections.append("Risks and issues")
    status_rule = (f"\n- The project's status is \"{status}\". The project lead set it; state it as is in the "
                   "first line of the email and never change or soften it.") if status else ""
    system = _with_vocabulary(config, UPDATE_SYSTEM.format(me=config.speakers.me_label, today=f"{today:%A %Y-%m-%d}",
                                                           sections=", ".join(sections), status_rule=status_rule))
    prompt = UPDATE_PROMPT.format(project=project, start=f"{today - timedelta(days=days):%b %d}",
                                  end=f"{today:%b %d}", notes=notes[:14000] or "(no meetings)",
                                  status_line=f"\nStatus (set by the project lead): {status}" if status else "",
                                  extra=extra[:5000])
    answer = _answer(config, out, system, prompt, summarizer)
    if answer is None:
        return 1
    out.emit("answer", text=drop_empty_sections(answer))
    out.emit("sources", sources=[{"ref": i, "title": u["title"], "date": u["date"], "time": "", "at": "",
                                  "kind": "summary", "folder": u["folder"], "notes": u["folder"]}
                                 for i, u in enumerate(used, 1)])
    return 0


_NOTHING = re.compile(r"^\W*(no|none|nothing|n/a)\b", re.IGNORECASE)


def drop_empty_sections(text: str) -> str:
    """Takes out sections whose only bullets say there's nothing ("No decisions were made")."""
    lines = text.splitlines()
    out: list[str] = []
    i = 0
    while i < len(lines):
        line = lines[i]
        is_bullet = line.lstrip().startswith(("*   ", "* ", "- ", "• "))
        if line.strip() and not is_bullet:
            j = i + 1
            while j < len(lines) and not lines[j].strip():
                j += 1  # "**Decisions**", blank line, bullets
            bullets = []
            while j < len(lines) and lines[j].lstrip().startswith(("*   ", "* ", "- ", "• ")):
                bullets.append(lines[j])
                j += 1
            if bullets and all(_NOTHING.match(b.lstrip(" *-•\t")) for b in bullets):
                i = j
                while i < len(lines) and not lines[i].strip() and out and not out[-1].strip():
                    i += 1  # no doubled blank line where the section was
                continue
        out.append(line)
        i += 1
    return "\n".join(out)
