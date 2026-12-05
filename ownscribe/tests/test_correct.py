from __future__ import annotations

import json

from ownscribe.correct import correct, meeting_folders, remember


def _meeting(root):
    folder = root / "2026" / "2026-11 November" / "2026-11-30 Mon 11.03 – Teams NRC"
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text("**Pierce** [00:05]\nWill socks covers for me. Will Socksworth won't.\n")
    (folder / "Summary.md").write_text("- Will  Socks is the contact.\n")
    (folder / "actions.json").write_text(json.dumps({"items": [{"id": "Will Socks", "text": "Introduce Will Socks",
                                                                "owner": "Will Socks"}]}))
    return folder


def test_correct_everywhere_whole_words(tmp_path):
    folder = _meeting(tmp_path)
    assert meeting_folders(tmp_path) == [folder]
    dry = correct([folder], "Will Socks", "Will Sox", dry_run=True)
    assert dry["replacements"] == 4 and "socks" in (folder / "Transcript.md").read_text()
    result = correct([folder], "Will Socks", "Will Sox")
    assert result == {**dry, "dry_run": False}
    assert (folder / "Transcript.md").read_text() == ("**Pierce** [00:05]\nWill Sox covers for me. "
                                                       "Will Socksworth won't.\n")
    assert "Will Sox is the contact" in (folder / "Summary.md").read_text()
    item = json.loads((folder / "actions.json").read_text())["items"][0]
    assert item == {"id": "Will Socks", "text": "Introduce Will Sox", "owner": "Will Sox"}  # ids untouched


def test_remember(tmp_path):
    path = tmp_path / "config.toml"
    path.write_text('[transcription]\ninitial_prompt = "MAWM, Teva"\n')
    assert remember(path, "Will Sox") is True
    assert 'initial_prompt = "MAWM, Teva, Will Sox"' in path.read_text()
    assert remember(path, "will sox") is False
