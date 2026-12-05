from __future__ import annotations

import json
from datetime import date

from ownscribe.config import Config
from ownscribe.project_update import draft_update, week_notes
from tests.test_meeting_qa import FakeModel


def _meeting(root, name, project):
    folder = root / name
    folder.mkdir()
    (folder / "transcript.md").write_text("# Transcript\n\n**Pierce** [00:00]\nHello.\n")
    summary = "# Meeting Summary\n\n## Summary\nLabels fixed.\n\n## Decisions\n- Go live Jan 14\n"
    (folder / "summary.md").write_text(summary)
    (folder / "actions.json").write_text(json.dumps({"items": [{"id": "1", "text": "Send plan", "owner": "Ana"}]}))
    (folder / "meeting.json").write_text(json.dumps({"project": project}))
    return folder


def _config(tmp_path, monkeypatch):
    monkeypatch.setattr("ownscribe.meetings_index._cache_path", lambda: tmp_path / "cache.json")
    config = Config()
    config.output.dir = str(tmp_path)
    return config


def test_week_notes_and_draft(tmp_path, monkeypatch, capsys):
    today = date.today()
    _meeting(tmp_path, f"{today:%Y-%m-%d} 0900 - Teva sync", "Teva")
    _meeting(tmp_path, f"{today:%Y-%m-%d} 1100 - Other", "Other")
    config = _config(tmp_path, monkeypatch)
    notes, used = week_notes(config, "Teva")
    assert [u["title"] for u in used] == ["Teva sync"]
    assert "Labels fixed" in notes and "Decided: Go live Jan 14" in notes and "To do (Ana): Send plan" in notes
    model = FakeModel("Subject: Teva update\n\nHi all")
    assert draft_update(config, "Teva", as_json=True, summarizer=model) == 0
    events = [json.loads(line) for line in capsys.readouterr().out.splitlines()]
    assert next(e for e in events if e["event"] == "answer")["text"].startswith("Subject:")


def test_no_meetings(tmp_path, monkeypatch, capsys):
    config = _config(tmp_path, monkeypatch)
    assert draft_update(config, "Nothing", as_json=True, summarizer=FakeModel("x")) == 0
    assert "No meetings" in capsys.readouterr().out


def test_drop_empty_sections():
    from ownscribe.project_update import drop_empty_sections

    text = ("Subject: X\n\nHi,\n\n**What happened**\n*   Labels fixed.\n\n**Decisions**\n*   No explicit decisions "
            "were made.\n\n**Next steps**\n*   Ana sends the plan by Friday.\n\nBest regards,")
    out = drop_empty_sections(text)
    assert "Decisions" not in out and "Labels fixed" in out and "Ana sends" in out and out.endswith("Best regards,")


def test_drop_empty_sections_plain_headings_and_gaps():
    from ownscribe.project_update import drop_empty_sections

    text = ("What happened\n- Labels fixed.\n\n**Decisions**\n\n*   None.\n\n"
            "Open questions\n- No open questions.\n\nThanks")
    out = drop_empty_sections(text)
    assert "Decisions" not in out and "Open questions" not in out and "Labels fixed" in out and "Thanks" in out
