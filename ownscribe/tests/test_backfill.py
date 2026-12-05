from __future__ import annotations

import json

from click.testing import CliRunner

from ownscribe import backfill
from ownscribe.config import Config

TRANSCRIPT = "# Transcript\n\n**You** [00:00:05]\nHello there.\n"


def _config(tmp_path) -> Config:
    config = Config()
    config.output.dir = str(tmp_path)
    return config


def _recording(base, name, *files):
    folder = base / "2026" / "2026-10 October" / name
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text(TRANSCRIPT)
    for f in files:
        (folder / f).write_text("{}" if f.endswith(".json") else "# Meeting Summary\n")
    return folder


def test_generic_titles():
    assert backfill.is_generic_title(None)
    assert backfill.is_generic_title("Microsoft Teams call")
    assert backfill.is_generic_title("zoom meeting")
    assert not backfill.is_generic_title("Spec handoff")


def test_plan_lists_only_missing_steps_newest_first(tmp_path):
    _recording(tmp_path, "2026-10-19 Mon 14.05 – Spec handoff", "Summary.md", "actions.json")
    _recording(tmp_path, "2026-10-20 Tue 09.30 – Microsoft Teams call")
    _recording(tmp_path, "2026-10-21 Wed 10.00 – Done", "Summary.md", "actions.json", "chapters.json")
    (tmp_path / "2026" / "2026-10 October" / "2026-10-22 Thu 10.00 – No transcript").mkdir()

    jobs = backfill.plan(_config(tmp_path))

    assert [(j.title, j.steps) for j in jobs] == [
        ("Microsoft Teams call", ["summary", "actions", "chapters"]),
        ("Spec handoff", ["chapters"]),
    ]
    assert [j.title for j in backfill.plan(_config(tmp_path), ("summary",))] == ["Microsoft Teams call"]


def test_run_keeps_real_titles_and_carries_on_after_a_failure(tmp_path, monkeypatch):
    import ownscribe.actions
    import ownscribe.chapters
    import ownscribe.pipeline

    named = _recording(tmp_path, "2026-10-19 Mon 14.05 – Spec handoff")
    generic = _recording(tmp_path, "2026-10-20 Tue 09.30 – Microsoft Teams call")
    keeps: dict[str, bool] = {}

    def fake_summarize(config, transcript, keep_title=False, summarizer=None):
        folder = transcript and __import__("pathlib").Path(transcript).parent
        keeps[folder.name] = keep_title
        (folder / "Summary.md").write_text("# Meeting Summary\n")
        if keep_title:
            return folder
        renamed = folder.with_name("2026-10-20 Tue 09.30 – Go-live planning")
        folder.rename(renamed)
        return renamed

    def fake_chapters(summarizer, result):
        raise RuntimeError("model hiccup")

    monkeypatch.setattr(ownscribe.pipeline, "run_summarize", fake_summarize)
    monkeypatch.setattr(ownscribe.actions, "extract_actions", lambda *a, **k: [])
    monkeypatch.setattr(ownscribe.chapters, "extract_chapters", fake_chapters)

    events: list[dict] = []
    jobs = backfill.plan(_config(tmp_path), ("summary", "actions", "chapters"))
    done, failed = backfill.run(_config(tmp_path), jobs, events.append, summarizer=object())

    assert keeps == {generic.name: False, named.name: True}
    assert (done, failed) == (4, 2)
    renamed = generic.with_name("2026-10-20 Tue 09.30 – Go-live planning")
    assert (renamed / "actions.json").exists()  # later steps follow the renamed folder
    assert (named / "actions.json").exists()
    assert [e["event"] for e in events].count("failed") == 2
    assert events[-1]["position"] == events[-1]["total"] == 6


def test_cli_plan_json(tmp_path, monkeypatch):
    from ownscribe.cli import cli

    _recording(tmp_path, "2026-10-20 Tue 09.30 – Microsoft Teams call", "Summary.md")
    import ownscribe.config

    config = tmp_path / "config.toml"
    config.write_text(f'[output]\ndir = "{tmp_path}"\n')
    monkeypatch.setattr(ownscribe.config, "CONFIG_PATH", config)
    result = CliRunner().invoke(cli, ["backfill", "--plan", "--json"])
    assert result.exit_code == 0, result.output
    first = json.loads(result.output.splitlines()[0])
    assert first == {"event": "plan", "meetings": 1, "steps": 2, "summary": 0, "actions": 1, "chapters": 1}
