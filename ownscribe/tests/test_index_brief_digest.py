from __future__ import annotations

import json
from datetime import date
from pathlib import Path
from unittest import mock

import pytest
from click.testing import CliRunner

from ownscribe.actions import ActionItem, write_actions
from ownscribe.briefing import brief, brief_markdown, digest, digest_markdown, week_label, week_of
from ownscribe.chapters import Chapter, write_chapters
from ownscribe.config import Config
from ownscribe.meetings_index import build_index, same_series, series_key, summary_section
from ownscribe.output.markdown import format_transcript
from ownscribe.transcription.models import Segment, TranscriptResult

SUMMARY = """## Summary
We went through the cutover plan.

## Decisions
- **Go-live moves to 15 January.**
- Northwind sends the reconciliation extract.

## Open Questions
- Who signs off the aging report?

## Action Items
- Alex: fix the aging report
"""


def _meeting(root: Path, name: str, lines, summary: str = "", actions=(), chapters=()) -> Path:
    month = name[:7]
    folder = root / name[:4] / f"{month} {date.fromisoformat(name[:10]).strftime('%B')}" / name
    folder.mkdir(parents=True)
    result = TranscriptResult(segments=[Segment(text=t, start=i * 60.0, end=i * 60.0 + 50, speaker=s)
                                        for i, (s, t) in enumerate(lines)])
    (folder / "Transcript.md").write_text(format_transcript(result))
    if summary:
        (folder / "Summary.md").write_text(summary)
    if actions:
        write_actions(folder, list(actions))
    if chapters:
        write_chapters(folder, list(chapters))
    return folder


@pytest.fixture
def library(tmp_path):
    root = tmp_path / "Meetings"
    _meeting(root, "2026-11-26 Thu 10.00 – Cutover sync 26 Nov", [
        ("Sarah", "Last week we agreed the plan."),
        ("Me", "Fine by me."),
    ], summary="## Decisions\n- Keep the old plan.\n\n## Open Questions\n- None.\n",
        actions=[ActionItem("Book the rehearsal", owner="Sarah", done=True)])
    _meeting(root, "2026-12-03 Thu 10.00 – Cutover sync 3 Dec", [
        ("Sarah", "Go-live moves to 15 January, everyone agreed."),
        ("Alex", "The reconciliation extract comes from Northwind."),
        ("Speaker 3", "Who signs off the aging report?"),
        ("Me", "I'll check."),
    ], summary=SUMMARY,
        actions=[ActionItem("Fix the aging report", owner="Alex", due="Friday"),
                 ActionItem("Send notes", owner="Me", done=True)],
        chapters=[Chapter(0, "Go-live date"), Chapter(120, "Aging report")])
    _meeting(root, "2026-12-04 Fri 09.00 – Lunch plans", [("Dev", "Tacos on Friday.")])
    return root


def test_summary_section():
    assert summary_section(SUMMARY, ("decisions",)) == [
        "Go-live moves to 15 January.", "Northwind sends the reconciliation extract."]
    assert summary_section(SUMMARY, ("open questions",)) == ["Who signs off the aging report?"]
    assert summary_section("## Decisions\n- None.\n", ("decisions",)) == []
    assert summary_section("no headings", ("decisions",)) == []


def test_series_key():
    assert series_key("Cutover sync 26 Nov") == series_key("Cutover sync – 3 December 2026") == "cutover sync"
    assert series_key("Weekly sync 10/12") == series_key("Weekly sync (Thursday)") == "weekly sync"
    assert series_key("Q3 review") == "q3 review"


def test_index_reads_meetings_and_caches(library, tmp_path):
    cache = tmp_path / "cache.json"
    entries = build_index(library, cache=cache)
    assert [e.title for e in entries] == ["Lunch plans", "Cutover sync 3 Dec", "Cutover sync 26 Nov"]
    sync = entries[1]
    assert [d.text for d in sync.decisions] == ["Go-live moves to 15 January.",
                                               "Northwind sends the reconciliation extract."]
    assert sync.decisions[0].at == 0.0  # anchored to where it was said
    assert sync.decisions[1].at == 60.0
    assert [q.text for q in sync.questions] == ["Who signs off the aging report?"]
    assert sync.people == ["Sarah", "Alex"]  # not you, not "Speaker 3"
    assert [c["title"] for c in sync.chapters] == ["Go-live date", "Aging report"]
    assert sync.duration == 180.0
    assert entries[2].questions == []  # "None." isn't a question

    # A second build reads from the cache; a changed file is read again.
    with mock.patch("ownscribe.meetings_index.read_meeting", side_effect=AssertionError):
        assert len(build_index(library, cache=cache)) == 3
    summary = Path(sync.folder) / "Summary.md"
    summary.write_text(SUMMARY.replace("15 January", "22 January"))
    again = build_index(library, cache=cache)
    assert again[1].decisions[0].text == "Go-live moves to 22 January."


def test_brief(library, tmp_path):
    entries = build_index(library, cache=tmp_path / "c.json")
    assert same_series(entries, "Cutover sync 10 Dec")[0].title == "Cutover sync 3 Dec"
    b = brief(entries, "Cutover sync 10 Dec")
    assert b["times"] == 2
    assert b["last"]["title"] == "Cutover sync 3 Dec"
    assert [a["text"] for a in b["open_actions"]] == ["Fix the aging report"]
    assert b["topics"] == ["Go-live date", "Aging report"]
    text = brief_markdown(b)
    assert "## Decided last time\n- Go-live moves to 15 January." in text
    assert "Fix the aging report (Alex)" in text
    # Before the 3 Dec meeting, "last time" was 26 Nov; a new title has no brief.
    assert brief(entries, "Cutover sync", before="2026-12-03T10:00")["last"]["title"] == "Cutover sync 26 Nov"
    assert brief(entries, "Board meeting") is None
    assert brief(entries, "Meeting") is None


def test_weeks():
    assert week_of("2026-W49") == date(2026, 11, 30)
    assert week_of("2026-12-04") == date(2026, 11, 30)
    assert week_of(today=date(2026, 12, 6)) == date(2026, 11, 30)
    assert week_label(date(2026, 11, 30)) == "2026-W49"


def test_digest(library, tmp_path):
    d = digest(build_index(library, cache=tmp_path / "c.json"), date(2026, 11, 30))
    assert d["week"] == "2026-W49"
    assert [m["title"] for m in d["meetings"]] == ["Cutover sync 3 Dec", "Lunch plans"]
    assert d["people"][0] == {"name": "Sarah", "meetings": 1}
    assert [a["text"] for a in d["actions_open"]] == ["Fix the aging report"]
    assert [a["text"] for a in d["actions_done"]] == ["Send notes"]
    text = digest_markdown(d)
    assert text.startswith("# Week 49: 30 Nov – 6 Dec 2026")
    assert "- Go-live moves to 15 January. — *Cutover sync 3 Dec*" in text
    assert "Fix the aging report (Alex, Friday)" in text
    empty = digest([], date(2026, 11, 23))
    assert empty["meetings"] == [] and "0 meetings" in digest_markdown(empty)


def test_cli(library, tmp_path, monkeypatch):
    from ownscribe.cli import cli

    monkeypatch.setattr("ownscribe.meetings_index._cache_path", lambda: tmp_path / "c.json")
    config = Config()
    config.output.dir = str(library)
    runner = CliRunner()
    with mock.patch("ownscribe.cli.Config.load", return_value=config):
        index = runner.invoke(cli, ["index", "--json"])
        assert index.exit_code == 0, index.output
        assert len(json.loads(index.output)) == 3

        b = runner.invoke(cli, ["brief", "--title", "Cutover sync 10 Dec", "--json"])
        assert json.loads(b.output)["times"] == 2
        assert "No earlier meetings" in runner.invoke(cli, ["brief", "--title", "Board"]).output

        d = runner.invoke(cli, ["digest", "--week", "2026-W49", "--save", "--json"])
        assert d.exit_code == 0, d.output
        saved = Path(json.loads(d.output)["path"])
        assert saved == library / "Digests" / "2026-W49.md" and saved.read_text().startswith("# Week 49")
        # The digest folder isn't mistaken for a recording.
        assert len(json.loads(runner.invoke(cli, ["index", "--json"]).output)) == 3
        assert runner.invoke(cli, ["digest", "--week", "nope"]).exit_code != 0


# -- In-person meetings and voice memos -----------------------------------------


def test_kind_option_sets_config():
    from ownscribe.cli import cli

    seen = {}

    def run(config, *args, **kwargs):
        seen["kind"] = config.kind

    with mock.patch("ownscribe.cli.Config.load", return_value=Config()), \
         mock.patch("ownscribe.pipeline.run_pipeline", side_effect=run):
        CliRunner().invoke(cli, ["--kind", "memo"])
    assert seen.get("kind") == "memo"


def test_room_and_memo_transcribe_the_mic_only(tmp_path):
    from ownscribe.pipeline import _transcribe

    audio = tmp_path / "recording.wav"
    audio.write_bytes(b"")
    (tmp_path / "recording.me.wav").write_bytes(b"")
    (tmp_path / "recording.them.wav").write_bytes(b"")
    transcriber = mock.Mock()
    for kind in ("room", "memo"):
        transcriber.transcribe.return_value = TranscriptResult(segments=[Segment(text="Hi.", start=0, end=1)])
        config = Config()
        config.kind = kind
        who = config.speakers.them_label if kind == "room" else config.speakers.me_label
        result = _transcribe(config, transcriber, audio)
        assert transcriber.transcribe.call_args[0][0] == tmp_path / "recording.me.wav"
        assert [s.speaker for s in result.segments] == [who]


@pytest.mark.real_voices
def test_split_voices_by_kind(tmp_path):
    from ownscribe.pipeline import _split_voices

    audio = tmp_path / "recording.wav"
    audio.write_bytes(b"")
    result = TranscriptResult(segments=[Segment(text="Hi.", start=0, end=1, speaker="Them")])
    config = Config()
    config.kind = "memo"
    assert _split_voices(config, result, audio) == []
    config.kind = "room"
    with mock.patch("ownscribe.speakers.models.ensure_models", return_value=None), \
         mock.patch("ownscribe.speakers.diarize.find_voices", return_value=[]) as find, \
         mock.patch("ownscribe.speakers.assign.assign_voices", return_value=[]):
        _split_voices(config, result, audio)
    assert find.call_args[0][0] == audio  # no .me.wav: the recording itself


def test_memo_template():
    from ownscribe.summarization.prompts import TEMPLATE_LABELS, TEMPLATES

    assert "## To Do" in TEMPLATES["memo"]["prompt"]
    assert TEMPLATE_LABELS["memo"] == "Voice memo"


# -- Projects, importing files, calendar attendees ---------------------------------


def test_projects(library, tmp_path):
    from ownscribe.projects import assign_projects, load_rules, match_rules, set_project

    rules_file = tmp_path / "projects.json"
    rules_file.write_text(json.dumps({"projects": [{"name": "Food", "keywords": ["lunch"]},
                                                   {"name": "Northwind", "keywords": []}]}))
    rules = load_rules(rules_file)
    assert match_rules("Lunch plans", rules) == "Food"
    assert match_rules("Northwind cutover", rules) == "Northwind"  # no keywords: the name itself
    assert match_rules("Launch plans", rules) == ""

    entries = build_index(library, cache=tmp_path / "c.json")
    old = next(e for e in entries if e.title == "Cutover sync 26 Nov")
    set_project(Path(old.folder), "Migration")
    entries = build_index(library, cache=tmp_path / "c.json")
    assign_projects(entries, rules)
    assert {e.title: e.project for e in entries} == {
        "Lunch plans": "Food", "Cutover sync 3 Dec": "Migration", "Cutover sync 26 Nov": "Migration"}
    # "No project" on purpose stops the series passing it on.
    newer = next(e for e in entries if e.title == "Cutover sync 3 Dec")
    set_project(Path(newer.folder), "")
    entries = build_index(library, cache=tmp_path / "c.json")
    assign_projects(entries, rules)
    assert next(e for e in entries if e.title == "Cutover sync 3 Dec").project == ""


def test_ask_project_filter(library, tmp_path, monkeypatch):
    from ownscribe import meeting_qa

    config = Config()
    config.output.dir = str(library)
    entries = build_index(library, cache=tmp_path / "c.json")
    lunch = {e.folder for e in entries if e.title == "Lunch plans"}
    prepared = meeting_qa.prepare(config, "tacos", 3000, folders=lunch)
    assert prepared.meetings_searched == 1
    assert prepared.passages and all("Tacos" in p.text for p in prepared.passages)


def test_import_file(tmp_path, monkeypatch):
    import subprocess

    from ownscribe import pipeline

    media = tmp_path / "call.m4a"
    media.write_bytes(b"x")
    config = Config()
    config.output.dir = str(tmp_path / "Meetings")
    config.kind = "room"
    seen = {}

    def fake_ffmpeg(cmd, **kwargs):
        Path(cmd[-1]).write_bytes(b"RIFF")
        return subprocess.CompletedProcess(cmd, 0, "", "")

    monkeypatch.setattr("shutil.which", lambda name: "/usr/bin/ffmpeg")
    monkeypatch.setattr(subprocess, "run", fake_ffmpeg)
    monkeypatch.setattr(pipeline, "_do_transcribe_and_summarize",
                        lambda config, audio, out, **kw: seen.update(audio=audio, out=out, **kw))
    from datetime import datetime

    out = pipeline.run_import(config, str(media), title="Vendor demo", started=datetime(2026, 11, 3, 9, 30))
    assert out.parent.name == "2026-11 November" and out.name.startswith("2026-11-03")
    assert seen["audio"].name == "recording.wav" and seen["meeting_title"] == "Vendor demo"
    from ownscribe.meeting_info import read_info

    assert read_info(out) == {**read_info(out), "kind": "room", "imported_from": "call.m4a"}


def test_attendees_from_options(tmp_path, monkeypatch):
    from ownscribe.pipeline import _apply_runtime_options

    options = tmp_path / "options.json"
    options.write_text(json.dumps({"attendees": ["Sarah Lee", " ", 3, "Alex"]}))
    monkeypatch.setenv("OWNSCRIBE_OPTIONS_FILE", str(options))
    assert _apply_runtime_options(Config()).attendees == ["Sarah Lee", "Alex"]
