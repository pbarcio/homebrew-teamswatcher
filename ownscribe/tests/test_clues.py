from __future__ import annotations

import json

from ownscribe.speakers.clues import (
    Turn,
    apply_clues,
    condensed_for_names,
    find_clues,
    parse_transcript,
    undo_auto,
    weigh,
)


def T(speaker, start, text):
    return Turn(speaker, start, text)


def test_addressed_then_answered():
    turns = [T("Pierce", 0, "Okay, the labels are done. Hey Mike, can you check the printer?"),
             T("Speaker 2", 5, "Yes, I'll look now.")]
    clues = find_clues(turns, {"Speaker 2"}, me="Pierce")
    assert [(c.speaker, c.name, c.kind) for c in clues] == [("Speaker 2", "Mike", "addressed")]
    assert "Hey Mike" in clues[0].text


def test_name_at_end_and_places_ignored():
    turns = [T("Pierce", 0, "That works for me, Priya?"), T("Speaker 1", 3, "Sure."),
             T("Pierce", 9, "I grew up in Detroit, Michigan."), T("Speaker 1", 12, "Nice.")]
    names = [c.name for c in find_clues(turns, {"Speaker 1"}, me="Pierce")]
    assert names == ["Priya"]


def test_introduction_and_common_words_are_not_names():
    turns = [T("Speaker 3", 0, "Hi everyone, this is Sarah from finance."),
             T("Pierce", 4, "Thanks, Everyone. Okay, Monday then?"), T("Speaker 3", 6, "Yes.")]
    clues = find_clues(turns, {"Speaker 3"}, me="Pierce")
    assert [(c.name, c.kind) for c in clues] == [("Sarah", "introduced")]


def test_one_clue_suggests_two_lines_name():
    one = find_clues([T("Pierce", 0, "Hey Mike, thoughts?"), T("Speaker 2", 2, "Fine.")], {"Speaker 2"})
    assert weigh(one)[0].auto is False
    two = one + find_clues([T("Pierce", 30, "Thanks, Mike."), T("Speaker 2", 32, "Sure.")], {"Speaker 2"})
    verdict = weigh(two)[0]
    assert (verdict.name, verdict.lines, verdict.auto) == ("Mike", 2, True)


def test_same_name_two_speakers_is_not_automatic():
    clues = find_clues([T("Pierce", 0, "Hey Mike, ok?"), T("Speaker 1", 2, "Yes."),
                        T("Pierce", 9, "Thanks, Mike."), T("Speaker 2", 11, "Sure."),
                        T("Pierce", 19, "Hey Mike, and?"), T("Speaker 1", 21, "Done."),
                        T("Pierce", 29, "Right, Mike?"), T("Speaker 2", 31, "Yep.")], {"Speaker 1", "Speaker 2"})
    verdicts = weigh(clues)
    assert len(verdicts) == 1 and verdicts[0].auto is False
    assert weigh(clues, taken={"Mike"})[0].auto is False


def test_parse_transcript():
    md = ("# Transcript\n\n**Duration:** 01:00  \n\n**Pierce** [00:00]\nHey Mike,\n[00:02] can you?\n\n"
          "**Speaker 2** [00:05]\nYes.\n")
    turns = parse_transcript(md)
    assert [(t.speaker, t.start, t.text) for t in turns] == [
        ("Pierce", 0, "Hey Mike, can you?"), ("Speaker 2", 5, "Yes.")]


def _folder(tmp_path):
    folder = tmp_path / "2026-12-04 Fri 10.00 – Sync"
    folder.mkdir()
    (folder / "Transcript.md").write_text(
        "# Transcript\n\n**Pierce** [00:00]\nHey Mike, can you send it?\n\n**Speaker 2** [00:04]\nSure.\n\n"
        "**Pierce** [00:10]\nThanks, Mike.\n\n**Speaker 2** [00:12]\nNo problem.\n")
    (folder / "speakers.json").write_text(json.dumps({"version": 1, "me": "Pierce", "them": "Them", "speakers": [
        {"label": "Speaker 2", "seconds": 4, "named": False}]}))
    return folder


def test_apply_names_and_undo(tmp_path, monkeypatch):
    monkeypatch.setattr("ownscribe.speakers.clues._known_names", lambda folder: set())
    folder = _folder(tmp_path)
    done = apply_clues(folder)
    assert done["named"] == {"Speaker 2": "Mike"}
    record = json.loads((folder / "speakers.json").read_text())
    mike = record["speakers"][0]
    assert mike["label"] == "Mike" and mike["named"] and mike["auto_named"] and mike["clue_count"] == 2
    assert "**Mike** [00:04]" in (folder / "Transcript.md").read_text()

    assert undo_auto(folder, "Mike")
    record = json.loads((folder / "speakers.json").read_text())
    back = record["speakers"][0]
    assert back["label"] == "Speaker 2" and not back["named"] and back["suggestion"] == "Mike" and back["clues"]
    assert "**Speaker 2** [00:04]" in (folder / "Transcript.md").read_text()


def test_suggest_only(tmp_path, monkeypatch):
    monkeypatch.setattr("ownscribe.speakers.clues._known_names", lambda folder: set())
    folder = _folder(tmp_path)
    done = apply_clues(folder, auto=False)
    assert done["named"] == {} and done["suggested"] == {"Speaker 2": "Mike"}
    speaker = json.loads((folder / "speakers.json").read_text())["speakers"][0]
    assert speaker["suggestion"] == "Mike" and speaker["suggestion_source"] == "conversation"
    assert speaker["clues"][0]["said_by"] == "Pierce"


def test_condensed_keeps_late_clues():
    filler = "\n".join(f"Speaker 1: line {i} about the budget" for i in range(2000))
    text = filler + "\nPierce: thanks, Mike.\nSpeaker 2: sure."
    out = condensed_for_names(text, 5000)
    assert "thanks, Mike" in out and len(out) <= 5000
    assert condensed_for_names("short", 100) == "short"
