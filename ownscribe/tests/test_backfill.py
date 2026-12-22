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
    assert first == {"event": "plan", "meetings": 1, "steps": 2, "summary": 0, "actions": 1, "chapters": 1,
                     "topic": 0}


def test_topic_added_to_repeated_titles(tmp_path, monkeypatch):
    from ownscribe import backfill
    from ownscribe.config import Config

    config = Config()
    config.output.dir = str(tmp_path)
    month = tmp_path / "2026" / "2026-12 December"
    month.mkdir(parents=True)
    for day in ("01 Tue", "02 Wed", "03 Thu"):
        folder = month / f"2026-12-{day} 10.00 – Teams NRC"
        folder.mkdir()
        (folder / "Transcript.md").write_text("# Transcript\n\n**Me** [00:00]\nHello.\n")
        (folder / "Summary.md").write_text("## Summary\nThe label printer fix.\n")
        (folder / "actions.json").write_text('{"items": []}')
        (folder / "chapters.json").write_text('{"chapters": []}')
    jobs = backfill.plan(config)
    assert len(jobs) == 3 and all(j.steps == ["topic"] for j in jobs)

    class Model:
        def generate_title(self, text):
            return "Label printing fix"

        def close(self):
            pass

    done, failed = backfill.run(config, jobs[:1], lambda e: None, summarizer=Model())
    assert (done, failed) == (1, 0)
    names = sorted(p.name for p in month.iterdir())
    assert "2026-12-03 Thu 10.00 – Teams NRC · Label printing fix" in names
    assert backfill.plan(config)[0].title == "Teams NRC"  # the others still to do


def test_topics_are_only_added_when_asked(tmp_path, monkeypatch):
    import json

    from click.testing import CliRunner

    import ownscribe.config
    from ownscribe.cli import cli

    for day in ("01 Tue", "02 Wed", "03 Thu"):
        folder = tmp_path / "2026" / "2026-12 December" / f"2026-12-{day} 10.00 – Vendor sync"
        folder.mkdir(parents=True)
        (folder / "Transcript.md").write_text("# Transcript\n\n**Me** [00:00]\nHello.\n")
    path = tmp_path / "config.toml"
    path.write_text(f'[output]\ndir = "{tmp_path}"\n')
    monkeypatch.setattr(ownscribe.config, "CONFIG_PATH", path)
    for flags, topics in ([], 0), (["--topics"], 3):
        result = CliRunner().invoke(cli, ["backfill", "--plan", "--json", *flags])
        assert json.loads(result.output.splitlines()[0])["topic"] == topics
