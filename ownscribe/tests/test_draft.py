from __future__ import annotations

import json
from datetime import date

from ownscribe.config import Config
from ownscribe.draft import draft, reply_passages
from tests.test_meeting_qa import FakeModel, _config, _meeting

TODAY = date(2026, 10, 21)


def _library(tmp_path):
    _meeting(tmp_path, "2026-10-13 0930 - Cutover planning", [
        ("Them", "00:10", "When does the warehouse cutover happen?"),
        ("Pierce", "00:20", "We agreed the warehouse cutover moves to November 14 after the freeze."),
    ])
    _meeting(tmp_path, "2026-10-20 1000 - Lunch", [("Them", "00:03", "Lunch is pizza today.")])


def _events(capsys):
    return [json.loads(line) for line in capsys.readouterr().out.splitlines() if line.strip()]


def test_reply_uses_matching_meetings_and_lists_them(tmp_path, capsys, monkeypatch):
    _library(tmp_path)
    monkeypatch.setattr("ownscribe.draft.date", type("D", (), {"today": staticmethod(lambda: TODAY)}))
    model = FakeModel("Hi Ana,\n\nThe cutover is now November 14.\n\nThanks")
    status = draft(_config(tmp_path), "Hi, when is the warehouse cutover now?", as_json=True, summarizer=model)
    assert status == 0
    system, prompt = model.prompts[0]
    assert "November 14" in prompt and "pizza" not in prompt
    assert "Pierce" in system
    events = _events(capsys)
    sources = next(e for e in events if e["event"] == "sources")["sources"]
    assert [s["title"] for s in sources] == ["Cutover planning"]
    assert next(e for e in events if e["event"] == "answer")["text"].startswith("Hi Ana")


def test_reply_without_matching_meetings_still_drafts(tmp_path, capsys):
    _library(tmp_path)
    model = FakeModel("Thanks, I'll check and follow up.")
    assert draft(_config(tmp_path), "Can you send the quarterly invoice?", as_json=True, summarizer=model) == 0
    assert "No meeting covers this" in model.prompts[0][1]
    events = _events(capsys)
    assert next(e for e in events if e["event"] == "sources")["sources"] == []


def test_rewrite_modes_skip_meetings_and_strip_quotes(tmp_path, capsys):
    _library(tmp_path)
    model = FakeModel('"Short version."')
    assert draft(_config(tmp_path), "A long text about {braces} cutover", mode="shorten", note="keep {it}",
                 as_json=True, summarizer=model) == 0
    assert "Excerpt" not in model.prompts[0][1] and "{braces}" in model.prompts[0][1]
    assert next(e for e in _events(capsys) if e["event"] == "answer")["text"] == "Short version."


def test_empty_text_is_an_error(tmp_path, capsys):
    assert draft(_config(tmp_path), "  ", as_json=True, summarizer=FakeModel("x")) == 2


def test_reply_passages_drop_old_meetings(tmp_path):
    _library(tmp_path)
    assert reply_passages(_config(tmp_path), "warehouse cutover", 4000, days=3, today=TODAY) == []
    assert reply_passages(_config(tmp_path), "warehouse cutover", 4000, days=30, today=TODAY)


def test_cli_draft(tmp_path, monkeypatch):
    from click.testing import CliRunner

    from ownscribe.cli import cli

    _library(tmp_path)
    text = tmp_path / "msg.txt"
    text.write_text("fix this")
    called = {}

    def fake(config, t, mode, note, as_json):
        called.update(text=t, mode=mode, note=note, as_json=as_json)
        return 0

    monkeypatch.setattr("ownscribe.draft.draft", fake)
    result = CliRunner().invoke(cli, ["draft", "--text-file", str(text), "--mode", "fix", "--json"])
    assert result.exit_code == 0, result.output
    assert called == {"text": "fix this", "mode": "fix", "note": "", "as_json": True}


def test_vocabulary_reaches_prompts(monkeypatch):
    from ownscribe.draft import _with_vocabulary
    from ownscribe.summarization import vocabulary_terms

    config = Config()
    config.transcription.initial_prompt = "Manhattan Associates, MAWM; Pierce Barcio."
    config.transcription.hotwords = "MAWM, Teva"
    assert vocabulary_terms(config) == ["Manhattan Associates", "MAWM", "Pierce Barcio", "Teva"]
    assert "MAWM, Pierce Barcio" in _with_vocabulary(config, "System")
    assert _with_vocabulary(Config(), "System") == "System"


def test_summarizer_uses_vocabulary():
    from ownscribe.config import SummarizationConfig
    from ownscribe.summarization.base import Summarizer

    class Echo(Summarizer):
        def _complete(self, system_prompt, user_prompt):
            return system_prompt

        def generate_title(self, summary_text):
            return ""

        def chat(self, *a, **k):
            return ""

        def is_available(self):
            return True

    model = Echo(SummarizationConfig())
    model.vocabulary = ["Teva"]
    assert model.summarize("hello").endswith("Spell them exactly like this: Teva.")


def test_polish_mode(capsys):
    model = FakeModel("Hi Ana, thanks for the notes.")
    assert draft(Config(), "um hi ana uh thanks for the the notes", mode="polish", as_json=True,
                 summarizer=model) == 0
    assert "dictated" in model.prompts[0][1]
    assert "Hi Ana, thanks" in capsys.readouterr().out
