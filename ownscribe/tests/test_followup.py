from __future__ import annotations

import json
from unittest.mock import patch

import pytest
from click.testing import CliRunner

from ownscribe.actions import ActionItem, write_actions
from ownscribe.followup import (
    FOLLOWUP_FILE,
    FollowUp,
    draft_followup,
    notes_for_followup,
    parse_followup,
    people_in,
    read_followup,
    write_followup,
)
from ownscribe.meeting_info import read_info, update_info
from ownscribe.summarization.prompts import pick_template, resolve_template, template_choices


class FakeModel:
    context_size = 32768

    def __init__(self, reply):
        self.reply = reply
        self.calls = []

    def _input_budget(self, system, template):
        return 20000

    def count_tokens(self, text):
        return len(text) // 4

    def chat(self, system, prompt, json_mode=False, json_schema=None):
        self.calls.append((system, prompt))
        return self.reply

    def close(self):
        pass


# -- templates ---------------------------------------------------------------------------


class TestPickTemplate:
    def test_configured_template_wins(self):
        assert pick_template("Weekly 1:1 with Sarah", "lecture") == "lecture"

    def test_auto_and_empty_pick_from_title(self):
        assert pick_template("1:1 Sarah / Pierce", "") == "one-on-one"
        assert pick_template("Sarah one-on-one", "auto") == "one-on-one"
        assert pick_template("Daily stand-up", "") == "standup"
        assert pick_template("Acme vendor kickoff", "") == "client"
        assert pick_template("Go-live check-in", "") == "project"
        assert pick_template("Lunch chat", "") == "meeting"
        assert pick_template(None, "") == "meeting"

    def test_words_not_parts_of_words(self):
        assert pick_template("Statistics workshop", "") == "meeting"  # not "status"

    def test_user_template_match_first(self):
        class T:
            match = "design review"
        assert pick_template("Q4 design review", "", {"design": T()}) == "design"

    def test_bad_user_pattern_is_ignored(self):
        class T:
            match = "(unclosed"
        assert pick_template("Go-live check-in", "", {"broken": T()}) == "project"

    def test_every_meeting_template_asks_for_open_questions_or_blockers(self):
        for name in ("meeting", "one-on-one", "client", "project"):
            _, prompt = resolve_template(name)
            assert "## Open Questions" in prompt, name
        _, standup = resolve_template("standup")
        assert "## Blockers" in standup

    def test_choices_include_user_templates(self):
        class T:
            match = ""
        names = [c["name"] for c in template_choices({"design": T()})]
        assert names[0] == "meeting" and "design" in names
        assert {"name": "one-on-one", "label": "One-on-one"} in template_choices()


def test_summarize_uses_override_template():
    from ownscribe.summarization.base import Summarizer

    class S(Summarizer):
        def __init__(self):
            from ownscribe.config import SummarizationConfig

            self._config = SummarizationConfig(template="meeting")
            self._templates = {}
            self.prompts = []

        context_size = 32768

        def count_tokens(self, text):
            return len(text) // 4

        def completion_reserve(self):
            return 1000

        def _complete(self, system, prompt):
            self.prompts.append(prompt)
            return "ok"

        def chat(self, system_prompt, user_prompt, json_mode=False, json_schema=None):
            return ""

        def is_available(self):
            return True

        def generate_title(self, summary):
            return ""

    s = S()
    s.summarize("Sarah: hi", template="standup")
    assert "## By Person" in s.prompts[0]


# -- follow-up ---------------------------------------------------------------------------


class TestParse:
    def test_subject_and_body(self):
        f = parse_followup("Subject: Spec handoff: next steps\n\nHi Sarah,\n\nThanks.")
        assert f.subject == "Spec handoff: next steps"
        assert f.body.startswith("Hi Sarah")

    def test_bold_subject_think_tags_and_fence(self):
        f = parse_followup("<think>hmm</think>```\n**Subject:** Recap\n\nHello\n```")
        assert (f.subject, f.body) == ("Recap", "Hello")

    def test_no_subject_uses_default(self):
        f = parse_followup("Hi all, thanks.", default_subject="Spec handoff")
        assert (f.subject, f.body) == ("Spec handoff", "Hi all, thanks.")

    def test_empty(self):
        assert parse_followup("") is None
        assert parse_followup("Subject: only") is None


def test_round_trip(tmp_path):
    write_followup(tmp_path, FollowUp("Recap", "Hi,\n\nThanks,"))
    assert (tmp_path / FOLLOWUP_FILE).read_text().startswith("Subject: Recap\n\n")
    assert read_followup(tmp_path) == FollowUp("Recap", "Hi,\n\nThanks,")
    assert read_followup(tmp_path / "missing") is None


def test_notes_prefer_summary_and_actions():
    items = [ActionItem("Send the runbook", owner="Sarah", due="Friday"), ActionItem("Book the room")]
    notes = notes_for_followup("# Meeting Summary\n\n## Summary\nWe met.", items, "Them: hi")
    assert notes.startswith("## Summary")
    assert "- Sarah: Send the runbook (by Friday)" in notes and "- Book the room" in notes
    assert "Them: hi" not in notes
    assert notes_for_followup("", None, "Them: hi") == "Transcript:\nThem: hi"
    assert notes_for_followup("", None, "") == ""


def test_draft_passes_people_and_style():
    model = FakeModel("Subject: Recap\n\nHi Sarah,\n\nThanks,")
    f = draft_followup(model, notes="## Summary\nWe met.", title="Spec handoff", me="Pierce",
                       people=["Pierce", "Sarah"], style="shorter")
    assert f.subject == "Recap"
    system, prompt = model.calls[0]
    assert "Pierce" in system
    assert "People: Sarah" in prompt and "Meeting: Spec handoff" in prompt
    assert "under 70 words" in prompt and "We met." in prompt
    assert draft_followup(model, notes="  ", title="x", me="Pierce", people=[]) is None


def test_people_in_record():
    record = {"speakers": [
        {"label": "Sarah", "named": True}, {"label": "Speaker 2", "named": False},
        {"label": "Them", "named": True}, {"label": "Pierce", "named": True},
    ]}
    assert people_in(record, "Pierce") == ["Pierce", "Sarah"]
    assert people_in(None, "Pierce") == ["Pierce"]


def test_meeting_info(tmp_path):
    update_info(tmp_path, template="project")
    update_info(tmp_path, chapters=2)
    assert read_info(tmp_path) == {"version": 1, "template": "project", "chapters": 2}
    update_info(tmp_path, chapters=None)
    assert "chapters" not in read_info(tmp_path)
    assert read_info(tmp_path / "nope") == {}


# -- CLI ---------------------------------------------------------------------------------


def _folder(tmp_path):
    folder = tmp_path / "2026-10-19 Mon 14.05 – Spec handoff"
    folder.mkdir()
    (folder / "Summary.md").write_text("# Meeting Summary\n\n## Summary\nWe agreed the plan.\n")
    (folder / "Transcript.md").write_text("# Transcript\n\n**Them** [0:01]\nhello\n")
    write_actions(folder, [ActionItem("Send the format", owner="Sarah")])
    return folder


def _invoke(args, model):
    from ownscribe.cli import cli

    with patch("ownscribe.summarization.create_summarizer", return_value=model), \
         patch("ownscribe.summarization.model_is_cached", return_value=True):
        return CliRunner().invoke(cli, args)


def test_cli_followup_json(tmp_path):
    folder = _folder(tmp_path)
    model = FakeModel("Subject: Spec handoff recap\n\nHi Sarah,\n\nThanks,")
    result = _invoke(["followup", str(folder), "--style", "formal", "--json"], model)
    assert result.exit_code == 0, result.output
    data = json.loads(result.output)
    assert data["subject"] == "Spec handoff recap"
    assert (folder / FOLLOWUP_FILE).is_file()
    prompt = model.calls[0][1]
    assert "Meeting: Spec handoff" in prompt and "formal" in prompt and "Sarah: Send the format" in prompt


def test_cli_followup_needs_something(tmp_path):
    empty = tmp_path / "2026-10-19 Mon 14.05 – Empty"
    empty.mkdir()
    result = _invoke(["followup", str(empty)], FakeModel(""))
    assert result.exit_code != 0
    assert "no summary or transcript" in result.output


def test_cli_templates_json():
    from ownscribe.cli import cli

    result = CliRunner().invoke(cli, ["templates", "--json"])
    assert result.exit_code == 0
    assert json.loads(result.output)[0] == {"name": "meeting", "label": "General meeting"}


# -- pipeline ----------------------------------------------------------------------------


def test_resummarize_keeps_title_picks_template_and_updates_notes(tmp_path):
    from unittest import mock

    from ownscribe.config import Config
    from ownscribe.pipeline import run_summarize

    folder = tmp_path / "out" / "2026" / "2026-10 October" / "2026-10-19 Mon 14.05 – Daily stand-up"
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text("# Transcript\n\n**Them** [0:01]\nhello\n")
    (folder / "Summary.md").write_text("# Meeting Summary\n\n## Summary\nOld text.\n")
    notes = "---\ntitle: x\n---\n\n# Daily stand-up\n\n## Summary\nOld text.\n\n## Transcript\n"
    (folder / "Notes.md").write_text(notes)

    config = Config()
    config.output.dir = str(tmp_path / "out")
    summarizer = mock.MagicMock()
    summarizer.is_available.return_value = True
    summarizer.summarize.return_value = "## Summary\nNew text."
    with mock.patch("ownscribe.pipeline.create_summarizer", return_value=summarizer), \
         mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"):
        run_summarize(config, str(folder / "Transcript.md"), keep_title=True)

    assert summarizer.summarize.call_args.kwargs["template"] == "standup"
    summarizer.generate_title.assert_not_called()
    assert folder.is_dir()  # not renamed
    assert "New text." in (folder / "Notes.md").read_text()
    assert "Old text." not in (folder / "Notes.md").read_text()
    assert read_info(folder)["template"] == "standup"



@pytest.mark.real_actions
def test_actions_session_also_drafts_followup(tmp_path, monkeypatch):
    from ownscribe import pipeline
    from ownscribe.config import Config
    from ownscribe.speakers.assign import SpeakerInfo
    from ownscribe.transcription.models import Segment, TranscriptResult

    folder = tmp_path / "2026-10-19 Mon 14.05 – Spec handoff"
    folder.mkdir()
    replies = iter([
        json.dumps({"items": [{"task": "Send the format", "owner": "Sarah", "due": "Friday",
                               "due_date": None, "at": "0:05"}]}),
        "Subject: Spec handoff recap\n\nHi Sarah,\n\nThanks,",
    ])

    class Model(FakeModel):
        def is_available(self):
            return True

        def chat(self, system, prompt, json_mode=False, json_schema=None):
            self.calls.append((system, prompt))
            return next(replies)

    model = Model("")
    monkeypatch.setattr(pipeline, "create_summarizer", lambda config: model)
    monkeypatch.setattr("ownscribe.summarization.model_is_cached", lambda name: True)
    config = Config()
    config.speakers.me = "Pierce"
    result = TranscriptResult(segments=[Segment(text="Sarah, send the format by Friday.", start=5, end=8,
                                                speaker="Pierce")])
    count = pipeline._extract_actions(config, result, folder, summary="## Summary\nWe met.",
                                      title="Spec handoff",
                                      speakers=[SpeakerInfo(label="Sarah", named=True),
                                                SpeakerInfo(label="Speaker 2")])
    assert count == 1
    assert read_followup(folder).subject == "Spec handoff recap"
    prompt = model.calls[1][1]
    assert "People: Sarah" in prompt and "Sarah: Send the format (by Friday)" in prompt


@pytest.mark.real_actions
def test_no_followup_without_summary_or_when_off(tmp_path, monkeypatch):
    from ownscribe import pipeline
    from ownscribe.config import Config
    from ownscribe.transcription.models import TranscriptResult

    called = []
    monkeypatch.setattr(pipeline, "create_summarizer", lambda config: called.append(1))
    config = Config()
    config.export.action_items = False
    config.export.chapters = False
    assert pipeline._extract_actions(config, TranscriptResult(segments=[]), tmp_path, summary=None) == 0
    config.export.followup_email = False
    assert pipeline._extract_actions(config, TranscriptResult(segments=[]), tmp_path, summary="x") == 0
    assert called == []


def test_detailed_followup_uses_transcript_and_chapters():
    from ownscribe.chapters import Chapter
    from ownscribe.followup import compact_transcript, draft_followup, notes_for_followup

    transcript = "# Transcript\n\n**Duration:** 5:00\n\n**Ana** [00:05]\nThe cutover moves.\n[00:09] To the 9th.\n"
    compact = compact_transcript(transcript)
    assert compact == "Ana: The cutover moves. To the 9th."
    notes = notes_for_followup("# Meeting Summary\n\n- Cutover moved.", None, compact,
                               [Chapter(0, "Cutover date", "Moved to the 9th")], detailed=True)
    assert "Topics, in order:\n- Cutover date: Moved to the 9th" in notes and "Ana: The cutover" in notes

    class Model:
        def _input_budget(self, system, template):
            return 10000

        def count_tokens(self, text):
            return len(text) // 4

        def chat(self, system, prompt):
            self.seen = (system, prompt)
            return "Subject: Cutover\n\nHi Ana,\n\nDetails.\n\nThanks,"

    model = Model()
    email = draft_followup(model, notes=notes, title="Sync", me="Pierce", people=["Ana"], style="detailed")
    assert email.subject == "Cutover"
    assert "thorough" in model.seen[0] and "**Discussion**" in model.seen[1]
