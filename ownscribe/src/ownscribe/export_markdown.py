"""Markdown export: one plain file per project, for Obsidian, a wiki, or a backup you can read.

    <dest>/
        Northwind.md     <- status, note, milestones, commitments, risks, people, decisions,
        Contoso.md          open questions, meetings, links and snippets
        No project.md    <- commitments and meetings not in a project
        Index.md         <- a line per project

Everything comes from what's already on the Mac. The files are written again on each export, so
edit the app, not the files. Nothing is sent anywhere.
"""

from __future__ import annotations

import os
import re
from datetime import date, datetime
from pathlib import Path

from ownscribe.files import write_text

NO_PROJECT = "No project"


def safe_name(project: str) -> str:
    name = re.sub(r"\s+", " ", re.sub(r'[\\/:*?"<>|]+', " ", project)).strip().strip(".")
    return name or NO_PROJECT


def _day(value: str | None) -> str:
    if not value:
        return ""
    try:
        return datetime.fromisoformat(value[:16]).strftime("%a %b %d, %Y")
    except ValueError:
        return value[:10]


def _commitment_line(row: dict) -> str:
    box = "x" if row.get("done") else " "
    parts = [row["text"].strip()]
    meta = []
    if row.get("owner"):
        meta.append(row["owner"])
    due = row.get("due_date") or row.get("due")
    if due:
        meta.append(f"due {due}")
    if row["source"] == "email":
        meta.append(f"email “{row.get('meeting') or ''}”" + (f" from {row['sender']}" if row.get("sender") else ""))
    elif row["source"] == "typed":
        meta.append("added by you" + (f" {row['created']}" if row.get("created") else ""))
    elif row.get("meeting"):
        meta.append(f"{row['meeting']}" + (f", {_day(row.get('started'))}" if row.get("started") else ""))
    if meta:
        parts.append("(" + " · ".join(meta) + ")")
    line = f"- [{box}] " + " ".join(parts)
    if row.get("done") and (row.get("done_note") or row.get("done_at")):
        when = f"done {row['done_at']}" if row.get("done_at") else "done"
        line += f"\n  - {when}" + (f": {row['done_note'].strip()}" if row.get("done_note") else "")
    return line


def _link(path: str, dest: Path) -> str:
    """A relative link to a meeting folder, so it opens from wherever the export is kept."""
    try:
        rel = os.path.relpath(path, dest)
    except ValueError:
        rel = path
    return rel.replace(" ", "%20")


def project_markdown(project: str, *, meetings: list, commitments: list[dict], plan: dict, status: str,
                     dest: Path, today: date) -> str:
    title = project or NO_PROJECT
    out = [f"# {title}", "", f"_Exported from TeamsWatcher on {today:%a %b %d, %Y}. "
           "This file is written again on each export._", ""]
    if status:
        out += [f"**Status:** {status} (set by you)", ""]
    if plan.get("note"):
        out += ["## Context", "", plan["note"].strip(), ""]

    milestones = sorted(plan.get("milestones", []), key=lambda m: m.get("date") or "9999")
    if milestones:
        out += ["## Milestones", ""]
        for m in milestones:
            when = m.get("date") or "no date"
            late = not m.get("done") and (m.get("date") or "9999") < today.isoformat()
            out.append(f"- [{'x' if m.get('done') else ' '}] {when}: {m.get('title', '')}"
                       + (" (past its date)" if late else ""))
        out.append("")

    open_rows = [r for r in commitments if not r.get("done")]
    for heading, wanted in (("I owe", "mine"), ("Waiting on", "theirs"), ("Nobody named yet", "nobody")):
        rows = [r for r in open_rows if r.get("direction") == wanted]
        if rows:
            rows.sort(key=lambda r: (r.get("due_date") or "9999", r.get("started") or ""))
            out += [f"## {heading}", ""] + [_commitment_line(r) for r in rows] + [""]
    done = [r for r in commitments if r.get("done")]
    if done:
        out += ["## Done", ""] + [_commitment_line(r) for r in done[:50]] + [""]

    risks = plan.get("risks", [])
    if risks:
        out += ["## Risks and issues", ""]
        for r in sorted(risks, key=lambda r: r.get("status", "open") != "open"):
            sev = f", {r['severity']}" if r.get("severity") else ""
            state = "" if r.get("status", "open") == "open" else " (closed)"
            src = f" (from {r['source']})" if r.get("source") else ""
            out.append(f"- **{r.get('kind', 'risk').capitalize()}{sev}:** {r.get('text', '')}{state}{src}")
        out.append("")

    people = plan.get("people", [])
    if people:
        out += ["## People", ""]
        out += [f"- {p.get('name', '')}" + (f": {p['role']}" if p.get("role") else "") for p in people]
        out.append("")

    scope = {c.get("decision"): c for c in plan.get("scope_changes", [])}
    decisions = [(e, d) for e in meetings for d in e.decisions]
    if decisions:
        out += ["## Decisions", ""]
        for e, d in decisions:
            line = f"- {d.text} ({e.title}, {_day(e.started)})"
            change = scope.get(d.text)
            if change:
                line += " **Scope change**"
                if change.get("before") and change.get("after"):
                    line += f": {change['before']} → {change['after']}"
            out.append(line)
        out.append("")
    questions = [(e, q) for e in meetings[:20] for q in e.questions]
    if questions:
        out += ["## Open questions from recent calls", ""]
        out += [f"- {q.text} ({e.title}, {_day(e.started)})" for e, q in questions] + [""]

    if meetings:
        out += ["## Meetings", ""]
        out += [f"- [{_day(e.started)} · {e.title}]({_link(e.folder, dest)})" for e in meetings] + [""]

    links = plan.get("links", [])
    if links:
        out += ["## Links", ""] + [f"- [{link.get('title') or link['url']}]({link['url']})"
                                   for link in links if link.get("url")]
        out.append("")
    snippets = plan.get("snippets", [])
    if snippets:
        out += ["## Snippets", ""]
        for s in snippets:
            out += [f"**{s.get('title') or 'Snippet'}**", "", "```", s.get("text", ""), "```", ""]
    return "\n".join(out).rstrip() + "\n"


def export_markdown(output_dir: Path, dest: Path, me: str = "Me", them: str = "Them",
                    only: str | None = None, today: date | None = None, cache: Path | None = None,
                    status_of=None) -> list[Path]:
    """Writes the project files into *dest* and returns their paths."""
    from ownscribe.commitments import all_commitments
    from ownscribe.meetings_index import build_index
    from ownscribe.plans import load, load_all, load_status

    today = today or date.today()
    status_of = status_of or load_status
    output_dir, dest = Path(output_dir), Path(dest)
    entries = build_index(output_dir, me, them, cache=cache)
    projects_by_folder = {e.folder: e.project for e in entries}
    rows = all_commitments(output_dir, me, projects=projects_by_folder)
    names = {e.project or "" for e in entries} | {r.get("project") or "" for r in rows} | set(load_all(output_dir))
    if only is not None:
        names = {only}
    dest.mkdir(parents=True, exist_ok=True)
    written: list[Path] = []
    index = ["# Projects", "", f"_Exported from TeamsWatcher on {today:%a %b %d, %Y}._", ""]
    for name in sorted(names, key=lambda n: (n == "", n.lower())):
        meetings = [e for e in entries if (e.project or "") == name]
        commitments = [r for r in rows if (r.get("project") or "") == name]
        plan = load(output_dir, name) if name else {}
        if not (meetings or commitments or any(plan.get(k) for k in plan)):
            continue
        text = project_markdown(name, meetings=meetings, commitments=commitments, plan=plan,
                                status=status_of(name) if name else "", dest=dest, today=today)
        path = dest / f"{safe_name(name)}.md"
        write_text(path, text)
        written.append(path)
        owe = sum(1 for r in commitments if not r.get("done") and r.get("direction") == "mine")
        wait = sum(1 for r in commitments if not r.get("done") and r.get("direction") == "theirs")
        index.append(f"- [{name or NO_PROJECT}]({path.name.replace(' ', '%20')}): {owe} you owe, "
                     f"{wait} waiting, {len(meetings)} meetings")
    if only is None:
        write_text(dest / "Index.md", "\n".join(index) + "\n")
        written.append(dest / "Index.md")
    return written
