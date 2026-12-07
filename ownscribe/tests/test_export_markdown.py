from __future__ import annotations

import json
from datetime import date

from ownscribe.actions import ActionItem, write_actions
from ownscribe.commitments import add
from ownscribe.export_markdown import export_markdown, safe_name
from ownscribe.plans import save


def _meeting(root, name):
    folder = root / "2026" / "2026-03 March" / name
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text("# Transcript\n\n**Pierce** (00:01): hello\n")
    (folder / "Summary.md").write_text(
        "## Summary\nCutover planning.\n\n## Decisions\n- Cutover moves to Friday night\n")
    return folder


def test_export_writes_a_file_per_project(tmp_path):
    notes, dest = tmp_path / "notes", tmp_path / "out"
    folder = _meeting(notes, "2026-03-03 Tue 10.00 – Northwind standup")
    from ownscribe.meeting_info import update_info

    update_info(folder, project="Northwind")
    write_actions(folder, [ActionItem("Send the revised SOW", owner="Pierce", due_date="2026-03-06",
                                      project="Northwind"),
                           ActionItem("Sign off the test plan", owner="Dana", project="Northwind")])
    add(notes, "Call the billing team", owner="Pierce")  # no project
    save(notes, "Northwind", {
        "milestones": [{"id": "a", "title": "Cutover", "date": "2026-03-01", "done": False}],
        "risks": [{"id": "b", "text": "No approver", "kind": "risk", "severity": "high", "status": "open"}],
        "people": [{"name": "Dana", "role": "Approver"}],
        "scope_changes": [{"decision": "Cutover moves to Friday night", "before": "Thursday", "after": "Friday"}],
        "links": [{"title": "Board", "url": "https://example.com/board"}],
        "snippets": [{"title": "Dial-in", "text": "+1 555 0100"}],
        "note": "Avoid Friday changes.",
    })
    written = export_markdown(notes, dest, me="Pierce", today=date(2026, 3, 10), cache=tmp_path / "cache.json",
                              status_of=lambda name: "At risk")
    names = sorted(p.name for p in written)
    assert names == ["Index.md", "No project.md", "Northwind.md"]
    text = (dest / "Northwind.md").read_text()
    assert "**Status:** At risk (set by you)" in text
    assert "## I owe" in text and "- [ ] Send the revised SOW (Pierce · due 2026-03-06" in text
    assert "## Waiting on" in text and "Sign off the test plan" in text
    assert "2026-03-01: Cutover (past its date)" in text
    assert "**Risk, high:** No approver" in text and "- Dana: Approver" in text
    assert "**Scope change**: Thursday → Friday" in text
    assert "## Meetings" in text and "Northwind%20standup" in text
    assert "[Board](https://example.com/board)" in text and "+1 555 0100" in text
    assert "Avoid Friday changes." in text
    assert "Call the billing team" in (dest / "No project.md").read_text()
    assert "[Northwind](Northwind.md): 1 you owe, 1 waiting" in (dest / "Index.md").read_text()


def test_safe_name():
    assert safe_name("A/B: C") == "A B C"
    assert safe_name("") == "No project"


def test_cli(tmp_path, monkeypatch):
    from unittest import mock

    from click.testing import CliRunner

    from ownscribe.cli import cli
    from ownscribe.config import Config

    config = Config()
    config.output.dir = str(tmp_path / "notes")
    monkeypatch.setattr("ownscribe.cli.Config.load", mock.Mock(return_value=config))
    monkeypatch.setattr("ownscribe.meetings_index._cache_path", lambda: tmp_path / "cache.json")
    add(tmp_path / "notes", "Typed item", project="Atlas")
    result = CliRunner().invoke(cli, ["export-markdown", str(tmp_path / "out"), "--json"])
    assert result.exit_code == 0, result.output
    assert any(p.endswith("Atlas.md") for p in json.loads(result.output))
