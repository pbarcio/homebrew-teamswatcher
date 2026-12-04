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
        "description": "Action items across meetings (task, owner, deadline, done), newest meeting first.",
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
]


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
        from ownscribe.actions import all_actions

        rows = all_actions(self.root, open_only=open_only is not False)
        if owner:
            rows = [r for r in rows if owner.lower() in (r.get("owner") or "").lower()]
        if since:
            rows = [r for r in rows if r["started"][:10] >= since]
        for row in rows:
            row["meeting_id"] = self._id(Path(row.pop("folder")))
            row.pop("notes", None)
        return {"action_items": rows, "count": len(rows)}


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
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "ownscribe", "version": SERVER_VERSION},
            "instructions": "Read-only access to the user's recorded meetings (TeamsWatcher/ownscribe). "
                            "Use search_meetings to find where something was said, get_meeting to read one "
                            "meeting, and list_action_items for open tasks. Cite meetings by date and title.",
        })
    if method == "ping":
        return ok({})
    if method == "tools/list":
        return ok({"tools": TOOLS})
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
        except (TypeError, ValueError) as e:
            return ok({"content": [{"type": "text", "text": f"Error: {e}"}], "isError": True})
    return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}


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
