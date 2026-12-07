"""Project plans: milestones, risks and issues, people and their roles, scope changes and
resources, all set by hand in TeamsWatcher (Project > Plan).

One file for every project, in the notes folder: ``<notes folder>/.projects/plans.json``::

    {"projects": {"Northwind": {
        "milestones": [{"id": "a1", "title": "Cutover", "date": "2026-03-13", "done": false}],
        "risks": [{"id": "b2", "text": "No approver for the cutover", "kind": "risk",
                   "severity": "high", "status": "open", "source": "Standup, Mar 3"}],
        "people": [{"name": "Dana", "role": "Approver"}],
        "scope_changes": [{"decision": "Cutover moves to Friday night", "before": "Thursday",
                           "after": "Friday night", "date": "2026-03-03"}],
        "links": [{"title": "Status board", "url": "https://..."}],
        "snippets": [{"title": "Dial-in", "text": "+1 555 0100"}],
        "note": "Sponsor is Dana. Avoid Friday changes."}}}

Severity, status and roles are always the user's choice: nothing here is worked out.
"""

from __future__ import annotations

import json
from datetime import date
from pathlib import Path

PLANS_DIR = ".projects"
PLANS_FILE = "plans.json"


def plans_path(output_dir: Path) -> Path:
    return Path(output_dir) / PLANS_DIR / PLANS_FILE


def load_all(output_dir: Path) -> dict[str, dict]:
    try:
        data = json.loads(plans_path(output_dir).read_text())
    except (OSError, ValueError):
        return {}
    projects = data.get("projects") if isinstance(data, dict) else None
    return projects if isinstance(projects, dict) else {}


def load(output_dir: Path, project: str) -> dict:
    plan = load_all(output_dir).get(project) or {}
    for key in ("milestones", "risks", "people", "scope_changes", "links", "snippets"):
        if not isinstance(plan.get(key), list):
            plan[key] = []
    plan["note"] = plan.get("note") if isinstance(plan.get("note"), str) else ""
    return plan


def save(output_dir: Path, project: str, plan: dict) -> None:
    projects = load_all(output_dir)
    projects[project] = plan
    path = plans_path(output_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"projects": projects}, indent=2, ensure_ascii=False, sort_keys=True))


def load_status(project: str) -> str:
    """The status set by hand in TeamsWatcher ("On track", "At risk", "Stalled"), or ""."""
    path = Path.home() / ".config" / "ownscribe" / "project_status.json"
    try:
        raw = json.loads(path.read_text()).get("projects", {}).get(project, {}).get("status", "")
    except (OSError, ValueError, AttributeError):
        return ""
    return {"on_track": "On track", "at_risk": "At risk", "stalled": "Stalled"}.get(raw, "")


def plan_notes(plan: dict, today: date | None = None) -> list[str]:
    """Plain lines about the plan for the weekly update: milestones ahead, open risks and issues,
    scope changes. Only what was set by hand."""
    today = today or date.today()
    lines: list[str] = []
    for m in sorted(plan.get("milestones", []), key=lambda m: m.get("date") or "9999"):
        if not m.get("title"):
            continue
        when = m.get("date") or "no date"
        state = "done" if m.get("done") else ("past its date" if (m.get("date") or "9999") < today.isoformat()
                                              else "ahead")
        lines.append(f"- Milestone ({state}, {when}): {m['title']}")
    for r in plan.get("risks", []):
        if r.get("status", "open") == "open" and r.get("text"):
            sev = f", {r['severity']}" if r.get("severity") else ""
            lines.append(f"- Open {r.get('kind', 'risk')}{sev}: {r['text']}")
    for c in plan.get("scope_changes", []):
        if c.get("decision"):
            change = f" (from {c['before']} to {c['after']})" if c.get("before") and c.get("after") else ""
            lines.append(f"- Scope change: {c['decision']}{change}")
    return lines
