from __future__ import annotations

import json

from ownscribe.correct import correct, meeting_folders, remember


def _meeting(root):
    folder = root / "2026" / "2026-11 November" / "2026-11-30 Mon 11.03 – Teams NRC"
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text("**Robin** [00:05]\nWill rocks covers for me. Will Rocksworth won't.\n")
    (folder / "Summary.md").write_text("- Will  Rocks is the contact.\n")
    (folder / "actions.json").write_text(json.dumps({"items": [{"id": "Will Rocks", "text": "Introduce Will Rocks",
                                                                "owner": "Will Rocks"}]}))
    return folder


def test_correct_everywhere_whole_words(tmp_path):
    folder = _meeting(tmp_path)
    assert meeting_folders(tmp_path) == [folder]
    dry = correct([folder], "Will Rocks", "Will Rox", dry_run=True)
    assert dry["replacements"] == 4 and "rocks" in (folder / "Transcript.md").read_text()
    result = correct([folder], "Will Rocks", "Will Rox")
    assert result == {**dry, "dry_run": False}
    assert (folder / "Transcript.md").read_text() == ("**Robin** [00:05]\nWill Rox covers for me. "
                                                       "Will Rocksworth won't.\n")
    assert "Will Rox is the contact" in (folder / "Summary.md").read_text()
    item = json.loads((folder / "actions.json").read_text())["items"][0]
    assert item == {"id": "Will Rocks", "text": "Introduce Will Rox", "owner": "Will Rox"}  # ids untouched


def test_remember(tmp_path):
    path = tmp_path / "config.toml"
    path.write_text('[transcription]\ninitial_prompt = "ACWM, Tela"\n')
    assert remember(path, "Will Rox") is True
    assert 'initial_prompt = "ACWM, Tela, Will Rox"' in path.read_text()
    assert remember(path, "will rox") is False
