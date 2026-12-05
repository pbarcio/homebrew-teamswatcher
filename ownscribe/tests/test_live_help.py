from __future__ import annotations

import json
from datetime import datetime
from unittest import mock

import pytest
from click.testing import CliRunner

from ownscribe.meeting_qa import LIVE_TASKS, live_question
from ownscribe.output.markdown import format_transcript
from ownscribe.recall import live_words, recall
from ownscribe.transcription.models import Segment, TranscriptResult


def test_live_questions():
    assert live_question("catchup") == LIVE_TASKS["catchup"]
    assert "since [12:30]" in live_question("since", " 12:30 ")
    assert '"Can you send the slides?"' in live_question("reply", "Can you send the slides?")
    with pytest.raises(ValueError):
        live_question("nonsense")


def test_ask_live_uses_task(monkeypatch):
    from ownscribe import meeting_qa
    from ownscribe.config import Config

    prompts = []
    monkeypatch.setattr(meeting_qa, "_answer", lambda config, out, system, prompt, summarizer=None:
                        prompts.append(prompt) or "1. When is go-live?")
    status = meeting_qa.ask_live(Config(), "", "[0:05] Them: Hello.", as_json=True, task="suggest")
    assert status == 0
    assert "Suggest three short, useful questions" in prompts[0]


def _meeting(root, name, segments):
    folder = root / "2026" / "2026-11 November" / name
    folder.mkdir(parents=True)
    result = TranscriptResult(segments=[Segment(text=t, start=i * 10.0, end=i * 10.0 + 9, speaker=s)
                                        for i, (s, t) in enumerate(segments)])
    (folder / "Transcript.md").write_text(format_transcript(result))
    return folder


@pytest.fixture
def library(tmp_path):
    cutover = _meeting(tmp_path, "2026-11-20 Fri 10.00 – Vendor sync", [
        ("Sarah", "The cutover needs the final reconciliation extract from Northwind."),
        ("Alex", "The aging report is still slow in the cutover rehearsal."),
    ])
    _meeting(tmp_path, "2026-11-21 Sat 09.00 – Lunch plans", [
        ("Dev", "Pizza or tacos on Friday? I think tacos."),
        ("Alex", "Tacos sound good to me."),
    ])
    for day in range(10, 18):
        _meeting(tmp_path, f"2026-11-{day} Tue 09.00 – Standup {day}", [
            ("Dev", "Yesterday I worked on tickets and reviews."),
            ("Alex", "Today I'm doing reviews and some testing."),
        ])
    return tmp_path, cutover


def test_live_words_drop_stamps_and_filler():
    words = live_words("[1:05] Them: Yeah, so the cutover extract is late. (→ translated words)\n"
                       "[1:09] Alex: Okay, I think the Northwind cutover can wait.")
    assert words["cutov"] == 2 or words.get("cutover") == 2
    assert not any(w.startswith("yeah") or w.startswith("think") or w.startswith("translat") for w in words)


def test_recall_finds_the_related_meeting(library):
    root, cutover = library
    live = ("[12:00] Them: Where are we on the Northwind cutover?\n"
            "[12:10] Alex: The reconciliation extract should be ready, but the aging report is slow.")
    found = recall(root, live, now=datetime(2026, 12, 4))
    assert [f["title"] for f in found] == ["Vendor sync"]
    assert found[0]["folder"] == str(cutover) and found[0]["start"] == 0.0
    assert "cutover" in found[0]["text"]
    # Left out on request, too old, or nothing distinctive said: nothing.
    assert recall(root, live, exclude=cutover, now=datetime(2026, 12, 4)) == []
    assert recall(root, live, now=datetime(2027, 12, 4)) == []
    assert recall(root, "[0:01] Them: Okay, yeah, thanks everyone.", now=datetime(2026, 12, 4)) == []


def test_recall_cli(library, tmp_path_factory):
    from ownscribe.cli import cli
    from ownscribe.config import Config

    root, _ = library
    text = tmp_path_factory.mktemp("live") / "live.txt"
    text.write_text("[3:00] Them: Is the Northwind cutover extract ready? The aging report worries me.")
    config = Config()
    config.output.dir = str(root)
    with mock.patch("ownscribe.cli.Config.load", return_value=config), \
         mock.patch("ownscribe.recall.datetime") as clock:
        clock.now.return_value = datetime(2026, 12, 4)
        out = CliRunner().invoke(cli, ["recall", "--text-file", str(text), "--json"])
    assert out.exit_code == 0, out.output
    assert json.loads(out.output)[0]["title"] == "Vendor sync"
