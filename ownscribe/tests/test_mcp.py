from __future__ import annotations

import io
import json

from ownscribe.actions import ActionItem, write_actions
from ownscribe.config import Config
from ownscribe.mcp_server import serve


def _library(tmp_path):
    folder = tmp_path / "2026" / "2026-12 December" / "2026-12-04 Fri 09.00 – Vendor sync"
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text(
        "# Transcript\n\n**Them** [00:05]\nThe cutover moves to November 9th because of testing.\n"
    )
    (folder / "Summary.md").write_text("# Meeting Summary\n\n- Cutover moved to November 9th.\n")
    write_actions(folder, [ActionItem("Send the runbook", owner="Pierce", due="Thursday")])
    config = Config()
    config.output.dir = str(tmp_path)
    return config, folder


def _run(config, *messages):
    out = io.StringIO()
    serve(config, io.StringIO("\n".join(json.dumps(m) for m in messages) + "\n"), out)
    return [json.loads(line) for line in out.getvalue().splitlines()]


def _call(n, name, **args):
    return {"jsonrpc": "2.0", "id": n, "method": "tools/call", "params": {"name": name, "arguments": args}}


def test_handshake_and_tools(tmp_path):
    config, _ = _library(tmp_path)
    replies = _run(
        config,
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
        {"jsonrpc": "2.0", "id": 3, "method": "nope"},
    )
    assert [r["id"] for r in replies] == [1, 2, 3]
    assert replies[0]["result"]["protocolVersion"] == "2025-03-26"
    assert {t["name"] for t in replies[1]["result"]["tools"]} == {
        "list_meetings", "search_meetings", "get_meeting", "list_action_items", "list_decisions",
        "list_people", "list_topics", "project_status", "weekly_digest", "meeting_brief"}
    assert replies[2]["error"]["code"] == -32601


def test_tools_read_the_library(tmp_path):
    config, _folder = _library(tmp_path)
    meeting_id = "2026/2026-12 December/2026-12-04 Fri 09.00 – Vendor sync"
    replies = _run(
        config,
        _call(1, "list_meetings"),
        _call(2, "search_meetings", query="cutover testing"),
        _call(3, "get_meeting", id=meeting_id),
        _call(4, "list_action_items", owner="pierce"),
        _call(5, "get_meeting", id="../../somewhere"),
        _call(6, "drop_tables"),
    )
    results = {r["id"]: r.get("result", r.get("error")) for r in replies}
    meetings = results[1]["structuredContent"]["meetings"]
    assert meetings[0]["id"] == meeting_id and meetings[0]["open_action_items"] == 1
    hits = results[2]["structuredContent"]["results"]
    assert hits and hits[0]["id"] == meeting_id
    meeting = results[3]["structuredContent"]
    assert "November 9th" in meeting["summary"] and "cutover moves" in meeting["transcript"]
    assert meeting["action_items"][0]["text"] == "Send the runbook"
    items = results[4]["structuredContent"]["action_items"]
    assert items[0]["meeting_id"] == meeting_id and len(items[0]["id"]) == 8
    assert results[5]["isError"]
    assert results[6]["code"] == -32602


def test_index_tools_and_prompts(tmp_path, monkeypatch):
    monkeypatch.setattr("ownscribe.meetings_index._cache_path", lambda: tmp_path / "index-cache.json")
    config, folder = _library(tmp_path)
    (folder / "Summary.md").write_text("# Meeting Summary\n\n## Decisions\n- Cutover moves to November 9th\n\n"
                                       "## Open Questions\n- Who signs off?\n")
    (folder / "meeting.json").write_text(json.dumps({"project": "Teva"}))
    replies = _run(
        config,
        _call(1, "list_decisions", include_questions=True),
        _call(2, "project_status"),
        _call(3, "project_status", project="teva", days=100000),
        _call(4, "weekly_digest", week="2026-12-04"),
        _call(5, "meeting_brief", title="Vendor sync"),
        _call(6, "list_topics"),
        _call(7, "list_people"),
        {"jsonrpc": "2.0", "id": 8, "method": "prompts/list"},
        {"jsonrpc": "2.0", "id": 9, "method": "prompts/get", "params": {"name": "recall",
                                                                        "arguments": {"topic": "cutover"}}},
        _call(10, "project_status", project="nothing"),
    )
    result = {r["id"]: r["result"].get("structuredContent", r["result"]) for r in replies}
    texts = [(d["kind"], d["text"]) for d in result[1]["decisions"]]
    assert texts == [("decision", "Cutover moves to November 9th"), ("open_question", "Who signs off?")]
    assert result[1]["decisions"][0]["meeting_id"].endswith("Vendor sync")
    assert result[2]["projects"] == [{"name": "Teva", "meetings": 1}]
    assert result[3]["decisions"][0]["text"].startswith("Cutover")
    assert "Pierce" in result[3]["open_actions_by_owner"]
    assert len(result[4]["meetings"]) == 1 and "folder" not in result[4]["meetings"][0]
    assert result[5]["times"] == 1 and result[5]["last"]["meeting_id"].endswith("Vendor sync")
    assert result[6]["topics"] == [] and "people" in result[7]
    assert {p["name"] for p in result[8]["prompts"]} == {"brief", "recall", "week"}
    assert "cutover" in result[9]["messages"][0]["content"]["text"]
    assert replies[-1]["result"]["isError"] is True
