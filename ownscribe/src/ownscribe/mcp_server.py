"""`ownscribe mcp`: a read-only Model Context Protocol server over stdio.

Lets Claude Code, Claude desktop or any MCP client list and search your meetings, read a
meeting's summary, action items and transcript, and list action items across meetings.
It never changes anything and only reads recording folders under the output directory.
Whatever a client reads is sent to that client's model, like anything else you share.

Wire format: newline-delimited JSON-RPC 2.0 on stdin/stdout (MCP stdio transport).
"""

from __future__ import annotations

import contextlib
import json
import sys
from datetime import date
from pathlib import Path

from ownscribe.config import Config

SERVER_VERSION = "1.0"
_PROTOCOLS = ("2025-06-18", "2025-03-26", "2024-11-05")

_DATE = {"type": "string", "description": "YYYY-MM-DD"}
TOOLS = [
    {
        "name": "list_meetings",
        "description": "List recorded meetings, newest first, with their id, date, title, whether they "
                       "have a summary, and how many open action items they have.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "since": _DATE | {"description": "Only meetings on or after this date (YYYY-MM-DD)."},
                "until": _DATE | {"description": "Only meetings on or before this date (YYYY-MM-DD)."},
                "title": {"type": "string", "description": "Only meetings whose title contains this text."},
                "limit": {"type": "integer", "description": "At most this many (default 30)."},
            },
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "search_meetings",
        "description": "Search what was said in meetings. Returns the best-matching transcript passages "
                       "and summaries, each with its meeting id, date, title and time into the recording. "
                       "Phrases like 'last week' or 'yesterday' in the query filter by date.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "Words that were said, or a question."},
                "since": _DATE,
                "until": _DATE,
                "limit": {"type": "integer", "description": "At most this many passages (default 10)."},
            },
            "required": ["query"],
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "get_meeting",
        "description": "Read one meeting: title, date, summary, action items, speakers and (optionally) "
                       "the full transcript with times and speaker names.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "id": {"type": "string", "description": "The meeting id from list_meetings or search_meetings."},
                "include_transcript": {"type": "boolean", "description": "Default true."},
                "max_chars": {"type": "integer", "description": "Cut the transcript at this length (default 80000)."},
            },
            "required": ["id"],
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "list_action_items",
        "description": "Commitments: action items from meetings plus ones typed in by hand (task, owner, "
                       "deadline, done, project, direction: mine / theirs / nobody, source: meeting or typed).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "open_only": {"type": "boolean", "description": "Only items not yet done (default true)."},
                "owner": {"type": "string", "description": "Only items whose owner contains this text."},
                "since": _DATE,
            },
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "list_decisions",
        "description": "What meetings decided (and, optionally, left open), newest first, each with its "
                       "meeting id, date, title and time into the recording.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "since": _DATE,
                "until": _DATE,
                "project": {"type": "string", "description": "Only meetings in this project."},
                "query": {"type": "string", "description": "Only decisions containing this text."},
                "include_questions": {"type": "boolean", "description": "Also the open questions (default false)."},
                "limit": {"type": "integer", "description": "At most this many (default 50)."},
            },
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "list_people",
        "description": "People who spoke in meetings: how many meetings, when last, their projects and "
                       "open action items. With a name, that person's recent meetings too.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "name": {"type": "string", "description": "Only people whose name contains this text."},
                "since": _DATE,
            },
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "list_topics",
        "description": "Topics (chapter titles) that came up across meetings, most frequent first, with the "
                       "meetings each came up in.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "since": _DATE,
                "project": {"type": "string"},
                "query": {"type": "string", "description": "Only topics containing this text."},
                "limit": {"type": "integer", "description": "At most this many topics (default 40)."},
            },
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "project_status",
        "description": "Where a project stands: its recent meetings, decisions, open questions and open "
                       "action items by owner. Without a project, lists the projects.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string"},
                "days": {"type": "integer", "description": "Meetings from the last this many days (default 30)."},
            },
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "weekly_digest",
        "description": "One week of meetings: meetings, hours, people, decisions, open questions and "
                       "action items.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "week": {"type": "string", "description": "2026-W49, any date in the week, or empty for this week."},
            },
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "meeting_brief",
        "description": "What to know before a meeting, from earlier meetings with the same name: when it "
                       "last met, what was decided, what's still open, open action items, who comes.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "title": {"type": "string", "description": "The upcoming meeting's title."},
            },
            "required": ["title"],
        },
        "annotations": {"readOnlyHint": True},
    },
]

PROMPTS = [
    {
        "name": "brief",
        "title": "Brief me before a meeting",
        "description": "What to know before a meeting, from the earlier ones in the series.",
        "arguments": [{"name": "title", "description": "The meeting's title", "required": True}],
    },
    {
        "name": "recall",
        "title": "What did we say about…",
        "description": "Find what was said about a topic across meetings, with dates and quotes.",
        "arguments": [{"name": "topic", "description": "The topic or question", "required": True}],
    },
    {
        "name": "week",
        "title": "My week in meetings",
        "description": "A short recap of this week's meetings: decisions, open items, what I owe.",
        "arguments": [],
    },
]


def prompt_messages(name: str, args: dict) -> dict:
    """The text of one of PROMPTS, as MCP prompts/get returns it."""
    if name == "brief":
        title = args.get("title") or "my next meeting"
        text = (f"I have a meeting called \"{title}\" coming up. Use the meeting_brief tool with that title "
                "(and get_meeting on the last one if you need more), then give me a short brief: when we last "
                "met and with whom, what was decided, what's still open, and the action items, mine first. "
                "Cite each point with the meeting's date.")
    elif name == "recall":
        topic = args.get("topic") or ""
        text = (f"What have my meetings said about: {topic}\n\nUse search_meetings (try a couple of phrasings) "
                "and get_meeting for context. Answer briefly, quote the key lines with who said them, and cite "
                "each with the meeting's date, title and time.")
    elif name == "week":
        text = ("Use weekly_digest for this week and list_action_items, then recap my week in meetings: the main "
                "decisions, what's still open, and what I owe people, by when. Keep it short.")
    else:
        raise ValueError(f"Unknown prompt: {name}")
    return {"description": next(p["description"] for p in PROMPTS if p["name"] == name),
            "messages": [{"role": "user", "content": {"type": "text", "text": text}}]}


class MeetingTools:
    def __init__(self, config: Config):
        self.config = config
        self.root = config.output.resolved_dir.resolve()

    # -- helpers --------------------------------------------------------------

    def _id(self, folder: Path) -> str:
        try:
            return str(folder.resolve().relative_to(self.root))
        except ValueError:
            return str(folder)

    def _folder(self, meeting_id: str) -> Path:
        path = Path(meeting_id)
        folder = (path if path.is_absolute() else self.root / path).resolve()
        if folder != self.root and self.root not in folder.parents:
            raise ValueError("That meeting isn't in the recordings folder.")
        if not folder.is_dir():
            raise ValueError(f"No meeting with id {meeting_id!r}. Use list_meetings to find ids.")
        return folder

    @staticmethod
    def _in_range(started, since: str | None, until: str | None) -> bool:
        day = started.date()
        if since and day < date.fromisoformat(since):
            return False
        return not (until and day > date.fromisoformat(until))

    # -- tools ----------------------------------------------------------------

    def list_meetings(self, since=None, until=None, title=None, limit=30) -> dict:
        from ownscribe.actions import read_actions
        from ownscribe.meeting_qa import discover_meetings

        rows = []
        for doc in discover_meetings(self.root):
            if not self._in_range(doc.started, since, until):
                continue
            if title and title.lower() not in doc.title.lower():
                continue
            items = read_actions(doc.folder)
            rows.append({
                "id": self._id(doc.folder),
                "started": doc.started.isoformat(timespec="minutes"),
                "title": doc.title,
                "has_summary": doc.summary is not None,
                "open_action_items": sum(1 for i in items if not i.done),
            })
            if len(rows) >= max(1, int(limit or 30)):
                break
        return {"meetings": rows, "count": len(rows)}

    def search_meetings(self, query, since=None, until=None, limit=10) -> dict:
        from ownscribe.meeting_qa import _clock, prepare

        prepared = prepare(self.config, query, token_budget=60000, since=since, until=until)
        passages = sorted(prepared.passages, key=lambda p: p.score, reverse=True)[: max(1, int(limit or 10))]
        return {
            "meetings_searched": prepared.meetings_searched,
            "results": [
                {
                    "id": self._id(p.meeting.folder),
                    "started": p.meeting.started.isoformat(timespec="minutes"),
                    "title": p.meeting.title,
                    "at": "summary" if p.kind == "summary" else _clock(p.start),
                    "text": p.text,
                }
                for p in passages
            ],
        }

    def get_meeting(self, id, include_transcript=True, max_chars=80000) -> dict:
        from ownscribe.actions import read_actions
        from ownscribe.output.naming import find_summary, find_transcript, parse_folder_name
        from ownscribe.speakers.assign import read_record

        folder = self._folder(id)
        parsed = parse_folder_name(folder.name)
        out: dict = {"id": self._id(folder), "title": (parsed.title if parsed else None) or folder.name}
        if parsed:
            with contextlib.suppress(ValueError):
                out["started"] = parsed.started.isoformat(timespec="minutes")
        summary = find_summary(folder, ("md",))
        if summary:
            out["summary"] = summary.read_text(errors="replace").replace("# Meeting Summary", "", 1).strip()
        out["action_items"] = [
            {k: v for k, v in vars(i).items() if v is not None} for i in read_actions(folder)
        ]
        record = read_record(folder)
        if record:
            out["speakers"] = [
                {"label": s.get("label"), "minutes": round(float(s.get("seconds", 0)) / 60, 1)}
                for s in record.get("speakers", [])
            ]
        if include_transcript:
            transcript = find_transcript(folder, ("md",))
            if transcript:
                text = transcript.read_text(errors="replace")
                limit = max(1000, int(max_chars or 80000))
                out["transcript"] = text[:limit]
                if len(text) > limit:
                    out["transcript_truncated"] = True
        return out

    def list_action_items(self, open_only=True, owner=None, since=None) -> dict:
        from ownscribe.commitments import all_commitments

        projects = {e.folder: e.project for e in self._entries()}
        rows = all_commitments(self.root, self.config.speakers.me_label, open_only=open_only is not False,
                               projects=projects)
        if owner:
            rows = [r for r in rows if owner.lower() in (r.get("owner") or "").lower()]
        if since:
            rows = [r for r in rows if (r["started"] or "")[:10] >= since]
        for row in rows:
            folder = row.pop("folder")
            row["meeting_id"] = self._id(Path(folder)) if row["source"] == "meeting" else None
            row.pop("notes", None)
            row.pop("dismissed", None)
        return {"action_items": rows, "count": len(rows)}


    # -- the index (decisions, people, topics, projects) -------------------------

    def _entries(self):
        from ownscribe.meetings_index import build_index

        # build_index keeps its own cache: only meetings that changed are read again.
        return build_index(self.root, self.config.speakers.me_label, self.config.speakers.them_label)

    def _ref(self, e) -> dict:
        return {"meeting_id": self._id(Path(e.folder)), "date": e.started[:10], "title": e.title}

    def _filtered(self, since=None, until=None, project=None):
        out = []
        for e in self._entries():
            if not self._in_range(e.started_at, since, until):
                continue
            if project and project.lower() not in (e.project or "").lower():
                continue
            out.append(e)
        return sorted(out, key=lambda e: e.started, reverse=True)

    def list_decisions(self, since=None, until=None, project=None, query=None, include_questions=False,
                       limit=50) -> dict:
        rows = []
        for e in self._filtered(since, until, project):
            items = [("decision", d) for d in e.decisions]
            if include_questions:
                items += [("open_question", q) for q in e.questions]
            for kind, item in items:
                if query and query.lower() not in item.text.lower():
                    continue
                rows.append({"kind": kind, "text": item.text, "at": item.at, **self._ref(e)})
        return {"decisions": rows[: int(limit or 50)], "count": len(rows)}

    def list_people(self, name=None, since=None) -> dict:
        people: dict[str, dict] = {}
        for e in self._filtered(since):
            for person in e.people:
                if name and name.lower() not in person.lower():
                    continue
                p = people.setdefault(person, {"name": person, "meetings": 0, "last": e.started[:10],
                                               "projects": [], "open_actions": [], "recent": []})
                p["meetings"] += 1
                if e.project and e.project not in p["projects"]:
                    p["projects"].append(e.project)
                if len(p["recent"]) < 5:
                    p["recent"].append(self._ref(e))
                for a in e.actions:
                    owner = (a.get("owner") or "").lower()
                    if not a.get("done") and owner and owner.split()[0] == person.lower().split()[0] \
                            and len(p["open_actions"]) < 10 and a.get("text") not in \
                            [x["text"] for x in p["open_actions"]]:
                        p["open_actions"].append({"text": a.get("text"), "due": a.get("due_date") or a.get("due"),
                                                  **self._ref(e)})
        rows = sorted(people.values(), key=lambda p: (-p["meetings"], p["name"]))
        if not name:
            for p in rows:
                p.pop("recent")
        return {"people": rows[:60], "count": len(rows)}

    def list_topics(self, since=None, project=None, query=None, limit=40) -> dict:
        topics: dict[str, dict] = {}
        for e in self._filtered(since, None, project):
            for chapter in e.chapters:
                title = (chapter.get("title") or "").strip()
                if not title or (query and query.lower() not in title.lower()):
                    continue
                t = topics.setdefault(title.lower(), {"topic": title, "count": 0, "meetings": []})
                t["count"] += 1
                if len(t["meetings"]) < 6:
                    t["meetings"].append({**self._ref(e), "at": chapter.get("start")})
        rows = sorted(topics.values(), key=lambda t: -t["count"])
        return {"topics": rows[: int(limit or 40)], "count": len(rows)}

    def project_status(self, project=None, days=30) -> dict:
        from datetime import timedelta

        entries = self._entries()
        if not project:
            counts: dict[str, int] = {}
            for e in entries:
                if e.project:
                    counts[e.project] = counts.get(e.project, 0) + 1
            return {"projects": [{"name": n, "meetings": c} for n, c in sorted(counts.items())]}
        since = (date.today() - timedelta(days=int(days or 30))).isoformat()
        recent = self._filtered(since, None, project)
        everything = self._filtered(None, None, project)
        if not everything:
            raise ValueError(f"No meetings in a project called {project!r}. Call project_status with no project "
                             "to list them.")
        by_owner: dict[str, list] = {}
        for e in everything[:40]:
            for a in e.actions:
                if not a.get("done"):
                    by_owner.setdefault(a.get("owner") or "No owner", []).append(
                        {"text": a.get("text"), "due": a.get("due_date") or a.get("due"), **self._ref(e)})
        return {
            "project": everything[0].project,
            "days": int(days or 30),
            "meetings": [{**self._ref(e), "minutes": round(e.duration / 60)} for e in recent],
            "decisions": [{"text": d.text, **self._ref(e)} for e in recent for d in e.decisions],
            "open_questions": [{"text": q.text, **self._ref(e)} for e in recent for q in e.questions],
            "open_actions_by_owner": by_owner,
            "last_meeting": self._ref(everything[0]),
        }

    def weekly_digest(self, week=None) -> dict:
        from ownscribe.briefing import digest, week_of

        d = digest(self._entries(), week_of(week or None))
        return _with_ids(self, d)

    def meeting_brief(self, title) -> dict:
        from ownscribe.briefing import brief

        b = brief(self._entries(), title)
        if b is None:
            return {"title": title, "new": True, "note": "No earlier meeting with this name."}
        return _with_ids(self, b)


def _with_ids(tools: MeetingTools, value):
    """Swaps absolute "folder" paths for meeting ids, all the way down."""
    if isinstance(value, dict):
        out = {}
        for k, v in value.items():
            if k == "folder" and isinstance(v, str):
                out["meeting_id"] = tools._id(Path(v))
            else:
                out[k] = _with_ids(tools, v)
        return out
    if isinstance(value, list):
        return [_with_ids(tools, v) for v in value]
    return value


def handle(tools: MeetingTools, message: dict) -> dict | None:
    """The response to one JSON-RPC message, or None for notifications."""
    method = message.get("method")
    msg_id = message.get("id")
    params = message.get("params") or {}
    if msg_id is None:
        return None  # notifications (initialized, cancelled, ...) need no reply

    def ok(result):
        return {"jsonrpc": "2.0", "id": msg_id, "result": result}

    if method == "initialize":
        asked = params.get("protocolVersion")
        return ok({
            "protocolVersion": asked if asked in _PROTOCOLS else _PROTOCOLS[0],
            "capabilities": {"tools": {}, "prompts": {}},
            "serverInfo": {"name": "ownscribe", "version": SERVER_VERSION},
            "instructions": "Read-only access to the user's recorded meetings (TeamsWatcher/ownscribe). "
                            "Use search_meetings to find where something was said, get_meeting to read one "
                            "meeting, list_action_items for open tasks, list_decisions, list_people and "
                            "list_topics across meetings, project_status for a project, weekly_digest for a "
                            "week and meeting_brief before a meeting. Cite meetings by date and title.",
        })
    if method == "ping":
        return ok({})
    if method == "tools/list":
        return ok({"tools": TOOLS})
    if method == "prompts/list":
        return ok({"prompts": PROMPTS})
    if method == "prompts/get":
        try:
            return ok(prompt_messages(params.get("name"), params.get("arguments") or {}))
        except ValueError as e:
            return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": -32602, "message": str(e)}}
    if method == "tools/call":
        name = params.get("name")
        args = params.get("arguments") or {}
        fn = getattr(tools, name, None) if name in {t["name"] for t in TOOLS} else None
        if fn is None:
            return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": -32602, "message": f"Unknown tool: {name}"}}
        try:
            result = fn(**args)
            return ok({"content": [{"type": "text", "text": json.dumps(result, ensure_ascii=False, indent=1)}],
                       "structuredContent": result, "isError": False})
        except Exception as e:  # one meeting that can't be read doesn't end the connection
            return ok({"content": [{"type": "text", "text": f"Error: {e or type(e).__name__}"}], "isError": True})
    return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}


def call(config: Config, tool: str, arguments: dict) -> tuple[str, bool]:
    """One tool's answer as text, and whether it failed."""
    message = {"id": 1, "method": "tools/call", "params": {"name": tool, "arguments": arguments}}
    reply = handle(MeetingTools(config), message)
    if "error" in reply:
        return reply["error"]["message"], True
    return reply["result"]["content"][0]["text"], reply["result"]["isError"]


def serve(config: Config, stdin=None, stdout=None) -> None:
    stdin = stdin or sys.stdin
    stdout = stdout or sys.stdout
    tools = MeetingTools(config)
    for line in stdin:
        line = line.strip()
        if not line:
            continue
        try:
            message = json.loads(line)
        except ValueError:
            reply = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}}
        else:
            batch = message if isinstance(message, list) else [message]
            replies = [r for r in (handle(tools, m) for m in batch if isinstance(m, dict)) if r]
            if not replies:
                continue
            reply = replies if isinstance(message, list) else replies[0]
        stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
        stdout.flush()
