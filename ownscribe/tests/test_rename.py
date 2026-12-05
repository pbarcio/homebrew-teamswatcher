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
