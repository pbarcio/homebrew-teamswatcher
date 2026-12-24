"""CLI entry point for ownscribe."""

from __future__ import annotations

import contextlib
import json
import os
import shutil
import subprocess
import sys
import tomllib
from datetime import date
from pathlib import Path

import click

from ownscribe.config import CONFIG_DIR, Config, ensure_config_file
from ownscribe.files import write_text

# Canonical paths for cleanup
_CACHE_DIR = os.path.expanduser("~/.local/share/ownscribe")
_CONFIG_DIR = str(CONFIG_DIR)


def _dir_size(path: str) -> str:
    """Human-readable size of a directory tree, or '(not found)' if missing."""
    from pathlib import Path

    p = Path(path)
    if not p.exists():
        return "(not found)"
    total = sum(f.stat().st_size for f in p.rglob("*") if f.is_file())
    for unit in ("B", "KB", "MB", "GB"):
        if total < 1024:
            return f"{total:.1f} {unit}"
        total /= 1024
    return f"{total:.1f} TB"


@click.group(invoke_without_command=True)
@click.option("--device", default=None, help="Audio input device name or index.")
@click.option(
    "--summarize/--no-summarize",
    default=None,
    help="Create (or skip) the LLM summary; overrides [summarization] enabled.",
)
@click.option("--diarize", is_flag=True, help="Enable speaker diarization (needs HF token).")
@click.option("--format", "output_format", type=click.Choice(["markdown", "json"]), default=None, help="Output format.")
@click.option("--model", default=None, help="Whisper model size (tiny, base, small, medium, large-v3).")
@click.option("--language", default=None, help="Language code for transcription (e.g. en, de, fr).")
@click.option("--initial-prompt", default=None, help="Context text to prime Whisper (vocab, speaker names, etc.)")
@click.option("--hotwords", default=None, help="Comma-separated words to boost Whisper recognition.")
@click.option(
    "--mic/--no-mic",
    default=None,
    help="Also capture microphone input (mixed with system audio); on by default.",
)
@click.option("--mic-device", default=None, help="Specific mic device name (implies --mic).")
@click.option(
    "--app", "apps", multiple=True,
    help="Only capture audio from apps whose bundle ID starts with this (repeatable), e.g. com.microsoft.teams.",
)
@click.option(
    "--keep-recording/--no-keep-recording",
    default=None,
    help="Keep or delete WAV recordings after transcription.",
)
@click.option("--template", default=None, help="Summarization template (meeting, lecture, brief, or custom).")
@click.option(
    "--silence-timeout", default=None, type=click.IntRange(min=0),
    help="Seconds of silence before auto-stopping recording (0 to disable).",
)
@click.option("--kind", type=click.Choice(["call", "room", "memo"]), default=None,
              help="call (default); room: an in-person meeting, voices told apart on the mic; "
                   "memo: a voice memo, just you, summarized as notes and to-dos.")
@click.pass_context
def cli(
    ctx: click.Context,
    device: str | None,
    summarize: bool | None,
    diarize: bool,
    output_format: str | None,
    model: str | None,
    language: str | None,
    initial_prompt: str | None,
    hotwords: str | None,
    mic: bool | None,
    mic_device: str | None,
    apps: tuple[str, ...],
    keep_recording: bool | None,
    template: str | None,
    silence_timeout: int | None,
    kind: str | None,
) -> None:
    """Fully local meeting transcription and summarization.

    Run without a subcommand to record, transcribe, and summarize a meeting.
    """
    ctx.ensure_object(dict)
    try:
        config = Config.load()
    except (tomllib.TOMLDecodeError, UnicodeDecodeError) as exc:
        problem = f"{CONFIG_DIR / 'config.toml'} has a mistake in it, so it can't be read: {exc}"
        if ctx.invoked_subcommand is not None:
            raise click.ClickException(problem) from None
        click.echo(f"Warning: {problem}\nRecording with the standard settings.", err=True)
        config = Config()  # a call with the wrong settings is better than no call

    # Apply CLI overrides
    if device is not None:
        config.audio.device = device
        if config.audio.backend == "coreaudio" and device:
            config.audio.backend = "sounddevice"
    if summarize is not None:
        config.summarization.enabled = summarize
    if diarize:
        config.diarization.enabled = True
    if output_format:
        config.output.format = output_format
    if model:
        config.transcription.model = model
    if language:
        config.transcription.language = language
    if initial_prompt:
        config.transcription.initial_prompt = initial_prompt
    if hotwords:
        config.transcription.hotwords = hotwords
    if mic is False and mic_device:
        raise click.UsageError("--no-mic and --mic-device cannot be used together.")
    if mic is not None:
        config.audio.mic = mic
    if mic_device:
        config.audio.mic = True
        config.audio.mic_device = mic_device
    if apps:
        config.audio.apps = list(apps)
    if keep_recording is not None:
        config.output.keep_recording = keep_recording
    if template:
        config.summarization.template = template
    if silence_timeout is not None:
        config.audio.silence_timeout = silence_timeout
    if kind:
        config.kind = kind

    ctx.obj["config"] = config

    if ctx.invoked_subcommand is None:
        from ownscribe.pipeline import run_pipeline
        run_pipeline(config)


@cli.command()
@click.argument("question")
@click.option("--since", default=None, help="Only search meetings on or after this date (YYYY-MM-DD).")
@click.option("--until", default=None, help="Only search meetings on or before this date (YYYY-MM-DD).")
@click.option("--limit", default=None, type=int, help="Max number of recent meetings to search (--classic only).")
@click.option("--json", "as_json", is_flag=True, help="Print JSON lines (status, token, answer, sources) for apps.")
@click.option("--classic", is_flag=True, help="Upstream search: needs summaries, reads whole transcripts.")
@click.option("--folder", default=None, type=click.Path(exists=True, file_okay=False),
              help="Ask about this one recording only.")
@click.option("--project", default=None, help="Only search meetings in this project.")
@click.option("--transcript-file", default=None, type=click.Path(exists=True, dir_okay=False),
              help="Ask about this live transcript (a call in progress) instead of saved meetings. "
                   "An empty question catches you up on the last few minutes.")
@click.option("--task", default="", type=click.Choice(["", "catchup", "whole", "since", "suggest", "reply"]),
              help="With --transcript-file: catch up on the last few minutes, the whole call, or since the "
                   "time given as QUESTION; suggest questions to ask; or suggest a reply to QUESTION.")
@click.option("--history", "history_file", default=None, type=click.File("r"),
              help='The conversation this may be a follow-up in, as JSON ("-" reads it from standard input): '
                   '[{"question": …, "answer": …}, …].')
@click.pass_context
def ask(
    ctx: click.Context, question: str, since: str | None, until: str | None, limit: int | None,
    as_json: bool, classic: bool, folder: str | None, project: str | None, transcript_file: str | None, task: str,
    history_file,
) -> None:
    """Ask a question across your calls, emails and commitments, answered by the local model with sources.

    Questions can name a time: "yesterday", "last week", "on Monday", "past 10 days".
    """
    config = ctx.obj["config"]
    if transcript_file:
        from ownscribe.meeting_qa import ask_live

        with open(transcript_file, errors="replace") as f:
            text = f.read()
        ctx.exit(ask_live(config, question, text, as_json=as_json, task=task))
    if classic:
        from ownscribe.search import ask as run_classic

        run_classic(config, question, since=since, limit=limit)
        return
    from ownscribe.meeting_qa import ask as run_ask
    from ownscribe.meeting_qa import read_history

    history = []
    if history_file is not None:
        try:
            history = read_history(json.load(history_file))
        except ValueError:
            raise click.BadParameter("isn't JSON", param_hint="--history") from None

    for value, name in ((since, "--since"), (until, "--until")):
        if value:
            try:
                date.fromisoformat(value)
            except ValueError:
                raise click.BadParameter("use YYYY-MM-DD", param_hint=name) from None
    folders = None
    if project:
        from ownscribe.projects import project_folders

        folders = project_folders(_index(config), project)
    ctx.exit(run_ask(config, question, since=since, until=until, as_json=as_json, folder=folder, folders=folders,
                     project=project, history=history))


@cli.command("meaning")
@click.option("--download", is_flag=True, help="Get the search model first if it isn't here (about 330 MB).")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def meaning_cmd(ctx: click.Context, download: bool, as_json: bool) -> None:
    """Prepare new calls and emails for searching by meaning (Ask). TeamsWatcher does this by itself."""
    from ownscribe import meaning
    from ownscribe.meeting_qa import discover_emails, discover_meetings

    config = ctx.obj["config"]
    if not config.search.by_meaning:
        status, read = "off", 0
    elif not download and not meaning.model_ready():
        status, read = "no model", 0
    else:
        root = config.output.resolved_dir
        read = meaning.update(discover_meetings(root) + discover_emails(root))
        status = "ready" if read is not None else "failed"
    if as_json:
        click.echo(json.dumps({"status": status, "read": read or 0}))
    else:
        click.echo({"off": "Searching by meaning is turned off.",
                    "no model": "The search model isn't downloaded yet. Add --download to get it.",
                    "failed": "Couldn't update the index."}.get(status, f"Ready. {read} new passages read."))
    if status == "failed":
        ctx.exit(1)


@cli.command()
def devices() -> None:
    """List available audio input devices."""
    from ownscribe.audio.coreaudio import CoreAudioRecorder
    recorder = CoreAudioRecorder()
    if recorder.is_available():
        click.echo(recorder.list_devices())
    else:
        import sounddevice as sd
        click.echo("Available audio devices:\n")
        click.echo(sd.query_devices())


@cli.command()
@click.argument("file", type=click.Path(exists=True))
@click.option("--diarize", is_flag=True, help="Enable speaker diarization.")
@click.option("--model", default=None, help="Whisper model size.")
@click.option("--language", default=None, help="Language code for transcription (e.g. en, de, fr).")
@click.option("--format", "output_format", type=click.Choice(["markdown", "json"]), default=None)
@click.pass_context
def transcribe(
    ctx: click.Context, file: str, diarize: bool,
    model: str | None, language: str | None, output_format: str | None,
) -> None:
    """Transcribe an audio file."""
    config = ctx.obj["config"]
    if diarize:
        config.diarization.enabled = True
    if model:
        config.transcription.model = model
    if language:
        config.transcription.language = language
    if output_format:
        config.output.format = output_format

    from ownscribe.pipeline import run_transcribe
    run_transcribe(config, file)


@cli.command()
@click.option("--model", default=None, help="Whisper model size.")
@click.option("--language", default=None, help="Language code to prefetch alignment model for (e.g. en, de, fr).")
@click.option(
    "--with-diarization/--no-diarization",
    "with_diarization",
    default=None,
    help="Override diarization warmup (defaults to config setting).",
)
@click.option(
    "--summary-model",
    "summary_model_only",
    is_flag=True,
    help="Only download the local summary model (used for summaries, titles and `ask`).",
)
@click.pass_context
def warmup(
    ctx: click.Context,
    model: str | None,
    language: str | None,
    with_diarization: bool | None,
    summary_model_only: bool,
) -> None:
    """Prefetch WhisperX/pyannote models to avoid first-run stalls."""
    config = ctx.obj["config"]
    if summary_model_only:
        from ownscribe.pipeline import run_summary_model_warmup

        run_summary_model_warmup(config)
        return
    if model:
        config.transcription.model = model
    if language:
        config.transcription.language = language
    if with_diarization is not None:
        config.diarization.enabled = with_diarization

    from ownscribe.pipeline import run_warmup
    run_warmup(config)


@cli.command()
@click.argument("file", type=click.Path(exists=True))
@click.option("--template", default=None,
              help="Summary template (meeting, one-on-one, standup, client, project, brief, lecture, or custom).")
@click.option("--keep-title", is_flag=True, help="Don't retitle the recording's folder from the new summary.")
@click.pass_context
def summarize(ctx: click.Context, file: str, template: str | None, keep_title: bool) -> None:
    """Summarize a transcript file."""
    config = ctx.obj["config"]
    if template:
        config.summarization.template = template

    from ownscribe.pipeline import run_summarize
    run_summarize(config, file, keep_title=keep_title)


@cli.command("templates")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def templates_cmd(ctx: click.Context, as_json: bool) -> None:
    """List the summary templates."""
    from ownscribe.summarization.prompts import template_choices

    choices = template_choices(ctx.obj["config"].templates)
    if as_json:
        click.echo(json.dumps(choices))
        return
    for choice in choices:
        click.echo(f"{choice['name']:<12} {choice['label']}")


@cli.command("followup")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.option("--style", type=click.Choice(["default", "shorter", "formal", "friendly", "detailed"]),
              default="default", help="How to write it (detailed: every topic, decision and owner, from the "
                                      "transcript too).")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def followup_cmd(ctx: click.Context, folder: str, style: str, as_json: bool) -> None:
    """Draft (or redraft) the follow-up email for a recording, saved as Follow-up.md."""
    from ownscribe.actions import read_actions
    from ownscribe.followup import draft_followup, notes_for_followup, people_in, write_followup
    from ownscribe.output.naming import find_summary, find_transcript, parse_folder_name
    from ownscribe.speakers.assign import read_record
    from ownscribe.summarization import create_summarizer, model_is_cached

    config = ctx.obj["config"]
    path = Path(folder)
    summary_path = find_summary(path, ("md",))
    transcript_path = find_transcript(path, ("md",))
    summary = summary_path.read_text() if summary_path else ""
    detailed = style == "detailed"
    transcript = transcript_path.read_text() if transcript_path and (detailed or not summary) else ""
    if detailed:
        from ownscribe.chapters import read_chapters
        from ownscribe.followup import compact_transcript

        transcript = compact_transcript(transcript)
        notes = notes_for_followup(summary, read_actions(path), transcript, read_chapters(path), detailed=True)
    else:
        notes = notes_for_followup(summary, read_actions(path), transcript)
    if not notes:
        raise click.ClickException("This recording has no summary or transcript to write from.")
    if config.summarization.backend == "local" and not model_is_cached(config.summarization.model):
        raise click.ClickException("The summary model isn't downloaded yet. Run: ownscribe warmup --summary-model")
    parsed = parse_folder_name(path.name)
    title = (parsed.title if parsed else "") or "Meeting"
    record = read_record(path)
    me = config.speakers.me_label
    summarizer = create_summarizer(config)
    try:
        followup = draft_followup(
            summarizer, notes=notes, title=title, me=me,
            people=people_in(record, me, config.speakers.them_label),
            style="" if style == "default" else style,
        )
    finally:
        summarizer.close()
    if followup is None:
        raise click.ClickException("The local model returned no email.")
    saved = write_followup(path, followup)
    if as_json:
        click.echo(json.dumps({"subject": followup.subject, "body": followup.body, "path": str(saved)}))
    else:
        click.echo(followup.to_markdown())


@cli.command("chapters")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def chapters_cmd(ctx: click.Context, folder: str, as_json: bool) -> None:
    """Split a recording into chapters (topics and where each starts), saved as chapters.json."""
    from dataclasses import asdict

    from ownscribe.chapters import extract_chapters, write_chapters
    from ownscribe.output.markdown import parse_transcript
    from ownscribe.output.naming import find_transcript
    from ownscribe.summarization import create_summarizer, model_is_cached

    config = ctx.obj["config"]
    path = Path(folder)
    transcript_path = find_transcript(path, ("md",))
    result = parse_transcript(transcript_path.read_text()) if transcript_path else None
    if result is None:
        raise click.ClickException("This recording has no transcript.")
    if config.summarization.backend == "local" and not model_is_cached(config.summarization.model):
        raise click.ClickException("The summary model isn't downloaded yet. Run: ownscribe warmup --summary-model")
    summarizer = create_summarizer(config)
    try:
        chapters = extract_chapters(summarizer, result)
    finally:
        summarizer.close()
    if not chapters:
        raise click.ClickException("The local model found no chapters.")
    write_chapters(path, chapters)
    if as_json:
        click.echo(json.dumps({"chapters": [asdict(c) for c in chapters]}))
    else:
        from ownscribe.actions import _clock

        for chapter in chapters:
            click.echo(f"{_clock(chapter.start):>7}  {chapter.title}" + (f" — {chapter.gist}" if chapter.gist else ""))


def _seconds(value: str) -> float:
    from ownscribe.actions import _parse_clock

    try:
        return float(value)
    except ValueError:
        pass
    seconds = _parse_clock(value)
    if seconds is None:
        raise click.BadParameter(f"{value!r} is not a time (seconds, m:ss or h:mm:ss).")
    return seconds


@cli.command("recall")
@click.option("--text-file", required=True, type=click.Path(exists=True, dir_okay=False),
              help="The live transcript so far.")
@click.option("--exclude", default=None, type=click.Path(file_okay=False), help="A recording folder to leave out.")
@click.option("--limit", default=3, show_default=True, help="At most this many meetings.")
@click.option("--days", default=180, show_default=True, help="Only meetings from the last this many days.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def recall_cmd(ctx: click.Context, text_file: str, exclude: str | None, limit: int, days: int, as_json: bool) -> None:
    """What earlier meetings said about what's being discussed now (no model needed)."""
    from ownscribe.recall import recall

    config = ctx.obj["config"]
    text = Path(text_file).read_text(errors="replace")
    found = recall(config.output.resolved_dir, text, exclude=Path(exclude) if exclude else None,
                   limit=limit, days=days)
    if as_json:
        click.echo(json.dumps(found))
        return
    if not found:
        click.echo("Nothing in earlier meetings matches yet.")
    for item in found:
        click.echo(f"{item['started'][:10]} · {item['title']}\n  {item['text']}\n")


@cli.command("draft")
@click.option("--text-file", required=True, type=click.Path(exists=True, dir_okay=False),
              help="The message to reply to, or the text to rewrite.")
@click.option("--mode", type=click.Choice(["reply", "rewrite", "shorten", "fix", "polish"]), default="reply",
              show_default=True, help="Reply from your meetings, or rewrite, shorten or fix the text.")
@click.option("--note", default="", help="What you want to say (\"yes, but next week\").")
@click.option("--json", "as_json", is_flag=True, help="Print JSON lines (status, token, answer, sources) for apps.")
@click.pass_context
def draft_cmd(ctx: click.Context, text_file: str, mode: str, note: str, as_json: bool) -> None:
    """Draft a reply to a message from what was said in your meetings, or rewrite your own text."""
    from ownscribe.draft import draft

    text = Path(text_file).read_text(errors="replace")
    ctx.exit(draft(ctx.obj["config"], text, mode=mode, note=note, as_json=as_json))


@cli.command("update")
@click.option("--project", required=True, help="The project to write about.")
@click.option("--days", default=7, show_default=True, help="Meetings from the last this many days.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON lines (status, token, answer, sources) for apps.")
@click.option("--status", default=None, help="The status to state (default: the one set in TeamsWatcher).")
@click.pass_context
def update_cmd(ctx: click.Context, project: str, days: int, as_json: bool, status: str | None) -> None:
    """Draft a weekly status email for a project from its recent meetings, plan and commitments."""
    from ownscribe.project_update import draft_update

    ctx.exit(draft_update(ctx.obj["config"], project, days=days, as_json=as_json, status=status))


@cli.command("vocabulary")
@click.pass_context
def vocabulary_cmd(ctx: click.Context) -> None:
    """Print the "Spell these correctly" words as a JSON list (for dictation and captions)."""
    import json

    from ownscribe.summarization import vocabulary_terms

    click.echo(json.dumps(vocabulary_terms(ctx.obj["config"])))


@cli.command("correct")
@click.argument("wrong")
@click.argument("right")
@click.option("--folder", "folders", multiple=True, type=click.Path(exists=True, file_okay=False),
              help="A recording folder (repeat for more). Without it, every meeting.")
@click.option("--remember", is_flag=True, help='Also add RIGHT to "Spell these correctly".')
@click.option("--dry-run", is_flag=True, help="Only count; change nothing.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def correct_cmd(ctx, wrong: str, right: str, folders: tuple[str, ...], remember: bool, dry_run: bool,
                as_json: bool) -> None:
    """Fix a misheard name or term, e.g. ownscribe correct "Will Rocks" "Will Rox" --remember."""
    import json
    from pathlib import Path

    from ownscribe.config import CONFIG_PATH
    from ownscribe.correct import correct, meeting_folders
    from ownscribe.correct import remember as remember_term

    config = ctx.obj["config"]
    targets = [Path(f) for f in folders] or meeting_folders(config.output.resolved_dir)
    try:
        result = correct(targets, wrong, right, dry_run=dry_run)
        result["remembered"] = remember_term(CONFIG_PATH, right) if remember and not dry_run else False
    except ValueError as exc:
        click.echo(f"Error: {exc}", err=True)
        raise SystemExit(1) from None
    if as_json:
        click.echo(json.dumps(result, ensure_ascii=False))
        return
    verb = "Would replace" if dry_run else "Replaced"
    click.echo(f"{verb} {result['replacements']} in {result['meetings']} meeting(s).")
    if result["remembered"]:
        click.echo(f'Added "{right}" to Spell these correctly.')


def _index(config):
    from ownscribe.meetings_index import build_index

    return build_index(config.output.resolved_dir, config.speakers.me_label, config.speakers.them_label)


@cli.command("export-markdown")
@click.argument("dest", type=click.Path(file_okay=False))
@click.option("--project", default=None, help="Only this project (default: every project, plus Index.md).")
@click.option("--json", "as_json", is_flag=True, help="Print the written files as JSON (for apps).")
@click.pass_context
def export_markdown_cmd(ctx: click.Context, dest: str, project: str | None, as_json: bool) -> None:
    """Write a Markdown file per project: commitments, milestones, risks, decisions, meetings, links."""
    from ownscribe.export_markdown import export_markdown

    config = ctx.obj["config"]
    written = export_markdown(config.output.resolved_dir, Path(dest).expanduser(), config.speakers.me_label,
                              config.speakers.them_label, only=project)
    if as_json:
        click.echo(json.dumps([str(p) for p in written]))
        return
    for path in written:
        click.echo(str(path))


@cli.command("index")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def index_cmd(ctx: click.Context, as_json: bool) -> None:
    """Every meeting's decisions, open questions, chapters, action items and people (no model needed)."""
    from ownscribe.meetings_index import to_json

    entries = _index(ctx.obj["config"])
    if as_json:
        click.echo(json.dumps(to_json(entries)))
        return
    for e in entries:
        extra = ", ".join(f"{n} {label}" for n, label in ((len(e.decisions), "decisions"),
                                                         (len(e.questions), "open questions"),
                                                         (len(e.actions), "action items")) if n)
        click.echo(f"{e.started[:16].replace('T', ' ')} · {e.title}" + (f" ({extra})" if extra else ""))


@cli.command("brief")
@click.option("--title", required=True, help="The meeting's title.")
@click.option("--before", default=None, help="Only meetings before this time (ISO, e.g. 2026-12-04T10:00).")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def brief_cmd(ctx: click.Context, title: str, before: str | None, as_json: bool) -> None:
    """What happened last time in a meeting with this title: decisions, open questions and
    action items still open (no model needed)."""
    from ownscribe.briefing import brief, brief_markdown

    b = brief(_index(ctx.obj["config"]), title, before)
    if as_json:
        click.echo(json.dumps(b))
    elif b is None:
        click.echo(f"No earlier meetings called \"{title}\".")
    else:
        click.echo(brief_markdown(b), nl=False)


@cli.command("prep")
@click.option("--title", required=True, help="The meeting about to start, as in the calendar.")
@click.option("--attendee", "attendees", multiple=True, help="Someone invited (repeat for each).")
@click.option("--before", default=None, help="Its start (YYYY-MM-DDTHH:MM); only what came before counts.")
@click.option("--fresh-start", default=None, help="Leave out untouched items from before YYYY-MM-DD.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def prep_cmd(ctx: click.Context, title: str, attendees: tuple[str, ...], before: str | None,
             fresh_start: str | None, as_json: bool) -> None:
    """Before a call: what you owe these people, what they owe you, their emails since last time
    and the questions still open (no model needed)."""
    from ownscribe.prep import prep, prep_markdown

    config = ctx.obj["config"]
    p = prep(_index(config), config.output.resolved_dir, config.speakers.me_label, title, list(attendees), before,
             fresh_start)
    if as_json:
        click.echo(json.dumps(p, ensure_ascii=False))
    elif p is None:
        click.echo(f"Nothing on record for \"{title}\" or the people in it.")
    else:
        click.echo(prep_markdown(p), nl=False)


@cli.command("score")
@click.option("--check", "check_folder", type=click.Path(exists=True, file_okay=False), default=None,
              help="Mark this meeting checked: its action items, as you corrected them, are the right answer.")
@click.option("--uncheck", "uncheck_folder", type=click.Path(file_okay=False), default=None,
              help="Take this meeting out of the checked ones.")
@click.option("--list", "list_only", is_flag=True, help="Only list the checked meetings and past scores.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def score_cmd(ctx: click.Context, check_folder: str | None, uncheck_folder: str | None, list_only: bool,
              as_json: bool) -> None:
    """Score the action items against meetings you've checked: what's missed, extra or given to the
    wrong person, and the change since last time. Uses the local model; no meeting is changed."""
    from pathlib import Path

    from ownscribe import evaluate

    config = ctx.obj["config"]
    root = config.output.resolved_dir
    if check_folder or uncheck_folder:
        if check_folder:
            n = evaluate.check(root, Path(check_folder).resolve())
            message = f"Checked, with {n} action item(s)."
        else:
            evaluate.uncheck(root, Path(uncheck_folder))
            message = "No longer checked."
        rows = evaluate.checked(root)
        click.echo(json.dumps({"checked": [str(f) for f, _ in rows]}) if as_json
                   else f"{message} {len(rows)} meeting(s) checked.")
        return
    rows = evaluate.checked(root)
    if list_only:
        history = evaluate.results(root)
        if as_json:
            click.echo(json.dumps({"checked": [str(f) for f, _ in rows], "results": history,
                                   "summaries": evaluate.summary_slips(root)}, ensure_ascii=False))
            return
        for folder, right in rows:
            click.echo(f"{folder.name}: {len(right)} action item(s)")
        for total in history:
            click.echo(_score_line(total))
        if not rows:
            click.echo("No meetings checked yet.")
        return
    if not rows:
        raise click.ClickException("No meetings are checked yet. Fix a meeting's action items, then run "
                                   "ownscribe score --check FOLDER (or Mark as Checked in TeamsWatcher).")
    from ownscribe.pipeline import create_summarizer

    summarizer = create_summarizer(config)
    try:
        if not summarizer.is_available():
            raise click.ClickException("The summary model isn't available.")
        report = evaluate.score(
            root, summarizer, config.speakers.me_label, config.summarization.model,
            on_progress=lambda n, total, title: click.echo(f"{n}/{total} {title}", err=True))
    finally:
        summarizer.close()
    if as_json:
        click.echo(json.dumps(report, ensure_ascii=False))
        return
    for m in report["meetings"]:
        if "error" in m:
            click.echo(f"{m['title']}: failed ({m['error']})")
            continue
        click.echo(f"{m['title']}: {m['matched']} of {m['right']} found")
        for label, texts in (("missed", m["missed"]), ("extra", m["extra"]),
                             ("wrong owner", [f"{w['text']} ({w['got'] or 'nobody'}, should be "
                                              f"{w['right'] or 'nobody'})" for w in m["wrong_owner"]])):
            for text in texts:
                click.echo(f"  {label}: {text}")
    click.echo("")
    if report["previous"]:
        click.echo("Before: " + _score_line(report["previous"]))
    click.echo("Now:    " + _score_line(report["total"]))
    slips = report["total"]["summaries"]
    click.echo(f"Summaries: {slips['with_slips']} of {slips['summaries']} have a slip "
               f"({slips['stray_none']} stray \"None.\", {slips['attendance']} invitees listed as decisions)")
    voices = report["total"]["voices"]
    if voices:
        click.echo(f"Voices: {voices['people']} remembered, same person {voices['same']}, "
                   f"closest other {voices['other']}")


def _score_line(t: dict) -> str:
    return (f"{t['when'][:10]}: {t['matched']} of {t['right']} found, {t['missed']} missed, {t['extra']} extra, "
            f"{t['wrong_owner']} wrong owner ({t['meetings']} meetings)")


@cli.command("tidy-summaries")
@click.option("--apply", "apply_changes", is_flag=True, help="Fix them (without this, only say what would change).")
@click.pass_context
def tidy_summaries_cmd(ctx: click.Context, apply_changes: bool) -> None:
    """Fix known slips in saved summaries: "None." beside real items, invitees listed as decisions."""
    from ownscribe.output.naming import find_summary, recording_folders
    from ownscribe.pipeline import _replace_notes_summary
    from ownscribe.summarization.tidy import tidy_summary

    changed = 0
    for folder, _ in recording_folders(ctx.obj["config"].output.resolved_dir):
        path = find_summary(folder, ("md",))
        if path is None:
            continue
        text = path.read_text(errors="replace")
        fixed = tidy_summary(text)
        if fixed == text:
            continue
        changed += 1
        if apply_changes:
            _replace_notes_summary(folder, text, fixed.replace("# Meeting Summary", "", 1).strip())
            write_text(path, fixed)
        else:
            click.echo(folder.name)
    click.echo(f"{changed} summar{'y' if changed == 1 else 'ies'} "
               + ("fixed." if apply_changes else "to fix. Run again with --apply."))


@cli.command("digest")
@click.option("--week", default=None, help="The week: 2026-W49, or any date in it. Default: this week.")
@click.option("--highlights", is_flag=True, help="Add highlights written by the local model.")
@click.option("--save", is_flag=True, help="Save it as Digests/<week>.md in the recordings folder.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def digest_cmd(ctx: click.Context, week: str | None, highlights: bool, save: bool, as_json: bool) -> None:
    """A week of meetings: decisions, open questions, action items and who you met."""
    from ownscribe.briefing import digest, digest_markdown, digest_path, week_of, write_highlights

    config = ctx.obj["config"]
    try:
        monday = week_of(week)
    except ValueError:
        raise click.ClickException(f"Not a week or date: {week}") from None
    d = digest(_index(config), monday)
    if highlights and d["meetings"]:
        from ownscribe.summarization import create_summarizer

        summarizer = create_summarizer(config)
        try:
            d["highlights"] = write_highlights(summarizer, d)
        except Exception as exc:  # highlights are a nicety; the digest stands without them
            click.echo(f"Couldn't write highlights: {exc}", err=True)
        finally:
            summarizer.close()
    text = digest_markdown(d)
    if save:
        path = digest_path(config.output.resolved_dir, d["week"])
        path.parent.mkdir(parents=True, exist_ok=True)
        write_text(path, text)
        d["path"] = str(path)
    if as_json:
        click.echo(json.dumps(d))
    else:
        click.echo(text, nl=False)


@cli.command("import")
@click.argument("media", type=click.Path(exists=True, dir_okay=False))
@click.option("--title", default="", help="The meeting's name (otherwise written from what was said).")
@click.option("--started", default=None, help="When it was recorded (ISO, e.g. 2026-12-04T10:00). "
              "Default: the file's date.")
@click.option("--memo", is_flag=True, help="It's a voice memo: just you, summarized as notes and to-dos.")
@click.pass_context
def import_cmd(ctx: click.Context, media: str, title: str, started: str | None, memo: bool) -> None:
    """Transcribe and summarize an audio or video file (a Zoom recording, a phone memo…) as a
    new meeting. The voices are told apart, as for people in a room."""
    from datetime import datetime

    from ownscribe.pipeline import run_import

    config = ctx.obj["config"]
    if config.kind == "call":  # one track with everyone on it, as in a room
        config.kind = "memo" if memo else "room"
    when = None
    if started:
        try:
            when = datetime.fromisoformat(started)
        except ValueError:
            raise click.BadParameter("use an ISO date and time, e.g. 2026-12-04T10:00",
                                     param_hint="--started") from None
    run_import(config, media, title=title.strip(), started=when)


@cli.command("project")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.argument("name", required=False)
@click.option("--none", "no_project", is_flag=True, help="This meeting belongs to no project.")
@click.option("--auto", is_flag=True, help="Go back to working out the project from the title.")
def project_cmd(folder: str, name: str | None, no_project: bool, auto: bool) -> None:
    """Put a recording under a project (client, team…)."""
    from ownscribe.projects import set_project

    if auto:
        set_project(Path(folder), None)
    elif no_project or name is not None:
        set_project(Path(folder), "" if no_project else name)
    else:
        raise click.UsageError("Give a project name, --none or --auto.")


@cli.command("backfill")
@click.option("--summaries/--no-summaries", default=True, help="Write missing summaries.")
@click.option("--actions/--no-actions", "with_actions", default=True, help="List missing action items.")
@click.option("--chapters/--no-chapters", default=True, help="Find missing chapters.")
@click.option("--topics/--no-topics", default=False,
              help='Add the topic to titles many meetings share ("Weekly sync · Label printing fix"). Off by default.')
@click.option("--plan", "plan_only", is_flag=True, help="Only say what's missing; change nothing.")
@click.option("--json", "as_json", is_flag=True, help="Print one JSON object per line (for apps).")
@click.pass_context
def backfill_cmd(ctx: click.Context, summaries: bool, with_actions: bool, chapters: bool, topics: bool,
                 plan_only: bool, as_json: bool) -> None:
    """Catch older recordings up: missing summaries, action items and chapters (newest first,
    with the local summary model). Stop any time; running it again carries on."""
    import sys

    from ownscribe.backfill import plan, run
    from ownscribe.summarization import model_is_cached

    config = ctx.obj["config"]
    steps = tuple(s for s, on in (("summary", summaries), ("actions", with_actions), ("chapters", chapters),
                                  ("topic", topics)) if on)
    jobs = plan(config, steps)
    counts = {step: sum(step in j.steps for j in jobs) for step in ("summary", "actions", "chapters", "topic")}

    def emit(event: dict) -> None:
        if as_json:
            click.echo(json.dumps(event), nl=True)
            sys.stdout.flush()
        elif event["event"] == "step":
            click.echo(f"[{event['position']}/{event['total']}] {event['step']}: {event['title']}")
        elif event["event"] == "failed":
            click.echo(f"  failed: {event['error']}", err=True)

    emit({"event": "plan", "meetings": len(jobs), "steps": sum(len(j.steps) for j in jobs), **counts})
    if not as_json:
        click.echo(f"{len(jobs)} meeting(s): {counts['summary']} summaries, {counts['actions']} action item "
                   f"lists, {counts['chapters']} chapter lists, {counts['topic']} titles to write.")
    if plan_only or not jobs:
        return
    if config.summarization.backend == "local" and not model_is_cached(config.summarization.model):
        raise click.ClickException("The summary model isn't downloaded yet. Run: ownscribe warmup --summary-model")
    done, failed = run(config, jobs, emit)
    emit({"event": "finished", "done": done, "failed": failed})
    if failed:
        raise SystemExit(1)


@cli.command("rename")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.argument("title")
@click.pass_context
def rename_cmd(ctx: click.Context, folder: str, title: str) -> None:
    """Give a recording a new title; prints its folder's new path."""
    from ownscribe.rename import rename_recording

    try:
        click.echo(rename_recording(Path(folder), title, ctx.obj["config"]))
    except (ValueError, OSError) as exc:
        raise click.ClickException(str(exc)) from exc


@cli.command("rename-many")
@click.argument("folders_and_titles", nargs=-1, required=True, metavar="FOLDER TITLE [FOLDER TITLE]...")
@click.option("--json", "as_json", is_flag=True, help="Print what happened as JSON.")
@click.pass_context
def rename_many_cmd(ctx: click.Context, folders_and_titles: tuple[str, ...], as_json: bool) -> None:
    """Give several recordings new titles in one go."""
    from ownscribe.rename import rename_recordings

    if len(folders_and_titles) % 2:
        raise click.UsageError("Give a title after each folder.")
    pairs = [(Path(f), t) for f, t in zip(folders_and_titles[::2], folders_and_titles[1::2], strict=True)]
    rows = rename_recordings(pairs, ctx.obj["config"])
    if as_json:
        click.echo(json.dumps(rows, ensure_ascii=False))
        return
    for row in rows:
        click.echo(f"Couldn't rename {row['was']}: {row['error']}" if row["error"] else Path(row["folder"]).name)


@cli.command("merge")
@click.argument("first", type=click.Path(exists=True, file_okay=False))
@click.argument("second", type=click.Path(exists=True, file_okay=False))
@click.option("--summarize", "then_summarize", is_flag=True, help="Write the summary again for the whole call.")
@click.pass_context
def merge_cmd(ctx: click.Context, first: str, second: str, then_summarize: bool) -> None:
    """Join a call recorded in two pieces into one recording (the second goes to the Trash)."""
    from ownscribe.merge import merge_recordings

    try:
        folder = merge_recordings(Path(first), Path(second), ctx.obj["config"].output.resolved_dir)
    except ValueError as exc:
        raise click.ClickException(str(exc)) from None
    click.echo(f"Merged into {folder}")
    if then_summarize:
        from ownscribe.output.naming import find_transcript
        from ownscribe.pipeline import run_summarize

        transcript = find_transcript(folder, ("md",))
        if transcript is not None:
            run_summarize(ctx.obj["config"], str(transcript), keep_title=True)


@cli.command("cut")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.argument("start")
@click.argument("end")
@click.option("--keep-audio", is_flag=True, help="Leave the audio as it is.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def cut_cmd(ctx: click.Context, folder: str, start: str, end: str, keep_audio: bool, as_json: bool) -> None:
    """Remove what was said from START to END (seconds or m:ss) from a recording's transcript,
    and silence the audio there."""
    from ownscribe.pipeline import audio_folder_of
    from ownscribe.transcript_edit import cut_range

    config = ctx.obj["config"]
    try:
        changed = cut_range(Path(folder), _seconds(start), _seconds(end), audio=not keep_audio,
                            audio_folder=audio_folder_of(config, Path(folder)))
    except ValueError as exc:
        raise click.ClickException(str(exc)) from None
    if as_json:
        click.echo(json.dumps(changed))
    elif not changed["removed"] and not changed["audio_silenced"]:
        click.echo("Nothing was said in that stretch.")
    else:
        click.echo(f"Removed {changed['removed']} line(s)" + (" and silenced the audio." if changed["audio_silenced"]
                                                                else "."))
    if changed["audio_left"]:  # an error, so nobody thinks it can't be heard any more
        raise click.ClickException("The words are gone, but they can still be heard. These files couldn't be "
                                   f"changed: {', '.join(changed['audio_left'])}")


@cli.command()
@click.argument("directory", type=click.Path(exists=True, file_okay=False))
@click.option("--model", default=None, help="Whisper model size (tiny, base, small, medium, large-v3).")
@click.option("--language", default=None, help="Language code for transcription (e.g. en, de, fr).")
@click.option("--template", default=None, help="Summarization template (meeting, lecture, brief, or custom).")
@click.pass_context
def resume(
    ctx: click.Context, directory: str,
    model: str | None, language: str | None, template: str | None,
) -> None:
    """Resume a partially-completed pipeline in a meeting directory."""
    config = ctx.obj["config"]
    if model:
        config.transcription.model = model
    if language:
        config.transcription.language = language
    if template:
        config.summarization.template = template

    from ownscribe.pipeline import run_resume
    run_resume(config, directory)


@cli.command()
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def recover(ctx: click.Context, as_json: bool) -> None:
    """Write up recordings that were cut off: the Mac restarted, or something crashed during a call.

    Ones being recorded or written up right now are left alone."""
    import signal

    from ownscribe.pipeline import run_recover

    def stop(_signal, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)  # as Ctrl+C: what it's on stays marked, for next time
    if as_json:
        with contextlib.redirect_stdout(sys.stderr):  # keeps stdout for the JSON
            rows = run_recover(ctx.obj["config"])
        click.echo(json.dumps({"recordings": rows}, ensure_ascii=False))
        return
    rows = run_recover(ctx.obj["config"])
    if not rows:
        click.echo("No recordings were cut off.")
    for row in rows:
        click.echo(f"{row['status'].replace('_', ' ').capitalize()}: {Path(row['folder']).name}"
                   + (f" ({row['error']})" if row.get("error") else ""))


def _backup_job(work, as_json: bool) -> None:
    """Runs *work*(on_progress), printing its progress and result (JSON lines, for apps)."""
    import signal

    from ownscribe.backup import BackupError

    def stop(_signal, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, stop)  # so a stopped one cleans up after itself
    last = -1

    def on_progress(done: int, total: int) -> None:
        nonlocal last
        percent = int(100 * done / total) if total else 100
        if as_json and percent != last:
            click.echo(json.dumps({"event": "progress", "percent": percent}))
        last = percent

    try:
        result = work(on_progress)
    except (BackupError, OSError) as exc:
        if not as_json:
            raise click.ClickException(str(exc)) from None
        click.echo(json.dumps({"event": "error", "message": str(exc)}, ensure_ascii=False))
        raise SystemExit(1) from None
    if as_json:
        click.echo(json.dumps({"event": "done", **result}, ensure_ascii=False))
    else:
        for key, value in result.items():
            click.echo(f"{key.replace('_', ' ').capitalize()}: {value}")


@cli.command("backup")
@click.argument("file", required=False, type=click.Path(dir_okay=False, path_type=Path))
@click.option("--audio", is_flag=True, help="Saved recordings too.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON lines (for apps).")
@click.pass_context
def backup_cmd(ctx: click.Context, file: Path | None, audio: bool, as_json: bool) -> None:
    """Save your meetings, voices and settings to FILE (a zip). Without FILE: how big it would be."""
    from ownscribe import backup

    config = ctx.obj["config"]
    _backup_job(lambda p: backup.back_up(config, file, audio, p) if file else backup.measure(config), as_json)


@cli.command("restore")
@click.argument("file", type=click.Path(exists=True, dir_okay=False, path_type=Path))
@click.option("--look", "only_look", is_flag=True, help="Only say what's in it.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON lines (for apps).")
@click.pass_context
def restore_cmd(ctx: click.Context, file: Path, only_look: bool, as_json: bool) -> None:
    """Put a backup back. Meetings already here stay as they are; settings and voices are replaced,
    after the ones from before are put aside."""
    from ownscribe import backup

    config = ctx.obj["config"]
    _backup_job(lambda p: backup.look(file) if only_look else backup.restore(config, file, p), as_json)


@cli.command()
def apps() -> None:
    """List running apps with PIDs for use with --pid."""
    from ownscribe.audio.coreaudio import CoreAudioRecorder
    recorder = CoreAudioRecorder()
    click.echo(recorder.list_apps())


@cli.command("config")
def config_cmd() -> None:
    """Open the configuration file in your editor."""
    path = ensure_config_file()
    editor = os.environ.get("EDITOR", "nano")
    click.echo(f"Opening {path} with {editor}...")
    subprocess.run([editor, str(path)])


@cli.group()
def settings() -> None:
    """Read or change settings in config.toml (used by TeamsWatcher's Settings window)."""


@settings.command("show")
def settings_show() -> None:
    """Print the editable settings as JSON."""
    import json

    from ownscribe.config import CONFIG_PATH
    from ownscribe.settings_file import current_values

    click.echo(json.dumps(current_values(CONFIG_PATH), indent=2, ensure_ascii=False))


@settings.command("set")
@click.option("--json", "changes_json", required=True, help='Changes as JSON, e.g. \'{"speakers.me": "Robin"}\'.')
def settings_set(changes_json: str) -> None:
    """Change settings, keeping the rest of config.toml (comments included) as it is."""
    import json

    from ownscribe.config import CONFIG_PATH
    from ownscribe.settings_file import SettingsError, apply_changes

    try:
        changes = json.loads(changes_json)
        if not isinstance(changes, dict):
            raise SettingsError("--json must be an object")
        apply_changes(CONFIG_PATH, changes)
    except (ValueError, OSError) as exc:  # SettingsError and JSON errors are ValueErrors
        click.echo(f"Error: {exc}", err=True)
        raise SystemExit(1) from None
    click.echo(f"Saved {CONFIG_PATH}")


@cli.group()
def speakers() -> None:
    """See and name the other people in a recording."""


@speakers.command("name")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.argument("names", nargs=-1, required=True)
@click.option(
    "--remember/--no-remember",
    default=None,
    help="Save the named voices so later calls recognize them (default: the remember_voices setting).",
)
@click.option("--json", "as_json", is_flag=True, help="Print the result as JSON.")
@click.pass_context
def speakers_name(
    ctx: click.Context, folder: str, names: tuple[str, ...], remember: bool | None, as_json: bool
) -> None:
    """Rename speakers in a recording: ownscribe speakers name FOLDER "Speaker 1=Sarah" "Speaker 2=Mike".

    Updates the transcript, notes, summary and the notes copy (if any). Giving two
    speakers the same name makes them one speaker.
    """
    import json
    from pathlib import Path

    from ownscribe.output.export import resolve_export_dir
    from ownscribe.speakers.rename import notes_copy_path, rename_speakers

    config = ctx.obj["config"]
    mapping: dict[str, str] = {}
    for item in names:
        old, sep, new = item.partition("=")
        if not sep or not old.strip():
            click.echo(f'Error: "{item}" should look like "Speaker 1=Sarah".', err=True)
            raise SystemExit(2)
        mapping[old.strip()] = new.strip()
    if remember is None:
        remember = config.speakers.remember_voices
    folder_path = Path(folder).resolve()
    copy = notes_copy_path(resolve_export_dir(config.export.copy_target), folder_path)
    result = rename_speakers(folder_path, mapping, remember=remember, extra_notes=[copy] if copy else [])
    if as_json:
        click.echo(json.dumps({
            "changed": [str(p) for p in result.changed_files],
            "remembered": result.remembered,
            "problems": result.problems,
        }))
    else:
        for path in result.changed_files:
            click.echo(f"Updated {path}")
        if result.remembered:
            click.echo("Remembered: " + ", ".join(result.remembered))
        for problem in result.problems:
            click.echo(f"Warning: {problem}", err=True)
    if result.problems:
        raise SystemExit(1)


@speakers.command("clues")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.option("--apply", "apply_names", is_flag=True,
              help="Also name the speakers the conversation shows more than once.")
@click.option("--undo", "undo_name", default=None, help="Put back a speaker named automatically (give the name).")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
@click.pass_context
def speakers_clues(ctx: click.Context, folder: str, apply_names: bool, undo_name: str | None, as_json: bool) -> None:
    """Find names the conversation gives away ("hey Mike…" and Mike answers), with the lines that show it.

    Saves them as suggestions in speakers.json. No model needed.
    """
    import json
    from pathlib import Path

    from ownscribe.output.export import resolve_export_dir
    from ownscribe.speakers.clues import apply_clues, undo_auto
    from ownscribe.speakers.rename import notes_copy_path

    config = ctx.obj["config"]
    folder_path = Path(folder).resolve()
    copy = notes_copy_path(resolve_export_dir(config.export.copy_target), folder_path)
    extra = [copy] if copy else None
    if undo_name:
        ok = undo_auto(folder_path, undo_name, extra_notes=extra)
        click.echo(json.dumps({"undone": ok}) if as_json else ("Put back." if ok else "Nothing to undo."))
        if not ok:
            raise SystemExit(1)
        return
    done = apply_clues(folder_path, auto=apply_names, extra_notes=extra)
    if as_json:
        click.echo(json.dumps(done, ensure_ascii=False))
        return
    for verdict in done.get("verdicts", []):
        how = "named" if verdict["speaker"] in done["named"] else "suggested"
        click.echo(f"{verdict['speaker']} → {verdict['name']} ({how}, {verdict['count']} clue(s))")
        for clue in verdict["clues"]:
            click.echo(f"    [{int(clue['at']) // 60}:{int(clue['at']) % 60:02d}] {clue['said_by']}: {clue['text']}")
    if not done.get("verdicts"):
        click.echo("No names found in the conversation.")


@speakers.command("ignore")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.argument("labels", nargs=-1, required=True)
@click.option("--undo", is_flag=True, help="Ask about these voices again.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON (for apps).")
def speakers_ignore(folder: str, labels: tuple[str, ...], undo: bool, as_json: bool) -> None:
    """Stop asking about unnamed voices: ownscribe speakers ignore FOLDER "Speaker 7".

    For a voice you won't name, such as several people mixed into one. It keeps its label in
    the transcript. --undo asks about it again.
    """
    import json
    from pathlib import Path

    from ownscribe.speakers.assign import set_ignored

    changed = set_ignored(Path(folder).resolve(), list(labels), ignored=not undo)
    if as_json:
        click.echo(json.dumps({"ignored" if not undo else "restored": changed}, ensure_ascii=False))
    elif changed:
        click.echo(("Asking about again: " if undo else "Ignored: ") + ", ".join(changed))
    else:
        click.echo("Nothing changed.")


@cli.group()
def actions() -> None:
    """Action items from your meetings (who does what, by when)."""


@actions.command("list")
@click.option("--open", "open_only", is_flag=True, help="Only items not yet done.")
@click.option("--json", "as_json", is_flag=True, help="Print JSON.")
@click.pass_context
def actions_list(ctx: click.Context, open_only: bool, as_json: bool) -> None:
    """Every meeting's action items, newest meeting first."""
    import json

    from ownscribe.actions import all_actions

    rows = all_actions(ctx.obj["config"].output.resolved_dir, open_only=open_only)
    if as_json:
        click.echo(json.dumps(rows, ensure_ascii=False))
        return
    if not rows:
        click.echo("No action items yet.")
        return
    meeting = None
    for row in rows:
        if row["folder"] != meeting:
            meeting = row["folder"]
            click.echo(f"\n{row['started'].replace('T', ' ')} · {row['meeting']}")
        box = "[x]" if row["done"] else "[ ]"
        extra = ", ".join(x for x in (row.get("owner"), row.get("due")) if x)
        click.echo(f"  {box} {row['text']}" + (f" ({extra})" if extra else ""))


@actions.command("extract")
@click.argument("folders", nargs=-1, type=click.Path(exists=True, file_okay=False))
@click.option("--missing", is_flag=True, help="Every recording that has no action items list yet.")
@click.option("--days", type=int, default=None, help="Recordings from the last N days (with --missing: only those).")
@click.option("--since", default=None, help="Recordings on or after YYYY-MM-DD (with --missing: only those).")
@click.pass_context
def actions_extract(
    ctx: click.Context, folders: tuple[str, ...], missing: bool, days: int | None, since: str | None,
) -> None:
    """List the action items of older recordings (uses the local summary model).

    Extracting again keeps items you ticked off.
    """
    from datetime import date, timedelta
    from pathlib import Path

    from ownscribe.actions import ACTIONS_FILE, extract_actions, write_actions
    from ownscribe.corrections import load as load_corrections
    from ownscribe.output.export import started_at
    from ownscribe.output.markdown import parse_transcript
    from ownscribe.output.naming import find_transcript, recording_folders
    from ownscribe.pipeline import create_summarizer

    config = ctx.obj["config"]
    targets = [Path(f).resolve() for f in folders]
    first_day = None
    if since:
        try:
            first_day = date.fromisoformat(since)
        except ValueError:
            raise click.BadParameter("use YYYY-MM-DD", param_hint="--since") from None
    if days is not None:
        first_day = max(first_day or date.min, date.today() - timedelta(days=max(0, days - 1)))
    if missing or first_day:
        for f, parsed in recording_folders(config.output.resolved_dir):
            if missing and (f / ACTIONS_FILE).exists():
                continue
            if first_day:
                try:
                    if parsed.started.date() < first_day:
                        continue
                except ValueError:
                    continue
            if f not in targets:
                targets.append(f)
    if not targets:
        click.echo("Nothing to do: name recording folders, or use --missing, --days or --since.")
        return
    summarizer = create_summarizer(config)
    failed: list[str] = []
    try:
        if not summarizer.is_available():
            click.echo("Error: the summary model isn't available.", err=True)
            raise SystemExit(1)
        for folder in targets:
            transcript = find_transcript(folder, ("md",))
            result = parse_transcript(transcript.read_text(errors="replace")) if transcript else None
            if result is None:
                click.echo(f"Skipped (no transcript): {folder.name}")
                continue
            try:
                items = extract_actions(summarizer, result, config.speakers.me_label, started_at(folder).date(),
                                        learned=load_corrections(config.output.resolved_dir))
            except Exception as exc:  # model failure: leave any existing list alone
                failed.append(folder.name)
                click.echo(f"Failed ({exc}): {folder.name}", err=True)
                continue
            write_actions(folder, items)
            click.echo(f"{len(items)} action item(s): {folder.name}")
    finally:
        summarizer.close()
    if failed:
        click.echo(f"{len(failed)} recording(s) failed; run the same command again to retry them.", err=True)
        raise SystemExit(1)


@actions.command("done")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.argument("item_id")
@click.option("--undo", is_flag=True, help="Mark it as not done.")
def actions_done(folder: str, item_id: str, undo: bool) -> None:
    """Tick off an action item (its id is in actions list --json)."""
    from pathlib import Path

    from ownscribe.actions import set_done

    if not set_done(Path(folder), item_id, not undo):
        click.echo(f"Error: no action item {item_id} in {folder}", err=True)
        raise SystemExit(1)


@cli.group()
def commitments() -> None:
    """What you owe and what others owe you, from meetings and typed in, across projects."""


@commitments.command("list")
@click.option("--open", "open_only", is_flag=True, help="Only items not yet done.")
@click.option("--mine", "which", flag_value="mine", help="Only what you owe.")
@click.option("--waiting", "which", flag_value="theirs", help="Only what others owe you.")
@click.option("--project", default=None, help="Only this project (\"\" for none).")
@click.option("--json", "as_json", is_flag=True, help="Print JSON.")
@click.pass_context
def commitments_list(ctx: click.Context, open_only: bool, which: str | None, project: str | None,
                     as_json: bool) -> None:
    """Every commitment, with where it came from."""
    import json

    from ownscribe.commitments import NOBODY, all_commitments

    config = ctx.obj["config"]
    rows = all_commitments(config.output.resolved_dir, config.speakers.me_label, open_only=open_only)
    if which == "mine":
        rows = [r for r in rows if r["direction"] in ("mine", NOBODY)]
    elif which:
        rows = [r for r in rows if r["direction"] == which]
    if project is not None:
        rows = [r for r in rows if (r["project"] or "").lower() == project.strip().lower()]
    if as_json:
        click.echo(json.dumps(rows, ensure_ascii=False))
        return
    if not rows:
        click.echo("No commitments.")
        return
    for row in rows:
        box = "[x]" if row["done"] else "[ ]"
        source = "typed" if row["source"] == "typed" else f"{row['meeting']}, {(row['started'] or '')[:10]}"
        extra = ", ".join(x for x in (row.get("owner"), row.get("due_date") or row.get("due"), row["project"]) if x)
        click.echo(f"{box} {row['text']}" + (f" ({extra})" if extra else "") + f"  · {source}")


@commitments.command("add")
@click.argument("text")
@click.option("--owner", default=None, help="Who owes it (default: you).")
@click.option("--project", default=None, help="Project name.")
@click.option("--due", "due_date", default=None, help="Due date, YYYY-MM-DD.")
@click.pass_context
def commitments_add(ctx: click.Context, text: str, owner: str | None, project: str | None,
                    due_date: str | None) -> None:
    """Type in a commitment that didn't come from a meeting."""
    import re

    from ownscribe.commitments import add

    if due_date and not re.fullmatch(r"\d{4}-\d{2}-\d{2}", due_date):
        click.echo("Error: --due must be YYYY-MM-DD", err=True)
        raise SystemExit(1)
    config = ctx.obj["config"]
    item = add(config.output.resolved_dir, text, owner=owner or config.speakers.me_label, project=project,
               due_date=due_date)
    click.echo(item.id)


@commitments.command("set")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.argument("item_id")
@click.option("--owner", default=None)
@click.option("--project", default=None)
@click.option("--due", "due_date", default=None, help="YYYY-MM-DD, or \"\" to clear.")
@click.option("--done/--not-done", default=None)
@click.option("--dismiss", is_flag=True, help="Not a commitment: hide it everywhere.")
@click.option("--note", default=None, help='What you did, e.g. "Sent the runbook". "" clears it.')
def commitments_set(folder: str, item_id: str, owner, project, due_date, done, dismiss, note) -> None:
    """Change one commitment (FOLDER and ID are in list --json)."""
    from pathlib import Path

    from ownscribe.commitments import update

    fields = {k: (v or None) for k, v in (("owner", owner), ("project", project), ("due_date", due_date))
              if v is not None}
    if done is not None:
        fields["done"] = done
    if dismiss:
        fields["dismissed"] = True
    if note is not None:
        fields["done_note"] = note.strip() or None
    if not fields:
        click.echo("Nothing to change.", err=True)
        raise SystemExit(1)
    if not update(Path(folder), item_id, **fields):
        click.echo(f"Error: no item {item_id} in {folder}", err=True)
        raise SystemExit(1)


@commitments.command("suggest")
@click.option("--days", type=int, default=45, help="Look at meetings and emails from the last N days.")
@click.option("--json", "as_json", is_flag=True)
@click.pass_context
def commitments_suggest(ctx: click.Context, days: int, as_json: bool) -> None:
    """Open items that a later meeting or email seems to settle. Changes nothing."""
    import json

    from ownscribe.commitments import suggest

    config = ctx.obj["config"]
    rows = suggest(config.output.resolved_dir, config.speakers.me_label, days=days)
    if as_json:
        click.echo(json.dumps(rows, ensure_ascii=False))
        return
    for row in rows:
        source = f"{row['source_title']}, {row['source_date'][:10]}"
        click.echo(f"Looks done? {row['text']}\n  “{row['evidence']}” ({source})")
    if not rows:
        click.echo("No suggestions.")


@commitments.command("reject")
@click.argument("folder")
@click.argument("item_id")
@click.argument("source")
@click.pass_context
def commitments_reject(ctx: click.Context, folder: str, item_id: str, source: str) -> None:
    """Say "not done" to a suggestion, so it isn't shown again for that evidence."""
    from ownscribe.commitments import reject

    reject(ctx.obj["config"].output.resolved_dir, folder, item_id, source)


@cli.group()
def email() -> None:
    """Emails as a source of commitments (drag them into TeamsWatcher, or import .eml files)."""


@email.command("import")
@click.argument("files", nargs=-1, required=True, type=click.Path(exists=True, dir_okay=False))
@click.option("--project", default=None, help="File them under this project.")
@click.option("--meeting", default=None, type=click.Path(exists=True, file_okay=False),
              help="A meeting folder they belong to.")
@click.option("--extract/--no-extract", default=True, help="Find commitments with the local model.")
@click.option("--json", "as_json", is_flag=True, help="One JSON line per file.")
@click.pass_context
def email_import(ctx: click.Context, files: tuple[str, ...], project: str | None, meeting: str | None,
                 extract: bool, as_json: bool) -> None:
    """Copy .eml files in. The same email twice is skipped; a copy under a new id is reported."""
    import json
    from pathlib import Path

    from ownscribe.corrections import load as load_corrections
    from ownscribe.emails import import_email, list_missed

    config = ctx.obj["config"]
    summarizer = None
    if extract and config.summarization.enabled:
        from ownscribe.pipeline import create_summarizer

        summarizer = create_summarizer(config)
        if not summarizer.is_available():
            summarizer.close()
            summarizer = None
            click.echo("The summary model isn't available: emails are filed without commitments.", err=True)
    learned = load_corrections(config.output.resolved_dir) if summarizer is not None else None
    try:
        if summarizer is not None:
            list_missed(config.output.resolved_dir, summarizer, config.speakers.me_label)
        for path in files:
            if not path.lower().endswith(".eml"):
                result = {"status": "unsupported", "file": path, "subject": Path(path).name}
            else:
                try:
                    result = import_email(config.output.resolved_dir, Path(path), project=project, meeting=meeting,
                                          summarizer=summarizer, me=config.speakers.me_label, learned=learned)
                except Exception as exc:  # one bad file shouldn't stop the rest
                    result = {"status": "failed", "error": str(exc), "subject": Path(path).name}
                result["file"] = path
            if as_json:
                click.echo(json.dumps(result, ensure_ascii=False), nl=True)
            else:
                notes = {"added": f"added ({result.get('items', 0)} commitments)",
                         "updated": f"newer email in a thread already in: updated "
                                    f"({result.get('items', 0)} new commitments)",
                         "older": "an older email of a thread already in, skipped",
                         "duplicate": "already in (same email)",
                         "copy": "looks like a copy of one already in", "unsupported": "not an .eml file",
                         "failed": "failed: " + result.get("error", "")}
                click.echo(f"{result.get('subject')}: {notes.get(result['status'], result['status'])}")
    finally:
        if summarizer is not None:
            summarizer.close()


@email.command("sync")
@click.option("--days", type=click.IntRange(min=0), default=30, show_default=True,
              help="Only emails sent in the last this many days. 0: every email Mail has on this Mac.")
@click.option("--limit", type=int, default=40, help="File at most this many per run (the rest next time).")
@click.option("--extract/--no-extract", default=True, help="Find commitments with the local model.")
@click.option("--dry-run", is_flag=True, help="Only say what would be filed.")
@click.option("--json", "as_json", is_flag=True)
@click.pass_context
def email_sync(ctx: click.Context, days: int, limit: int, extract: bool, dry_run: bool, as_json: bool) -> None:
    """File new emails from Apple Mail under their projects (needs Full Disk Access).

    An email is filed when it continues a filed thread, has a project's keywords in its
    subject, or comes from a company or people only ever filed under one project.
    """
    import json

    from ownscribe.mail_sync import sync

    config = ctx.obj["config"]
    summarizer = None
    if extract and not dry_run and config.summarization.enabled:
        from ownscribe.pipeline import create_summarizer

        summarizer = create_summarizer(config)
        if not summarizer.is_available():
            summarizer.close()
            summarizer = None
    try:
        result = sync(config.output.resolved_dir, summarizer=summarizer, me=config.speakers.me_label,
                      days=days, limit=limit, dry_run=dry_run)
    finally:
        if summarizer is not None:
            summarizer.close()
    if as_json:
        click.echo(json.dumps(result, ensure_ascii=False))  # an error is in the JSON, for apps
        return
    if result.get("error"):
        click.echo(f"Error: {result['message']} Allow it in System Settings, Privacy & Security, "
                   "Full Disk Access.", err=True)
        raise SystemExit(1)
    for row in result["filed"]:
        click.echo(f"{row['project'] or 'No project'}: {row['subject']} ({row['status']}, by {row['reason']})")
    skipped = sum(result["skipped"].values())
    click.echo(f"{len(result['filed'])} filed, {result['unsorted']} with no project, {skipped} skipped"
               + (f", {result['left']} left for next time" if result["left"] else "") + ".")


@email.command("unsorted")
@click.option("--file", "file_ids", multiple=True, help="File this one (its id) under --project.")
@click.option("--project", default="", help="With --file: the project.")
@click.option("--skip", "skip_ids", multiple=True, help="Take this one (its id) off the list.")
@click.option("--ignore-sender", is_flag=True, help="With --skip: never list emails from that address again.")
@click.option("--extract/--no-extract", default=True, help="With --file: find commitments with the local model.")
@click.option("--json", "as_json", is_flag=True)
@click.pass_context
def email_unsorted(ctx: click.Context, file_ids: tuple[str, ...], project: str, skip_ids: tuple[str, ...],
                   ignore_sender: bool, extract: bool, as_json: bool) -> None:
    """Emails to you that sync found no project for: list them, file them or take them off."""
    import json

    from ownscribe.mail_sync import file_unsorted, read_unsorted, skip_unsorted

    config = ctx.obj["config"]
    root = config.output.resolved_dir
    if skip_ids:
        skip_unsorted(root, list(skip_ids), sender=ignore_sender)
    results = []
    if file_ids:
        if not project.strip():
            raise click.UsageError("--file needs --project.")
        summarizer = None
        if extract and config.summarization.enabled:
            from ownscribe.pipeline import create_summarizer

            summarizer = create_summarizer(config)
            if not summarizer.is_available():
                summarizer.close()
                summarizer = None
        try:
            results = file_unsorted(root, list(file_ids), project.strip(), summarizer, config.speakers.me_label)
        finally:
            if summarizer is not None:
                summarizer.close()
    rows = read_unsorted(root)["emails"]
    if as_json:
        click.echo(json.dumps({"emails": rows, "filed": results}, ensure_ascii=False))
        return
    for r in results:
        click.echo(f"{r['status']}: {r['subject']}")
    for r in rows:
        click.echo(f"{r['id']}  {(r.get('sent') or '')[:10]}  {r['from']}: {r['subject']}")
    if not rows and not results:
        click.echo("Nothing unsorted.")


@email.command("show")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
def email_show(folder: str) -> None:
    """An imported email as JSON, ready to read: headers, a safe HTML page, attachments."""
    import json
    from pathlib import Path

    from ownscribe.emails import show_email

    click.echo(json.dumps(show_email(Path(folder)), ensure_ascii=False))


@email.command("save-attachment")
@click.argument("folder", type=click.Path(exists=True, file_okay=False))
@click.argument("name")
@click.argument("dest", type=click.Path(file_okay=False))
def email_save_attachment(folder: str, name: str, dest: str) -> None:
    """Save one attachment of an imported email into DEST; prints the file written."""
    from pathlib import Path

    from ownscribe.emails import save_attachment

    Path(dest).expanduser().mkdir(parents=True, exist_ok=True)
    click.echo(str(save_attachment(Path(folder), name, Path(dest).expanduser())))


@email.command("list")
@click.option("--project", default=None)
@click.pass_context
def email_list(ctx: click.Context, project: str | None) -> None:
    """Imported emails as JSON, newest first."""
    import json

    from ownscribe.actions import read_actions
    from ownscribe.emails import all_emails

    rows = []
    for folder, info in all_emails(ctx.obj["config"].output.resolved_dir):
        if project is not None and (info.get("project") or "") != project:
            continue
        items = [i for i in read_actions(folder) if not i.dismissed]
        rows.append({**info, "folder": str(folder), "items": len(items), "open": sum(not i.done for i in items)})
    click.echo(json.dumps(rows, ensure_ascii=False))


@cli.command("mcp")
@click.option("--call", "tool", metavar="TOOL", help="Run one tool, print its answer and stop.")
@click.option("--args", "arguments", default="{}", metavar="JSON", help="What to give that tool.")
@click.pass_context
def mcp_cmd(ctx: click.Context, tool: str | None, arguments: str) -> None:
    """Read-only MCP server (stdio) so Claude and other agents can search your meetings.

    Add it to Claude Code with: claude mcp add --scope user teamswatcher -- ownscribe mcp
    """
    from ownscribe.mcp_server import call, serve

    if tool is None:
        serve(ctx.obj["config"])
        return
    try:
        given = json.loads(arguments)
    except ValueError as e:
        raise click.ClickException(f"--args isn't JSON: {e}") from None
    if not isinstance(given, dict):
        raise click.ClickException("--args has to be a JSON object.")
    text, failed = call(ctx.obj["config"], tool, given)
    click.echo(text)
    if failed:
        ctx.exit(1)


@cli.command("reference")
@click.option("--json", "as_json", is_flag=True, help="The same as JSON.")
def reference_cmd(as_json: bool) -> None:
    """All commands and MCP tools, as a web page (TeamsWatcher shows it from its settings)."""
    from ownscribe.reference import collect, page

    data = collect(cli)
    click.echo(json.dumps(data, ensure_ascii=False, indent=1) if as_json else page(data))


@cli.group()
def people() -> None:
    """The people in your meetings."""


@people.command("merge")
@click.argument("old")
@click.argument("new")
@click.option("--json", "as_json", is_flag=True, help="Print the result as JSON.")
@click.pass_context
def people_merge(ctx: click.Context, old: str, new: str, as_json: bool) -> None:
    """Make OLD the same person as NEW in every meeting, action item and remembered voice:
    ownscribe people merge "Arthur" "Arthur Nettleton"."""
    from ownscribe.output.export import resolve_export_dir
    from ownscribe.speakers.merge import merge_people
    from ownscribe.speakers.rename import notes_copy_path

    config = ctx.obj["config"]
    target = resolve_export_dir(config.export.copy_target)
    result = merge_people(config.output.resolved_dir, old, new, me=config.speakers.me_label,
                          them=config.speakers.them_label,
                          extra_notes_for=lambda folder: notes_copy_path(target, folder))
    if as_json:
        click.echo(json.dumps({"meetings": result.meetings, "items": result.items,
                               "voice_moved": result.voice_moved, "problems": result.problems}))
    else:
        click.echo(f"{old} is now {new} in {len(result.meetings)} meetings"
                   + (f" and {result.items} more items" if result.items else "") + ".")
        for problem in result.problems:
            click.echo(f"Warning: {problem}", err=True)
    if result.problems and not result.meetings:
        raise SystemExit(1)


@cli.group()
def voices() -> None:
    """Remembered voices (kept only on this Mac)."""


@voices.command("list")
@click.option("--json", "as_json", is_flag=True)
def voices_list(as_json: bool) -> None:
    """Show whose voices are remembered."""
    import json

    from ownscribe.speakers.library import VoiceLibrary

    library = VoiceLibrary()
    if as_json:
        click.echo(json.dumps({"path": str(library.path), "names": library.names}))
    elif library.names:
        click.echo("\n".join(library.names))
    else:
        click.echo("No voices are remembered.")


@voices.command("check")
@click.option("--json", "as_json", is_flag=True)
@click.pass_context
def voices_check(ctx: click.Context, as_json: bool) -> None:
    """How well remembered voices are told apart, and the match threshold that suits them.

    Compares each remembered print with the same person's others and with everyone else's.
    """
    import json

    from ownscribe.speakers.library import VoiceLibrary

    report = VoiceLibrary().report()
    report["threshold"] = ctx.obj["config"].speakers.match_threshold
    if as_json:
        click.echo(json.dumps(report))
        return
    if not report["people"]:
        click.echo("No voices are remembered yet. Name people in Name Speakers with Remember voices on.")
        return
    for person in report["people"]:
        same = f"same-person score {person['same']}" if person["same"] is not None else "one print only"
        click.echo(f"{person['name']}: {person['prints']} print(s), {same}")
    for key, label in (("same", "Same person"), ("other", "Closest other person")):
        spread = report.get(key)
        if spread:
            click.echo(f"{label}: median {spread['median']} (10% below {spread['low']}, 10% above {spread['high']})")
    click.echo(f"Match threshold now: {report['threshold']}")
    if "suggested_threshold" in report:
        click.echo(f"Suggested: {report['suggested_threshold']}  "
                   f"(set it with: ownscribe settings set --json '{{\"speakers.match_threshold\": "
                   f"{report['suggested_threshold']}}}')")


@voices.command("live", hidden=True)
@click.pass_context
def voices_live(ctx: click.Context) -> None:
    """Names live captions by voice (see speakers/live.py). Used by TeamsWatcher."""
    from ownscribe.speakers.library import VoiceLibrary
    from ownscribe.speakers.live import LiveVoices, embedder, serve
    from ownscribe.speakers.models import ensure_models

    models = ensure_models(download=False)
    if models is None:
        raise SystemExit(1)
    library = VoiceLibrary() if ctx.obj["config"].speakers.remember_voices else None
    serve(LiveVoices(embedder(models), library), sys.stdin.buffer, lambda row: click.echo(row))


@voices.command("rematch")
@click.option("--json", "as_json", is_flag=True)
@click.pass_context
def voices_rematch(ctx: click.Context, as_json: bool) -> None:
    """Suggest remembered names for unnamed voices in earlier recordings (only suggestions)."""
    import json

    from ownscribe.correct import meeting_folders
    from ownscribe.speakers.assign import rematch_folders
    from ownscribe.speakers.library import VoiceLibrary

    config = ctx.obj["config"]
    library = VoiceLibrary()
    folders = meeting_folders(config.output.resolved_dir)
    if library.follow_names(folders):
        library.save()
    found = rematch_folders(folders, library,
                            threshold=config.speakers.match_threshold) if library.names else []
    if as_json:
        click.echo(json.dumps({"suggested": found}, ensure_ascii=False))
    elif found:
        for row in found:
            click.echo(f"{row['speaker']} in {Path(row['folder']).name}: sounds like {row['name']} ({row['score']})")
    else:
        click.echo("No new suggestions.")


@voices.command("forget")
@click.argument("names", nargs=-1)
@click.option("--all", "forget_all", is_flag=True, help="Forget every remembered voice.")
def voices_forget(names: tuple[str, ...], forget_all: bool) -> None:
    """Forget remembered voices: ownscribe voices forget "Sarah" (or --all)."""
    from ownscribe.speakers.library import VoiceLibrary

    if not names and not forget_all:
        click.echo("Name the voices to forget, or pass --all.", err=True)
        raise SystemExit(2)
    library = VoiceLibrary()
    if forget_all:
        library.forget_all()
        library.save()
        library.path.unlink(missing_ok=True)
        click.echo("Forgot all remembered voices.")
        return
    missing = [n for n in names if not library.forget(n)]
    try:
        library.save()
    except OSError as exc:
        raise click.ClickException(str(exc)) from None
    for name in names:
        if name not in missing:
            click.echo(f"Forgot {name}.")
    for name in missing:
        click.echo(f"No remembered voice named {name}.", err=True)


@cli.command()
@click.option("--apply", "apply_changes", is_flag=True, help="Make the changes (without it, only show them).")
@click.pass_context
def tidy(ctx: click.Context, apply_changes: bool) -> None:
    """Organize the output folder: year/month folders, one "2026-10-19 Mon 14.05 – Title"
    folder per recording, with Notes.md, Transcript.md and Summary.md inside.

    Moves and renames older folders and files, moves notes from the old Exports folder
    into their recording's folder, and removes empty folders. Shows what it would do
    unless --apply is given.
    """
    from pathlib import Path

    from ownscribe.config import _LEGACY_EXPORT_DIR
    from ownscribe.tidy import apply_tidy, plan_tidy

    config = ctx.obj["config"]
    output_dir = config.output.resolved_dir
    plan = plan_tidy(output_dir, [Path(_LEGACY_EXPORT_DIR).expanduser()])

    def rel(path: Path) -> str:
        try:
            return str(path.relative_to(output_dir))
        except ValueError:
            return str(path)

    if plan.empty:
        click.echo(f"{output_dir} is already tidy.")
    else:
        if plan.renames:
            click.echo("Move and rename:")
            for src, dst in plan.renames:
                click.echo(f"  {rel(src)}  ->  {rel(dst)}")
        if plan.file_renames:
            folders = {dst.parent for _, dst in plan.file_renames}
            click.echo(
                f"Rename files in {len(folders)} folder{'s' if len(folders) != 1 else ''} "
                "to Notes.md, Transcript.md and Summary.md."
            )
        if plan.moves:
            click.echo("Move notes into their recording's folder:")
            for src, dst in plan.moves:
                click.echo(f"  {rel(src)}  ->  {rel(dst)}")
        if plan.removals:
            click.echo("Remove empty folders:")
            for folder in plan.removals:
                click.echo(f"  {rel(folder)}")
    if plan.unmatched_exports:
        click.echo("Left alone (no matching recording folder):")
        for f in plan.unmatched_exports:
            click.echo(f"  {rel(f)}")
    if plan.in_use:
        click.echo("Skipped (changed in the last 10 minutes, may still be recording):")
        for folder in plan.in_use:
            click.echo(f"  {rel(folder)}")

    if plan.empty:
        return
    if not apply_changes:
        click.echo("\nNothing has been changed. Run `ownscribe tidy --apply` to make these changes.")
        return
    problems = apply_tidy(plan)
    for problem in problems:
        click.echo(f"Warning: {problem}", err=True)
    click.echo("\nDone." if not problems else "\nDone, with the warnings above.")


@cli.command()
@click.option("--yes", "-y", is_flag=True, help="Skip confirmation prompts.")
@click.option("--all", "all_", is_flag=True, help="Remove everything (config + cache + output).")
@click.option("--config", "config_", is_flag=True, help="Remove config directory (~/.config/ownscribe/).")
@click.option("--cache", is_flag=True, help="Remove cached binary (~/.local/share/ownscribe/).")
@click.option("--output", is_flag=True, help="Remove output directory with recordings/transcripts.")
@click.pass_context
def cleanup(
    ctx: click.Context,
    yes: bool,
    all_: bool,
    config_: bool,
    cache: bool,
    output: bool,
) -> None:
    """Remove ownscribe data from disk (config, cache, recordings)."""
    cfg = ctx.obj["config"]
    output_dir = str(cfg.output.resolved_dir)
    audio_dir = str(cfg.output.resolved_audio_dir)

    targets: list[tuple[str, str]] = []

    if all_:
        targets = [
            ("Config", _CONFIG_DIR),
            ("Cache", _CACHE_DIR),
            ("Output", output_dir),
        ]
        if audio_dir != output_dir:
            targets.append(("Audio", audio_dir))
    elif config_ or cache or output:
        if config_:
            targets.append(("Config", _CONFIG_DIR))
        if cache:
            targets.append(("Cache", _CACHE_DIR))
        if output:
            targets.append(("Output", output_dir))
            if audio_dir != output_dir:
                targets.append(("Audio", audio_dir))
    else:
        candidates = [
            ("Config", _CONFIG_DIR),
            ("Cache", _CACHE_DIR),
            ("Output", output_dir),
        ]
        if audio_dir != output_dir:
            candidates.append(("Audio", audio_dir))
        # Interactive: prompt for each directory
        for label, path in candidates:
            size = _dir_size(path)
            if size == "(not found)":
                click.echo(f"  {label}: {path} — {size}, skipping")
                continue
            if yes or click.confirm(f"  Remove {label}: {path} ({size})?"):
                targets.append((label, path))
        if not targets:
            click.echo("Nothing to remove.")
        return _remove_targets(targets)

    if not yes:
        click.echo("The following directories will be removed:")
        for label, path in targets:
            click.echo(f"  {label}: {path} ({_dir_size(path)})")
        if not click.confirm("Proceed?"):
            click.echo("Aborted.")
            return

    _remove_targets(targets)


def _remove_targets(targets: list[tuple[str, str]]) -> None:
    """Delete the listed directories."""
    from pathlib import Path

    for label, path in targets:
        p = Path(path)
        if p.exists():
            shutil.rmtree(p)
            click.echo(f"  Removed {label}: {path}")
        else:
            click.echo(f"  {label}: {path} — not found, skipping")
