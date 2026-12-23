from __future__ import annotations

import json
import wave
from unittest import mock

import pytest
from click.testing import CliRunner

from ownscribe.chapters import Chapter, clean_chapters, extract_chapters, read_chapters, write_chapters
from ownscribe.output.markdown import format_transcript, parse_transcript
from ownscribe.transcript_edit import cut_markdown, cut_notes, cut_range, silence_wav
from ownscribe.transcription.models import Segment, TranscriptResult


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

    def is_available(self):
        return True

    def close(self):
        pass


def _result():
    return TranscriptResult(
        segments=[
            Segment(text="Morning all.", start=3, end=5, speaker="Robin"),
            Segment(text="Budget first.", start=6, end=9, speaker="Robin"),
            Segment(text="We're flat for Q3.", start=10, end=20, speaker="Sarah"),
            Segment(text="Off the record, I'm leaving.", start=21, end=30, speaker="Sarah"),
            Segment(text="Noted.", start=31, end=33, speaker="Robin"),
            Segment(text="Launch next.", start=65, end=70, speaker="Robin", translation="Lanzamiento."),
            Segment(text="It slips a week.", start=71, end=75, speaker="Sarah"),
        ],
        language="en",
        duration=80,
    )


# --- Chapters ---


def test_clean_chapters_orders_dedupes_and_starts_at_first_line():
    items = [
        {"start": "1:05", "title": "Launch date", "gist": "Slips a week."},
        {"start": "0:10", "title": "Budget.", "gist": "Flat."},
        {"start": "0:40", "title": "budget", "gist": ""},
        {"start": "nonsense", "title": "Bad", "gist": ""},
        {"start": "9:00", "title": "After the end", "gist": ""},
        {"start": "0:50", "title": "", "gist": ""},
        "junk",
    ]
    chapters = clean_chapters(items, first=3, last=71)
    assert [(c.start, c.title) for c in chapters] == [(3, "Budget"), (65, "Launch date")]


def test_extract_and_round_trip(tmp_path):
    reply = json.dumps({"chapters": [{"start": "0:03", "title": "Budget", "gist": "Flat for Q3."},
                                     {"start": "1:05", "title": "Launch", "gist": "Slips a week."}]})
    model = FakeModel(reply)
    chapters = extract_chapters(model, _result())
    assert [c.title for c in chapters] == ["Budget", "Launch"]
    assert "[1:11] Sarah: It slips a week." in model.prompts[0]
    write_chapters(tmp_path, chapters)
    assert read_chapters(tmp_path) == chapters
    assert read_chapters(tmp_path / "missing") == []
    with pytest.raises(RuntimeError):
        extract_chapters(FakeModel("not json"), _result())
    assert extract_chapters(FakeModel(reply), TranscriptResult(segments=[])) == []


@pytest.mark.real_actions
def test_pipeline_writes_chapters_with_actions(tmp_path, monkeypatch):
    import ownscribe.pipeline as pipeline
    from ownscribe.config import Config

    calls = []
    model = FakeModel(json.dumps({"items": [], "chapters": [{"start": "0:03", "title": "Budget", "gist": ""}]}))
    monkeypatch.setattr("ownscribe.summarization.model_is_cached", lambda name: True)
    monkeypatch.setattr(pipeline, "create_summarizer", lambda config: model)
    monkeypatch.setattr(pipeline, "_draft_followup", lambda *a, **k: calls.append("followup"))
    config = Config()
    pipeline._extract_actions(config, _result(), tmp_path, summary="Summary.", title="Sync")
    assert [c.title for c in read_chapters(tmp_path)] == ["Budget"]
    assert calls == ["followup"]
    config.export.chapters = False
    (tmp_path / "chapters.json").unlink()
    pipeline._extract_actions(config, _result(), tmp_path, summary="Summary.", title="Sync")
    assert not (tmp_path / "chapters.json").exists()


# --- Cutting part of a transcript ---


def test_cut_removes_lines_and_fixes_headers():
    text = format_transcript(_result(), bookmarks=[22.0])
    cut, removed = cut_markdown(text, 21, 31)
    assert removed == 1
    assert "leaving" not in cut and "★ Bookmark" in cut
    parsed = parse_transcript(cut)
    assert [s.text for s in parsed.segments] == [
        "Morning all.", "Budget first.", "We're flat for Q3.", "Noted.", "Launch next.", "It slips a week."]
    assert parsed.segments[5].speaker == "Sarah"


def test_cut_first_line_of_turn_promotes_next_and_joins_same_speaker():
    text = format_transcript(_result())
    # Remove Sarah's whole turn: Robin's lines on either side join into one turn.
    cut, removed = cut_markdown(text, 10, 31)
    assert removed == 2
    assert cut.count("**Robin**") == 1
    assert [s.text for s in parse_transcript(cut).segments][:2] == ["Morning all.", "Budget first."]
    assert "[00:31] Noted." in cut
    # Remove just the first line of Robin's opening turn: the next line becomes the header.
    cut, _ = cut_markdown(text, 0, 6)
    assert "**Robin** [00:06]\nBudget first." in cut
    # The translation goes with its line.
    cut, _ = cut_markdown(text, 65, 66)
    assert "Lanzamiento" not in cut and "Launch next" not in cut
    assert "**Sarah** [01:11]" in cut


def test_cut_without_speakers_and_nothing_in_range():
    result = TranscriptResult(segments=[Segment("One.", 0, 1), Segment("Two.", 5, 6), Segment("Three.", 9, 10)])
    text = format_transcript(result)
    cut, removed = cut_markdown(text, 5, 6)
    assert removed == 1 and "Two." not in cut and "[00:09] Three." in cut
    assert cut_markdown(text, 100, 200) == (text, 0)


def test_cut_notes_only_touches_transcript_section():
    notes = "# Sync\n\n## Summary\nSarah's leaving at [00:21].\n\n" + format_transcript(_result()).replace(
        "# Transcript", "## Transcript", 1)
    cut, removed = cut_notes(notes, 21, 31)
    assert removed == 1
    assert "Sarah's leaving at [00:21]." in cut and "Off the record" not in cut
    assert cut_notes("# No transcript\n", 0, 10) == ("# No transcript\n", 0)


def _wav(path, seconds=3, rate=8000):
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b"\x01\x02" * (seconds * rate))


def test_silence_wav(tmp_path):
    path = tmp_path / "recording.wav"
    _wav(path)
    assert silence_wav(path, 1, 2)
    with wave.open(str(path), "rb") as w:
        frames = w.readframes(w.getnframes())
    assert len(frames) == 3 * 8000 * 2
    assert frames[: 8000 * 2] == b"\x01\x02" * 8000
    assert frames[8000 * 2 : 16000 * 2] == bytes(16000)
    assert frames[16000 * 2 :] == b"\x01\x02" * 8000
    bad = tmp_path / "recording.flac"
    bad.write_bytes(b"fLaC")
    assert not silence_wav(bad, 0, 1)


def test_cut_range_updates_every_file(tmp_path):
    from ownscribe.meeting_info import read_info

    (tmp_path / "Transcript.md").write_text(format_transcript(_result()))
    (tmp_path / "Notes.md").write_text("# Sync\n\n" + format_transcript(_result()).replace(
        "# Transcript", "## Transcript", 1))
    (tmp_path / "transcript.json").write_text(json.dumps({"segments": [{"start": 21, "text": "Off"},
                                                                       {"start": 31, "text": "Noted."}]}))
    _wav(tmp_path / "recording.wav", seconds=40)
    changed = cut_range(tmp_path, 21, 31)
    assert changed["removed"] == 1 and changed["audio_silenced"]
    assert set(changed["files"]) == {"Transcript.md", "Notes.md", "transcript.json", "recording.wav"}
    for name in ("Transcript.md", "Notes.md", "transcript.json"):
        assert "Off" not in (tmp_path / name).read_text()
    assert read_info(tmp_path)["cuts"] == [[21, 31]]
    assert cut_range(tmp_path, 100, 200, audio=False) == {
        "removed": 0, "audio_silenced": False, "files": [], "audio_left": []}
    with pytest.raises(ValueError):
        cut_range(tmp_path, 10, 5)


def test_cli_cut_and_chapters(tmp_path):
    from ownscribe.cli import cli
    from ownscribe.config import Config

    (tmp_path / "Transcript.md").write_text(format_transcript(_result()))
    runner = CliRunner()
    out = runner.invoke(cli, ["cut", str(tmp_path), "0:21", "31", "--json"])
    assert out.exit_code == 0, out.output
    assert json.loads(out.output)["removed"] == 1
    assert runner.invoke(cli, ["cut", str(tmp_path), "soon", "31"]).exit_code != 0
    assert "Nothing was said" in runner.invoke(cli, ["cut", str(tmp_path), "5:00", "6:00"]).output

    model = FakeModel(json.dumps({"chapters": [{"start": "0:03", "title": "Budget", "gist": "Flat."}]}))
    with mock.patch("ownscribe.cli.Config.load", return_value=Config()), \
         mock.patch("ownscribe.summarization.model_is_cached", return_value=True), \
         mock.patch("ownscribe.summarization.create_summarizer", return_value=model):
        out = runner.invoke(cli, ["chapters", str(tmp_path), "--json"])
    assert out.exit_code == 0, out.output
    assert json.loads(out.output)["chapters"][0]["title"] == "Budget"
    assert read_chapters(tmp_path) == [Chapter(3.0, "Budget", "Flat.")]
