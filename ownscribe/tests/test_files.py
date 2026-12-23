"""Nothing that goes wrong part-way may lose what was there."""
from __future__ import annotations

import json
import os
from pathlib import Path
from unittest import mock

import numpy as np
import pytest
import soundfile as sf

from ownscribe.actions import ActionItem, read_actions, set_done, write_actions
from ownscribe.files import write_json, write_text


def test_a_failed_write_leaves_the_file_as_it_was(tmp_path):
    path = tmp_path / "Summary.md"
    path.write_text("the good one")
    with mock.patch("ownscribe.files.os.replace", side_effect=OSError("disk full")), pytest.raises(OSError):
        write_text(path, "half")
    assert path.read_text() == "the good one"
    assert [p.name for p in tmp_path.iterdir()] == ["Summary.md"]


def test_write_keeps_mode_and_links(tmp_path):
    real, link = tmp_path / "real.json", tmp_path / "link.json"
    real.write_text("{}")
    real.chmod(0o600)
    link.symlink_to(real)
    write_json(link, {"a": "é"})
    assert link.is_symlink() and json.loads(real.read_text()) == {"a": "é"}
    assert real.stat().st_mode & 0o777 == 0o600


def test_a_damaged_file_is_kept(tmp_path):
    path = tmp_path / "actions.json"
    path.write_text('{"items": [{"text": "Send the runb')
    write_actions(tmp_path, [ActionItem("Call the vendor")])
    (copy,) = tmp_path.glob("actions.damaged-*.json")
    assert "Send the runb" in copy.read_text()
    assert [i.text for i in read_actions(tmp_path)] == ["Call the vendor"]
    write_actions(tmp_path, [ActionItem("Call the vendor")])
    assert len(list(tmp_path.glob("*.damaged-*"))) == 1


def test_a_list_that_cannot_be_opened_is_not_replaced(tmp_path):
    write_actions(tmp_path, [ActionItem("Send the runbook")])
    before = (tmp_path / "actions.json").read_text()
    real = Path.read_text

    def refuse(self, *args, **kwargs):
        if self.name == "actions.json":
            raise PermissionError("no")
        return real(self, *args, **kwargs)

    with mock.patch.object(Path, "read_text", refuse):
        assert read_actions(tmp_path) == []  # to show: nothing
        with pytest.raises(OSError):
            write_actions(tmp_path, [ActionItem("Call the vendor")])
    assert (tmp_path / "actions.json").read_text() == before


def test_items_without_an_id_keep_the_same_one(tmp_path):
    (tmp_path / "actions.json").write_text(json.dumps({"items": [{"text": "Send it"}, {"text": "Send it"}]}))
    first = [i.id for i in read_actions(tmp_path)]
    assert first == [i.id for i in read_actions(tmp_path)] and len(set(first)) == 2
    assert set_done(tmp_path, first[1])
    assert [i.done for i in read_actions(tmp_path)] == [False, True]


def test_remembered_voices_survive_a_damaged_file(tmp_path):
    from ownscribe.speakers.library import VoiceLibrary

    path = tmp_path / "voices.json"
    path.write_text('{"people": [{"name": "Dana"')
    library = VoiceLibrary(path)
    library.add("Ana", np.ones(4, "float32"))
    library.save()
    (copy,) = tmp_path.glob("voices.damaged-*.json")
    assert "Dana" in copy.read_text() and VoiceLibrary(path).names == ["Ana"]
    with mock.patch.object(Path, "read_text", side_effect=PermissionError("no")):
        blocked = VoiceLibrary(path)
    blocked.add("Bo", np.ones(4, "float32"))
    with pytest.raises(OSError):
        blocked.save()
    assert VoiceLibrary(path).names == ["Ana"]
    blocked.forget_all()  # forgetting everyone means the copies too
    blocked.save()
    assert VoiceLibrary(path).names == [] and not list(tmp_path.glob("*.damaged-*"))


def test_remembered_names_count_as_known(tmp_path, monkeypatch):
    from ownscribe.speakers.clues import _known_names
    from ownscribe.speakers.library import VoiceLibrary

    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path))
    library = VoiceLibrary()
    library.add("Bo Li", np.ones(4, "float32"))
    library.save()
    assert {"Bo", "Li"} <= _known_names(tmp_path)


def test_corrections_leave_links_alone(tmp_path):
    from ownscribe.correct import _walk, pattern

    data = {"items": [{"id": "Teh1", "text": "Teh plan", "blocked_by": "2026-12-01 Tue 09.00 – Teh call|Teh1"}]}
    fixed, count = _walk(data, pattern("Teh"), r"The\1")
    item = fixed["items"][0]
    assert count == 1 and item["text"] == r"The\1 plan"
    assert item["id"] == "Teh1" and item["blocked_by"] == data["items"][0]["blocked_by"]


def test_an_empty_summary_does_not_replace_the_one_there(tmp_path):
    import click

    from ownscribe.config import Config
    from ownscribe.pipeline import run_summarize

    (tmp_path / "Transcript.md").write_text("# Transcript\n\n**Me** [00:01]\nHello there.\n")
    (tmp_path / "Summary.md").write_text("# Meeting Summary\n\nGood.\n")
    model = mock.MagicMock()
    model.summarize.return_value = "  \n"
    with pytest.raises(click.ClickException):
        run_summarize(Config(), str(tmp_path / "Transcript.md"), keep_title=True, summarizer=model)
    assert "Good." in (tmp_path / "Summary.md").read_text()


# -- Removing part of a call -----------------------------------------------------------------


@pytest.mark.parametrize("subtype", ["FLOAT", "PCM_16", "PCM_24"])
def test_removed_audio_is_silent_in_every_track(tmp_path, subtype):
    from ownscribe.transcript_edit import cut_range

    rate = 8000
    samples = (0.4 * np.sin(np.arange(rate * 25) * 0.1)).astype("float32")
    names = ["recording.wav", "recording.me.wav", "recording.them.wav"]
    for name in names:
        sf.write(tmp_path / name, samples, rate, subtype=subtype)
    before, _ = sf.read(tmp_path / names[0], dtype="float64")
    (tmp_path / "Transcript.md").write_text("# Transcript\n\n**Me** [00:09]\nOff the record.\n")
    done = cut_range(tmp_path, 9, 21)
    assert done["audio_silenced"] and done["audio_left"] == [] and set(names) <= set(done["files"])
    for name in names:
        after, _ = sf.read(tmp_path / name, dtype="float64")
        assert sf.info(tmp_path / name).subtype == subtype and len(after) == len(before)
        assert not after[9 * rate : 21 * rate].any()
        kept = np.r_[0 : 9 * rate, 21 * rate : 25 * rate]
        assert (after[kept] == before[kept]).all()


def test_audio_that_cannot_be_silenced_is_reported(tmp_path):
    from click.testing import CliRunner

    from ownscribe.cli import cli

    (tmp_path / "Transcript.md").write_text("# Transcript\n\n**Me** [00:09]\nOff the record.\n")
    (tmp_path / "recording.wav").write_bytes(b"not audio")
    result = CliRunner().invoke(cli, ["cut", str(tmp_path), "0:05", "0:20"])
    assert result.exit_code == 1 and "can still be heard" in result.output and "recording.wav" in result.output
    assert "Off the record" not in (tmp_path / "Transcript.md").read_text()


# -- Joining a call recorded in two pieces ------------------------------------------------------


def test_join_audio_keeps_format_and_tracks_in_step(tmp_path, monkeypatch):
    from ownscribe.merge import merge_recordings

    monkeypatch.setattr(Path, "home", lambda: tmp_path / "home")
    first, second = tmp_path / "2026-12-03 Thu 10.30 – NRC", tmp_path / "2026-12-03 Thu 10.39 – NRC"
    for folder, seconds, level in ((first, 3, 0.1), (second, 2, 0.5)):
        folder.mkdir()
        (folder / "Transcript.md").write_text("# Transcript\n\n**Me** [00:01]\nHi.\n")
        sf.write(folder / "recording.wav", np.full(8000 * seconds, level, "float32"), 8000, subtype="FLOAT")
        sf.write(folder / "recording.me.wav", np.full(8000 * seconds - 4000, level, "float32"), 8000, subtype="FLOAT")
    (first / "actions.json").write_text(json.dumps({"items": [
        {"id": "x", "text": "Ship", "blocked_by": f"{second.name}|7"}]}))
    (second / "actions.json").write_text(json.dumps({"items": [{"id": "7", "text": "Test"}]}))
    merge_recordings(first, second, tmp_path)
    joined, _ = sf.read(first / "recording.wav", dtype="float32")
    assert len(joined) == 8000 * 5 and joined[8000 * 3 - 1] < 0.2 < joined[8000 * 3]
    assert sf.info(first / "recording.wav").subtype == "FLOAT"
    mine, _ = sf.read(first / "recording.me.wav", dtype="float32")
    assert mine[8000 * 3 - 1] == 0 and mine[8000 * 3] == 0.5  # the second part starts at the same place
    items = {i.text: i for i in read_actions(first)}
    assert items["Test"].id == "b7" and items["Ship"].blocked_by == f"{first.name}|b7"


def test_a_failed_join_leaves_the_first_recording(tmp_path):
    from ownscribe.merge import _join_audio

    a, b = tmp_path / "a.wav", tmp_path / "b.wav"
    sf.write(a, np.zeros(8000, "float32"), 8000)
    b.write_bytes(b"not audio")
    before = a.read_bytes()
    assert _join_audio(a, b) is None
    assert a.read_bytes() == before and len(os.listdir(tmp_path)) == 2


def test_a_mistake_in_the_settings_does_not_stop_a_recording(tmp_path, monkeypatch):
    from click.testing import CliRunner

    from ownscribe.cli import cli

    path = tmp_path / "config.toml"
    path.write_text("[output]\ndir = \"~/x\ny\n")
    monkeypatch.setattr("ownscribe.config.CONFIG_PATH", path)
    result = CliRunner().invoke(cli, ["actions", "list"])
    assert result.exit_code == 1 and "has a mistake in it" in result.output
    with mock.patch("ownscribe.pipeline.run_pipeline") as run:
        result = CliRunner().invoke(cli, [])
    run.assert_called_once()
    assert result.exit_code == 0 and "standard settings" in result.output
