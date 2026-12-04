"""Tests for recording folder names."""

from __future__ import annotations

from datetime import datetime

from ownscribe.output.naming import (
    find_notes,
    find_summary,
    find_transcript,
    folder_name,
    in_recordings_tree,
    month_dir,
    parse_folder_name,
    recording_folders,
    safe_title,
    slug_to_title,
    stamp_for,
    unique_path,
)
from ownscribe.search import _parse_folder_name


class TestParse:
    def test_current_style(self):
        parsed = parse_folder_name("2026-10-19 Mon 14.05 – Spec handoff")
        assert (parsed.date, parsed.hour, parsed.minute, parsed.title, parsed.legacy, parsed.current) == (
            "2026-10-19", "14", "05", "Spec handoff", False, True
        )
        assert parse_folder_name("2026-10-19 Mon 14.05").title is None
        assert parse_folder_name("2026-10-19 Mon 14.05 (2)").title is None
        assert parse_folder_name("2026-10-19 Mon 14.05 – Sync (2)").title == "Sync"
        assert parse_folder_name("2026-10-19 Mon 14.05 – ERP – CRM").title == "ERP – CRM"

    def test_dash_style(self):
        parsed = parse_folder_name("2026-10-19 1405 - Spec handoff")
        assert (parsed.date, parsed.hour, parsed.minute, parsed.title, parsed.legacy) == (
            "2026-10-19", "14", "05", "Spec handoff", False
        )
        assert parsed.started == datetime(2026, 10, 19, 14, 5)

    def test_untitled_and_duplicates(self):
        assert parse_folder_name("2026-10-19 1405").title is None
        assert parse_folder_name("2026-10-19 1405 (2)").title is None
        assert parse_folder_name("2026-10-19 1405 - Sync (2)").title == "Sync"

    def test_title_with_dashes(self):
        assert parse_folder_name("2026-10-19 1405 - ERP - CRM cutover").title == "ERP - CRM cutover"

    def test_legacy_style(self):
        parsed = parse_folder_name("2026-02-13_1501_quarterly-planning")
        assert parsed.legacy and parsed.title == "Quarterly planning"
        assert parse_folder_name("2026-02-13_1501").title is None

    def test_not_a_recording_folder(self):
        for name in ("Exports", "notes", "2026-10-19", ".DS_Store"):
            assert parse_folder_name(name) is None


class TestFormat:
    def test_folder_name(self):
        stamp = "2026-10-19 Mon 14.05"
        assert folder_name(stamp, "Spec handoff") == "2026-10-19 Mon 14.05 – Spec handoff"
        assert folder_name(stamp, "") == stamp
        assert folder_name(stamp, 'ERP / CRM: "cutover"?') == "2026-10-19 Mon 14.05 – ERP CRM cutover"

    def test_stamp_and_titles(self):
        assert stamp_for(datetime(2026, 1, 2, 3, 4)) == "2026-01-02 Fri 03.04"
        assert parse_folder_name("2026-10-19 1405 - X").stamp == "2026-10-19 Mon 14.05"
        assert safe_title("  a  b.  ") == "a b"
        assert slug_to_title("budget-review") == "Budget review"


class TestUniquePath:
    def test_folders_and_files(self, tmp_path):
        (tmp_path / "2026-10-19 1405 - v1.2 review").mkdir()
        assert unique_path(tmp_path / "2026-10-19 1405 - v1.2 review").name == "2026-10-19 1405 - v1.2 review (2)"
        (tmp_path / "a.md").write_text("x")
        assert unique_path(tmp_path / "a.md", ".md").name == "a (2).md"
        assert unique_path(tmp_path / "b.md", ".md").name == "b.md"


def test_meeting_search_understands_new_names():
    assert _parse_folder_name("2026-02-13 1501 - Quarterly planning") == (
        "2026-02-13", "2026-02-13 15:01 — Quarterly planning"
    )
    assert _parse_folder_name("2026-02-13 1501") == ("2026-02-13", "2026-02-13 15:01")
    assert _parse_folder_name("2026-02-13_1501_quarterly-planning") == (
        "2026-02-13", "2026-02-13 15:01 — Quarterly Planning"
    )


def test_search_understands_current_names():
    assert _parse_folder_name("2026-02-13 Fri 15.01 – Quarterly planning") == (
        "2026-02-13", "2026-02-13 15:01 — Quarterly planning"
    )


class TestLayout:
    def test_month_dir(self, tmp_path):
        assert month_dir(tmp_path, datetime(2026, 3, 9)) == tmp_path / "2026" / "2026-03 March"

    def test_recording_folders_finds_both_layouts(self, tmp_path):
        new = tmp_path / "2026" / "2026-10 October" / "2026-10-19 Mon 14.05 – Sync"
        old = tmp_path / "2026-09-01 0800 - Old"
        for folder in (new, old, tmp_path / "Exports", tmp_path / "2026" / "stray"):
            folder.mkdir(parents=True)
        found = sorted(f for f, _ in recording_folders(tmp_path))
        assert found == sorted([new, old])
        assert in_recordings_tree(new, tmp_path) and in_recordings_tree(old, tmp_path)
        assert not in_recordings_tree(tmp_path / "2026" / "stray" / "x", tmp_path)

    def test_find_files_new_and_old_names(self, tmp_path):
        assert find_transcript(tmp_path) is None
        (tmp_path / "transcript.md").write_text("t")
        assert find_transcript(tmp_path).name.lower() == "transcript.md"
        (tmp_path / "Summary.json").write_text("{}")
        assert find_summary(tmp_path).name == "Summary.json"
        (tmp_path / f"{tmp_path.name}.md").write_text("n")
        assert find_notes(tmp_path).name == f"{tmp_path.name}.md"
        (tmp_path / "Notes.md").write_text("n")
        assert find_notes(tmp_path).name == "Notes.md"
