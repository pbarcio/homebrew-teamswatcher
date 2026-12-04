"""Tests for `ownscribe tidy`."""

from __future__ import annotations

from pathlib import Path
from unittest import mock

from click.testing import CliRunner

from ownscribe.cli import cli
from ownscribe.config import Config
from ownscribe.tidy import apply_tidy, plan_tidy


def _messy_tree(root: Path) -> tuple[Path, Path]:
    out = root / "ownscribe"
    exports = out / "Exports"
    exports.mkdir(parents=True)
    # upstream style with a slug
    (out / "2026-10-18_0900_budget-review").mkdir()
    (out / "2026-10-18_0900_budget-review" / "transcript.md").write_text("t")
    # untitled upstream style, with a matching export
    (out / "2026-10-19_1405").mkdir()
    (out / "2026-10-19_1405" / "transcript.md").write_text("t")
    (exports / "2026-10-19 1405 - Microsoft Teams call.md").write_text("notes")
    # empty folder from a failed run (only a .DS_Store)
    (out / "2026-10-19_1500").mkdir()
    (out / "2026-10-19_1500" / ".DS_Store").write_text("")
    # already tidy
    (out / "2026-10-20 1000 - Standup").mkdir()
    (out / "2026-10-20 1000 - Standup" / "transcript.md").write_text("t")
    # unrelated things stay put
    (out / "My notes").mkdir()
    (out / "My notes" / "keep.txt").write_text("x")
    (exports / ".DS_Store").write_text("")
    return out, exports


def test_plan_and_apply(tmp_path):
    out, exports = _messy_tree(tmp_path)
    plan = plan_tidy(out, [exports], min_age_seconds=0)

    oct_ = out / "2026" / "2026-10 October"
    assert [(s.name, d) for s, d in plan.renames] == [
        ("2026-10-18_0900_budget-review", oct_ / "2026-10-18 Sun 09.00 – Budget review"),
        ("2026-10-19_1405", oct_ / "2026-10-19 Mon 14.05 – Microsoft Teams call"),
        ("2026-10-20 1000 - Standup", oct_ / "2026-10-20 Tue 10.00 – Standup"),
    ]
    teams = oct_ / "2026-10-19 Mon 14.05 – Microsoft Teams call"
    assert [(s.name, d) for s, d in plan.moves] == [("2026-10-19 1405 - Microsoft Teams call.md", teams / "Notes.md")]
    assert len(plan.file_renames) == 3  # one transcript.md in each
    assert sorted(p.name for p in plan.removals) == ["2026-10-19_1500", "Exports"]
    # Planning changes nothing.
    assert (out / "2026-10-19_1405").exists()

    assert apply_tidy(plan) == []
    assert sorted(p.name for p in out.iterdir()) == ["2026", "My notes"]
    assert sorted(p.name for p in oct_.iterdir()) == [
        "2026-10-18 Sun 09.00 – Budget review",
        "2026-10-19 Mon 14.05 – Microsoft Teams call",
        "2026-10-20 Tue 10.00 – Standup",
    ]
    assert sorted(p.name for p in teams.iterdir()) == ["Notes.md", "Transcript.md"]
    assert (teams / "Notes.md").read_text() == "notes"
    assert (out / "My notes" / "keep.txt").exists()

    # Running again finds nothing to do.
    assert plan_tidy(out, [exports], min_age_seconds=0).empty


def test_old_notes_file_becomes_notes_md(tmp_path):
    out = tmp_path / "ownscribe"
    folder = out / "2026-10-20 1000 - Standup"
    folder.mkdir(parents=True)
    (folder / "2026-10-20 1000 - Standup.md").write_text("n")
    (folder / "summary.md").write_text("s")
    (folder / "recording.wav").write_text("w")
    apply_tidy(plan_tidy(out, [], min_age_seconds=0))
    new = out / "2026" / "2026-10 October" / "2026-10-20 Tue 10.00 – Standup"
    assert sorted(p.name for p in new.iterdir()) == ["Notes.md", "Summary.md", "recording.wav"]


def test_failed_move_still_renames_files_in_place(tmp_path):
    out = tmp_path / "ownscribe"
    folder = out / "2026-10-20 1000 - Standup"
    folder.mkdir(parents=True)
    (folder / "transcript.md").write_text("t")
    plan = plan_tidy(out, [], min_age_seconds=0)
    real_rename = Path.rename

    def flaky(self, target):
        if self == folder:
            raise OSError("busy")
        return real_rename(self, target)

    with mock.patch.object(Path, "rename", flaky):
        problems = apply_tidy(plan)
    assert len(problems) == 1
    assert (folder / "Transcript.md").exists()


def test_unmatched_exports_keep_the_exports_folder(tmp_path):
    out, exports = _messy_tree(tmp_path)
    (exports / "2026-09-01 0800 - Old meeting.md").write_text("orphan")
    plan = plan_tidy(out, [exports], min_age_seconds=0)
    assert [p.name for p in plan.unmatched_exports] == ["2026-09-01 0800 - Old meeting.md"]
    assert exports not in plan.removals
    apply_tidy(plan)
    assert (exports / "2026-09-01 0800 - Old meeting.md").exists()


def test_name_clash_gets_a_suffix(tmp_path):
    out = tmp_path / "ownscribe"
    (out / "2026-10-19_1405_sync").mkdir(parents=True)
    (out / "2026-10-19_1405_sync" / "transcript.md").write_text("t")
    (out / "2026-10-19 1405 - Sync").mkdir()
    (out / "2026-10-19 1405 - Sync" / "transcript.md").write_text("t")
    plan = plan_tidy(out, [], min_age_seconds=0)
    assert sorted(d.name for _, d in plan.renames) == ["2026-10-19 Mon 14.05 – Sync", "2026-10-19 Mon 14.05 – Sync (2)"]
    assert apply_tidy(plan) == []
    assert len(list((out / "2026" / "2026-10 October").iterdir())) == 2


def _age(root: Path, seconds: float = 3600) -> None:
    import os
    import time

    old = time.time() - seconds
    for p in [root, *root.rglob("*")]:
        os.utime(p, (old, old))


def test_recent_folders_are_left_alone(tmp_path):
    out, exports = _messy_tree(tmp_path)
    _age(out)
    (out / "2026-10-19_1405" / "recording.me.wav.tmp").write_text("growing")  # recording in progress
    plan = plan_tidy(out, [exports])
    assert [p.name for p in plan.in_use] == ["2026-10-19_1405"]
    assert "2026-10-19_1405" not in [s.name for s, _ in plan.renames]
    assert plan.moves == []
    assert exports not in plan.removals


def test_cli_previews_then_applies(tmp_path):
    out, _ = _messy_tree(tmp_path)
    _age(out)
    config = Config()
    config.output.dir = str(out)
    runner = CliRunner()
    with (
        mock.patch("ownscribe.cli.Config.load", return_value=config),
        mock.patch("ownscribe.config._LEGACY_EXPORT_DIR", str(out / "Exports")),
    ):
        preview = runner.invoke(cli, ["tidy"])
        assert preview.exit_code == 0
        assert "2026-10-19_1405  ->  2026/2026-10 October/2026-10-19 Mon 14.05 – Microsoft Teams call" in preview.output
        assert "Nothing has been changed" in preview.output
        assert (out / "2026-10-19_1405").exists()

        applied = runner.invoke(cli, ["tidy", "--apply"])
        assert applied.exit_code == 0
        assert "Done." in applied.output
        assert not (out / "Exports").exists()

        again = runner.invoke(cli, ["tidy"])
        assert "already tidy" in again.output
