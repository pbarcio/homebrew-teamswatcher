from __future__ import annotations

import json
from datetime import date

import pytest
from click.testing import CliRunner

from ownscribe.actions import (
    ActionItem,
    all_actions,
    extract_actions,
    read_actions,
    set_done,
    timed_transcript,
    write_actions,
)
from ownscribe.transcription.models import Segment, TranscriptResult


def _result():
    return TranscriptResult(segments=[
        Segment(text="Can you send the runbook by Thursday?", start=65, end=70, speaker="Speaker 1"),
        Segment(text="Sure, I'll send it.", start=71, end=73, speaker="Robin"),
        Segment(text="Te lo mando.", start=74, end=75, speaker="Robin", translation="I'll send it to you."),
    ])


class FakeModel:
    context_size = 32768

    def __init__(self, reply):
        self.reply = reply
        self.prompts = []

    def _input_budget(self, system, template):
        return 20000

    def count_tokens(self, text):
        return len(text) // 4

    def chat(self, system, prompt, json_mode=False, json_schema=None):
        self.prompts.append(prompt)
        return self.reply


def test_timed_transcript_merges_turns_and_uses_translations():
    text = timed_transcript(_result())
    assert text.splitlines() == [
        "[1:05] Speaker 1: Can you send the runbook by Thursday?",
        "[1:11] Robin: Sure, I'll send it. I'll send it to you.",
    ]


def test_extract_actions_parses_and_cleans():
    reply = json.dumps({"items": [
        {"task": "Send the runbook", "owner": "Robin", "due": "Thursday", "due_date": "2026-12-10", "at": "1:11"},
        {"task": "send the runbook!", "owner": None, "due": None, "due_date": "next week", "at": None},
        {"task": "", "owner": None, "due": None, "due_date": None, "at": None},
    ]})
    model = FakeModel(reply)
    items = extract_actions(model, _result(), "Robin", date(2026, 12, 4))
    assert len(items) == 1
    item = items[0]
    assert (item.text, item.owner, item.due, item.due_date, item.at) == (
        "Send the runbook", "Robin", "Thursday", "2026-12-10", 71.0)
    assert "Friday 2026-12-04" in model.prompts[0]
    with pytest.raises(RuntimeError):  # not "no action items": the meeting stays on the list to do
        extract_actions(FakeModel("nonsense"), _result(), "Robin")


def test_write_keeps_done_state_and_ids(tmp_path):
    first = write_actions(tmp_path, [ActionItem("Send the runbook"), ActionItem("Book the room")])
    assert first.exists()
    items = read_actions(tmp_path)
    assert set_done(tmp_path, items[0].id)
    write_actions(tmp_path, [ActionItem("Send the runbook."), ActionItem("Call the vendor")])
    again = read_actions(tmp_path)
    assert again[0].done and again[0].id == items[0].id
    assert not again[1].done


def test_all_actions_across_meetings(tmp_path):
    a = tmp_path / "2026" / "2026-12 December" / "2026-12-03 Thu 10.00 – Vendor sync"
    b = tmp_path / "2026" / "2026-12 December" / "2026-12-04 Fri 09.00 – Standup"
    for folder in (a, b):
        folder.mkdir(parents=True)
        (folder / "Transcript.md").write_text("# Transcript\n")
    write_actions(a, [ActionItem("Send the runbook")])
    write_actions(b, [ActionItem("Book the room", owner="Robin")])
    set_done(b, read_actions(b)[0].id)
    rows = all_actions(tmp_path)
    assert [r["meeting"] for r in rows] == ["Standup", "Vendor sync"]
    assert [r["text"] for r in all_actions(tmp_path, open_only=True)] == ["Send the runbook"]


def test_rename_speakers_updates_action_owners(tmp_path):
    from ownscribe.speakers.rename import rename_speakers

    (tmp_path / "Transcript.md").write_text("# Transcript\n\n**Speaker 1** [00:01]\nHello\n")
    write_actions(tmp_path, [ActionItem("Ask Speaker 1 for the file", owner="Speaker 1")])
    rename_speakers(tmp_path, {"Speaker 1": "Sarah"})
    item = read_actions(tmp_path)[0]
    assert item.owner == "Sarah" and item.text == "Ask Sarah for the file"


def test_cli_list_and_done(tmp_path):
    from unittest import mock

    from ownscribe.cli import cli
    from ownscribe.config import Config

    folder = tmp_path / "2026-12-04 Fri 09.00 – Standup"
    folder.mkdir()
    (folder / "Transcript.md").write_text("# Transcript\n")
    write_actions(folder, [ActionItem("Book the room", owner="Robin", due="Friday")])
    config = Config()
    config.output.dir = str(tmp_path)
    runner = CliRunner()
    with mock.patch("ownscribe.cli.Config.load", return_value=config):
        out = runner.invoke(cli, ["actions", "list", "--json"])
        rows = json.loads(out.output)
        assert rows[0]["text"] == "Book the room"
        done = runner.invoke(cli, ["actions", "done", str(folder), rows[0]["id"]])
        assert done.exit_code == 0 and read_actions(folder)[0].done
        text = runner.invoke(cli, ["actions", "list"]).output
        assert "[x] Book the room (Robin, Friday)" in text


def test_cli_extract_since_picks_recent_recordings(tmp_path):
    from unittest import mock

    from ownscribe.cli import cli
    from ownscribe.config import Config

    transcript = "# Transcript\n\n**Them** [01:05]\nCan you send the runbook?\n"
    folders = {}
    for name in ("2026-11-20 Fri 09.00 – Old call", "2026-11-28 Sat 09.00 – Recent call",
                 "2026-12-03 Thu 10.00 – Done already"):
        folder = tmp_path / name
        folder.mkdir()
        (folder / "Transcript.md").write_text(transcript)
        folders[name] = folder
    write_actions(folders["2026-12-03 Thu 10.00 – Done already"], [ActionItem("Old item")])
    config = Config()
    config.output.dir = str(tmp_path)
    model = FakeModel('{"items": [{"task": "Send the runbook", "owner": null, "due": null, '
                      '"due_date": null, "at": "1:05"}]}')
    model.is_available = lambda: True
    model.close = lambda: None
    runner = CliRunner()
    with mock.patch("ownscribe.cli.Config.load", return_value=config), \
         mock.patch("ownscribe.pipeline.create_summarizer", return_value=model):
        out = runner.invoke(cli, ["actions", "extract", "--since", "2026-11-27", "--missing"])
        assert out.exit_code == 0, out.output
        assert "Recent call" in out.output and "Old call" not in out.output and "Done already" not in out.output
        out = runner.invoke(cli, ["actions", "extract", "--since", "2026-11-27"])
        assert "Done already" in out.output and "Old call" not in out.output
        bad = runner.invoke(cli, ["actions", "extract", "--since", "last week"])
        assert bad.exit_code != 0


def test_empty_model_reply_is_a_failure_not_zero_items():
    import pytest

    with pytest.raises(RuntimeError):
        extract_actions(FakeModel(""), _result(), "Robin")
    assert extract_actions(FakeModel('{"items": []}'), _result(), "Robin") == []


def test_local_model_retries_transient_decode_failures(monkeypatch):
    import pytest

    from ownscribe.config import SummarizationConfig
    from ownscribe.summarization import llama_cpp_summarizer as mod

    class FlakyLlm:
        def __init__(self, failures):
            self.failures, self.calls, self.resets = failures, 0, 0

        def create_chat_completion(self, **kwargs):
            self.calls += 1
            if self.calls <= self.failures:
                raise RuntimeError("llama_decode returned -3")
            return {"choices": [{"message": {"content": '{"items": []}'}}]}

        def reset(self):
            self.resets += 1

    monkeypatch.setattr(mod.time, "sleep", lambda s: None)
    summarizer = mod.LlamaCppSummarizer(SummarizationConfig())
    summarizer._llm = FlakyLlm(2)
    assert summarizer.chat("s", "u") == '{"items": []}'
    assert summarizer._llm.calls == 3 and summarizer._llm.resets == 2
    summarizer._llm = FlakyLlm(5)
    with pytest.raises(RuntimeError):
        summarizer._completion(messages=[])
    summarizer._llm = None
