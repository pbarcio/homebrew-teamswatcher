from __future__ import annotations

import json
from pathlib import Path

from ownscribe.merge import merge_recordings, shift_times


def _rec(root, name, body, speakers=None, actions=None):
    folder = root / name
    folder.mkdir()
    (folder / "Transcript.md").write_text("# Transcript\n\n**Language:** en  \n**Duration:** 05:00  \n\n" + body)
    if speakers is not None:
        (folder / "speakers.json").write_text(json.dumps({"me": "Pierce", "them": "Them", "speakers": speakers}))
    if actions is not None:
        (folder / "actions.json").write_text(json.dumps({"items": actions}))
    (folder / "Summary.md").write_text("old")
    return folder


def test_shift_times():
    assert shift_times("**A** [00:10]\n[01:05] hi", 60) == "**A** [01:10]\n[02:05] hi"
    assert shift_times("[59:50]", 20) == "[01:00:10]"


def test_merge(tmp_path, monkeypatch):
    home = tmp_path / "home"
    (home / ".Trash").mkdir(parents=True)
    monkeypatch.setattr(Path, "home", lambda: home)
    a = _rec(tmp_path, "2026-12-03 Thu 10.30 – Meeting join", "**Speaker 1** [00:05]\nHello?\n",
             speakers=[{"label": "Speaker 1", "seconds": 3, "named": False}])
    b = _rec(tmp_path, "2026-12-03 Thu 10.39 – Teams NRC",
             "**Speaker 1** [00:02]\nOkay let's start.\n\n**Pierce** [00:10]\nSure.\n",
             speakers=[{"label": "Speaker 1", "seconds": 60, "named": False},
                       {"label": "Ana", "seconds": 30, "named": True}],
             actions=[{"id": "1", "text": "Send file", "owner": "Speaker 1", "at": 12.0}])
    folder = merge_recordings(b, a)  # either order
    assert folder == a.resolve()
    text = (a / "Transcript.md").read_text()
    assert "**Language:** en" in text and "**Duration:** 14:00" in text
    assert "**Speaker 1** [00:05]" in text and "**Speaker 2** [09:02]" in text and "**Pierce** [09:10]" in text
    labels = [s["label"] for s in json.loads((a / "speakers.json").read_text())["speakers"]]
    assert labels == ["Speaker 1", "Speaker 2", "Ana"]
    item = json.loads((a / "actions.json").read_text())["items"][0]
    assert item["owner"] == "Speaker 2" and item["at"] == 552.0 and item["id"] == "b1"
    assert not (a / "Summary.md").exists()
    assert not b.exists() and (home / ".Trash" / b.name).exists()
