"""Catch older recordings up: write the summaries, action items and chapters they don't
have yet, so Decisions, People, Topics, briefs and Ask can use them.

Works newest first, loads the summary model once, and only does what's missing, so it
can be stopped at any point and run again later to carry on.
"""

from __future__ import annotations

import re
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path

from ownscribe.config import Config

STEPS = ("summary", "actions", "chapters", "topic")

# Between a repeated title and the topic added to it: "Teams NRC · Label printing fix".
TOPIC_SEPARATOR = " · "

# Folder titles that are just the app's name: a summary may retitle these.
_GENERIC_TITLE = re.compile(
    r"^(recording|meeting|call|untitled|"
    r"(microsoft )?teams( call| meeting)?|zoom( call| meeting)?|webex( call| meeting)?|"
    r"in[- ]person meeting|voice memo|meeting join|join)$",
    re.IGNORECASE,
)


@dataclass
class Job:
    folder: Path
    title: str
    started: str
    steps: list[str] = field(default_factory=list)


def is_generic_title(title: str | None) -> bool:
    return not title or bool(_GENERIC_TITLE.match(title.strip()))


def plan(config: Config, steps: tuple[str, ...] = STEPS) -> list[Job]:
    """Recordings with a transcript that are missing any of *steps*, newest first."""
    from ownscribe.actions import ACTIONS_FILE
    from ownscribe.chapters import CHAPTERS_FILE
    from ownscribe.output.naming import find_summary, find_transcript, recording_folders

    folders = list(recording_folders(config.output.resolved_dir))
    # Titles shared by three or more meetings ("Teams NRC") say nothing about the meeting.
    seen: dict[str, int] = {}
    for _, parsed in folders:
        if parsed.title:  # counted without a topic already added
            base = parsed.title.split(TOPIC_SEPARATOR)[0].casefold()
            seen[base] = seen.get(base, 0) + 1
    jobs: list[Job] = []
    for folder, parsed in folders:
        if find_transcript(folder, ("md",)) is None:
            continue
        missing = []
        if "summary" in steps and find_summary(folder, ("md",)) is None:
            missing.append("summary")
        if "actions" in steps and not (folder / ACTIONS_FILE).exists():
            missing.append("actions")
        if "chapters" in steps and not (folder / CHAPTERS_FILE).exists():
            missing.append("chapters")
        title = parsed.title or ""
        if ("topic" in steps and title and TOPIC_SEPARATOR not in title
                and seen.get(title.casefold(), 0) >= 3 and not is_generic_title(title)):
            missing.append("topic")
        if missing:
            started = f"{parsed.date} {parsed.hour}:{parsed.minute}"
            jobs.append(Job(folder, parsed.title or "Recording", started, missing))
    jobs.sort(key=lambda j: j.started, reverse=True)
    return jobs


def run(config: Config, jobs: list[Job], on_event: Callable[[dict], None], summarizer=None) -> tuple[int, int]:
    """Does each job's steps; reports progress through *on_event*. Returns (done, failed)
    step counts. A failed step is reported and skipped; the rest carry on."""
    from ownscribe.actions import extract_actions, write_actions
    from ownscribe.chapters import extract_chapters, write_chapters
    from ownscribe.corrections import load as load_corrections
    from ownscribe.output.export import started_at
    from ownscribe.output.markdown import parse_transcript
    from ownscribe.output.naming import find_transcript, parse_folder_name
    from ownscribe.pipeline import create_summarizer, run_summarize

    total = sum(len(j.steps) for j in jobs)
    owned = summarizer is None
    if owned:
        summarizer = create_summarizer(config)
    done = failed = position = 0
    try:
        for job in jobs:
            folder = job.folder
            for step in job.steps:
                position += 1
                on_event({"event": "step", "step": step, "title": job.title, "folder": str(folder),
                          "position": position, "total": total})
                try:
                    transcript = find_transcript(folder, ("md",))
                    if transcript is None:
                        raise ValueError("no transcript")
                    if step == "summary":
                        parsed = parse_folder_name(folder.name)
                        keep = not is_generic_title(parsed.title if parsed else None)
                        folder = run_summarize(config, str(transcript), keep_title=keep, summarizer=summarizer)
                        parsed = parse_folder_name(folder.name)
                        job.title = (parsed.title if parsed else None) or job.title
                    else:
                        if step == "topic":
                            folder = add_topic(config, folder, summarizer)
                            parsed = parse_folder_name(folder.name)
                            job.title = (parsed.title if parsed else None) or job.title
                            done += 1
                            on_event({"event": "done", "step": step, "title": job.title, "folder": str(folder),
                                      "position": position, "total": total})
                            continue
                        result = parse_transcript(transcript.read_text(errors="replace"))
                        if result is None:
                            raise ValueError("the transcript couldn't be read")
                        if step == "actions":
                            items = extract_actions(summarizer, result, config.speakers.me_label,
                                                    started_at(folder).date(),
                                                    learned=load_corrections(config.output.resolved_dir))
                            write_actions(folder, items)
                        else:
                            chapters = extract_chapters(summarizer, result)
                            if not chapters:
                                raise ValueError("no chapters found")
                            write_chapters(folder, chapters)
                    done += 1
                    on_event({"event": "done", "step": step, "title": job.title, "folder": str(folder),
                              "position": position, "total": total})
                except Exception as exc:  # one meeting's failure doesn't stop the rest
                    failed += 1
                    on_event({"event": "failed", "step": step, "title": job.title, "folder": str(folder),
                              "position": position, "total": total, "error": str(exc) or type(exc).__name__})
    finally:
        if owned:
            summarizer.close()
    return done, failed


def add_topic(config: Config, folder: Path, summarizer) -> Path:
    """Adds what a meeting was about to a title many meetings share: "Teams NRC" becomes
    "Teams NRC · Label printing fix". Returns the renamed folder."""
    from ownscribe.output.naming import find_summary, parse_folder_name
    from ownscribe.pipeline import _clean_title
    from ownscribe.rename import rename_recording

    summary = find_summary(folder, ("md",))
    parsed = parse_folder_name(folder.name)
    if summary is None or parsed is None or not parsed.title:
        raise ValueError("no summary to take the topic from")
    topic = _clean_title(summarizer.generate_title(summary.read_text(errors="replace")))
    if not topic or topic.casefold() == parsed.title.casefold():
        raise ValueError("no topic found")
    topic = topic[:50].rstrip(" ,.;:-")
    return rename_recording(folder, f"{parsed.title}{TOPIC_SEPARATOR}{topic}", config)
