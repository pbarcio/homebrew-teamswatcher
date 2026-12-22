from __future__ import annotations

from ownscribe.rename import rename_recording


def test_rename_moves_folder_and_retitles_notes(tmp_path):
    folder = tmp_path / "2026-10-19 Mon 14.05 – Microsoft Teams call"
    folder.mkdir()
    (folder / "Notes.md").write_text('---\ntitle: "Microsoft Teams call"\ndate: 2026-10-19\n---\n\n# Notes\n')
    (folder / "Transcript.md").write_text("hi")

    moved = rename_recording(folder, "Spec handoff: v2/final")

    assert moved.name == "2026-10-19 Mon 14.05 – Spec handoff v2 final"
    assert not folder.exists() and (moved / "Transcript.md").exists()
    notes = (moved / "Notes.md").read_text()
    assert notes.startswith('---\ntitle: "Spec handoff: v2/final"\ndate: 2026-10-19\n---')


def test_rename_keeps_names_unique(tmp_path):
    (tmp_path / "2026-10-19 Mon 14.05 – Sync").mkdir()
    folder = tmp_path / "2026-10-19 Mon 14.05"
    folder.mkdir()
    assert rename_recording(folder, "Sync").name == "2026-10-19 Mon 14.05 – Sync (2)"


def test_rename_rejects_empty_title_and_other_folders(tmp_path):
    import pytest

    folder = tmp_path / "2026-10-19 Mon 14.05"
    folder.mkdir()
    with pytest.raises(ValueError):
        rename_recording(folder, "  ")
    other = tmp_path / "Somewhere"
    other.mkdir()
    with pytest.raises(ValueError):
        rename_recording(other, "Title")


def test_rename_many_carries_links_answers_and_copies(tmp_path):
    import json
    from unittest import mock

    from click.testing import CliRunner

    from ownscribe.cli import cli
    from ownscribe.commitments import _rejected, reject
    from ownscribe.config import Config
    from ownscribe.speakers.rename import notes_copy_path

    notes, copies = tmp_path / "notes", tmp_path / "copies"
    copies.mkdir()
    month = notes / "2026" / "2026-12 December"
    one, two = month / "2026-12-01 Tue 08.00 – Teams NRC", month / "2026-12-02 Wed 08.00 – Teams NRC · Labels"
    for folder in (one, two):
        folder.mkdir(parents=True)
        (folder / "Notes.md").write_text('---\ntitle: "Teams NRC"\n---\n')
    (copies / f"{one.name}.md").write_text('---\ntitle: "Teams NRC"\n---\n')
    typed = notes / ".commitments"
    typed.mkdir()
    for path in (two, typed):
        (path / "actions.json").write_text(json.dumps(
            {"version": 1, "items": [{"id": "x", "text": "Test", "blocked_by": f"{one.name}|abc"}]}))
    reject(notes, str(one), "abc", str(two))

    config = Config()
    config.output.dir = str(notes)
    config.export.copy_to = str(copies)
    gone = month / "2026-12-03 Thu 08.00 – Teams NRC"
    with mock.patch("ownscribe.cli.Config.load", return_value=config):
        result = CliRunner().invoke(cli, ["rename-many", "--json", "--", str(one), "Go-live: check",
                                          str(gone), "Missing", str(two), "Vendor sync · Labels"])
    assert result.exit_code == 0, result.output
    rows = json.loads(result.output)
    new_one = month / "2026-12-01 Tue 08.00 – Go-live check"
    new_two = month / "2026-12-02 Wed 08.00 – Vendor sync · Labels"
    assert [r["folder"] for r in rows] == [str(new_one), str(gone), str(new_two)]
    assert [bool(r["error"]) for r in rows] == [False, True, False]
    for path in (new_two, typed):
        item = json.loads((path / "actions.json").read_text())["items"][0]
        assert item["blocked_by"] == f"{new_one.name}|abc"
    assert _rejected(notes) == {f"{new_one}|abc|{new_two}"}
    copy = notes_copy_path(copies, new_one)
    assert copy.is_file() and 'title: "Go-live: check"' in copy.read_text()
    assert not (copies / f"{one.name}.md").exists()
