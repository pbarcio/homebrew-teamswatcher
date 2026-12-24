"""Pipeline orchestration: record -> transcribe -> summarize -> output."""

from __future__ import annotations

import contextlib
import copy
import json
import logging
import os
import re
import select
import signal
import sys
import termios
import time
import tty
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

import click
import numpy as np

from ownscribe import unfinished
from ownscribe.config import Config
from ownscribe.files import write_text
from ownscribe.progress import (
    DownloadProgressEvent,
    PipelineProgress,
    download_event_fraction,
    format_download_progress,
)
from ownscribe.summarization import create_summarizer

# A standard WAV file header (RIFF + fmt + data chunk header) is 44 bytes.
# Files at or below this size contain no audio frames.
_WAV_HEADER_SIZE = 44


def _check_audio_silence(audio_path: Path) -> None:
    """Stop with an explanation when nothing at all was recorded. A quiet start isn't enough: people
    join early, or muted, and the call that follows still has to be written up."""
    if _is_silent(audio_path, 1e-6):
        click.echo(
            "\nError: Recorded audio is completely silent (peak amplitude ~0).\n"
            "This usually means Screen Recording permission is missing.\n"
            "Fix: System Settings > Privacy & Security > Screen Recording "
            "— enable your terminal app, then restart it.\n",
            err=True,
        )
        raise SystemExit(1)


def _is_silent(audio_path: Path, below: float) -> bool:
    """Whether every sample of *audio_path* is quieter than *below*. Reads only up to the first that
    isn't. False when it can't be read or holds nothing: that's for the caller to find out."""
    try:
        import soundfile as sf

        with sf.SoundFile(str(audio_path)) as audio:
            if not audio.frames:
                return False
            for block in audio.blocks(audio.samplerate * 5, dtype="float32"):
                if float(np.max(np.abs(block))) >= below:
                    return False
        return True
    except Exception:
        return False


def _get_output_dir(config: Config) -> Path:
    """Create and return this recording's folder, in its year/month folder:
    "2026/2026-10 October/2026-10-19 Mon 14.05" until it gets a title."""
    from ownscribe.output.naming import month_dir, stamp_for, unique_path

    now = datetime.now()
    out_dir = unique_path(month_dir(config.output.resolved_dir, now) / stamp_for(now))
    out_dir.mkdir(parents=True, exist_ok=True)
    return out_dir


def _audio_dir_for(config: Config, out_dir: Path) -> Path:
    """Where a separate audio folder for *out_dir* goes: the same path under audio_dir."""
    from ownscribe.output.naming import relative_to_base

    return config.output.resolved_audio_dir / relative_to_base(out_dir, config.output.resolved_dir)


def audio_folder_of(config: Config, folder: Path) -> Path:
    """The folder with the audio of the recording in *folder* (its own, unless audio is kept elsewhere)."""
    if config.output.uses_separate_audio_dir:
        with contextlib.suppress(ValueError):
            return _audio_dir_for(config, folder)
    return folder


def _get_output_audio_dir(config: Config, out_dir: Path) -> Path:
    """Create and return the audio directory for a run, mirroring out_dir's path."""
    audio_dir = _audio_dir_for(config, out_dir) if config.output.uses_separate_audio_dir else out_dir
    audio_dir.mkdir(parents=True, exist_ok=True)
    return audio_dir


def _rename_output_dir(directory: Path, title_slug: str) -> Path:
    """Append title slug to directory name. Returns the new path, or the original
    directory if the target already exists with content or the rename fails."""
    logger = logging.getLogger(__name__)
    new_dir = directory.parent / f"{directory.name}_{title_slug}"
    try:
        if new_dir.exists() and any(new_dir.iterdir()):
            logger.debug("Not renaming output directory: %s already exists and is not empty", new_dir)
            return directory
        directory.rename(new_dir)
        return new_dir
    except OSError as e:
        # Without exc_info: with no logging configured, a traceback lands on stderr
        # and reads like a crash even though the run itself succeeded.
        logger.warning("Could not rename output directory to %s: %s", new_dir.name, e)
        return directory


def _unsupported_sounddevice_settings(config: Config) -> list[str]:
    """Audio settings the sounddevice backend cannot honour.

    It records one input device and cannot mix in system audio, pick a separate
    mic, or turn the mic off, so these settings would otherwise be accepted and
    then quietly ignored.
    """
    unsupported = []
    if config.audio.mic_device:
        unsupported.append("--mic-device")
    if not config.audio.mic:
        unsupported.append("--no-mic")
    if config.audio.capture_mode != "all":
        unsupported.append(f"capture_mode = {config.audio.capture_mode!r}")
    return unsupported


def _create_recorder(config: Config):
    """Create the appropriate audio recorder based on config."""
    if config.audio.backend == "coreaudio" and not config.audio.device:
        from ownscribe.audio.coreaudio import CoreAudioRecorder

        recorder = CoreAudioRecorder(
            mic=config.audio.mic,
            mic_device=config.audio.mic_device,
            capture_mode=config.audio.capture_mode,
            silence_timeout=config.audio.silence_timeout,
            apps=config.audio.apps,
            split_tracks=config.audio.mic and config.speakers.mode == "channels",
        )
        if recorder.is_available():
            return recorder
        click.echo("Core Audio helper not found, falling back to sounddevice.")

    from ownscribe.audio.sounddevice_recorder import SoundDeviceRecorder

    if ignored := _unsupported_sounddevice_settings(config):
        click.echo(
            f"Warning: the sounddevice backend ignores {', '.join(ignored)}.\n"
            "It records a single input device; choose which one with --device.",
            err=True,
        )

    device = config.audio.device or None
    # Try to parse as int (device index)
    if isinstance(device, str) and device.isdigit():
        device = int(device)
    return SoundDeviceRecorder(device=device, silence_timeout=config.audio.silence_timeout)


def _create_transcriber(config: Config, progress=None):
    """Create the transcriber for the configured backend (WhisperX or MLX)."""
    if config.transcription.backend == "mlx":
        from ownscribe.transcription.mlx_transcriber import MlxWhisperTranscriber

        if config.diarization.enabled:
            click.echo("Warning: diarization is not supported with the mlx backend; skipping it.", err=True)
        return MlxWhisperTranscriber(config.transcription, progress=progress)

    from ownscribe.transcription.whisperx_transcriber import WhisperXTranscriber

    if config.transcription.mixed_languages:
        click.echo(
            "Warning: switching between languages within a call needs the mlx backend; "
            "detecting one language per recording instead.",
            err=True,
        )
        config.transcription.language = ""

    diar_config = config.diarization if config.diarization.enabled else None
    return WhisperXTranscriber(
        config.transcription,
        diar_config,
        progress=progress,
        # Only the JSON output carries word-level timings; markdown reads
        # nothing but segment start, text and speaker.
        need_word_timestamps=config.output.format == "json",
    )


def _download_summarization_model(
    model_name: str,
    progress: PipelineProgress,
    step_key: str,
) -> Path:
    """Download the summarization GGUF model, feeding progress into the TUI."""
    from ownscribe.summarization.llama_cpp_summarizer import _ensure_model

    def _on_progress(event: DownloadProgressEvent) -> None:
        fraction = download_event_fraction(event)
        if fraction is not None:
            progress.update(step_key, fraction)
        formatted = format_download_progress(event, include_percent=fraction is None)
        if formatted:
            progress.set_detail(step_key, formatted)

    return _ensure_model(model_name, on_progress=_on_progress)


def _format_output(config: Config, transcript_result, summary_text: str | None = None) -> tuple[str, str | None]:
    """Format transcript and optional summary. Returns (transcript_str, summary_str)."""
    if config.output.format == "json":
        from ownscribe.output.json_output import format_summary_json, format_transcript_json

        tx = format_transcript_json(transcript_result)
        sm = format_summary_json(summary_text) if summary_text else None
        return tx, sm
    else:
        from ownscribe.output.markdown import format_summary, format_transcript

        tx = format_transcript(transcript_result)
        sm = format_summary(summary_text) if summary_text else None
        return tx, sm


def _slugify(text: str, max_length: int = 50) -> str:
    """Convert text to a filesystem-safe slug."""
    slug = text.lower().strip()
    slug = re.sub(r"[^a-z0-9\s-]", "", slug)
    slug = re.sub(r"[\s]+", "-", slug)
    slug = re.sub(r"-+", "-", slug)
    slug = slug.strip("-")
    return slug[:max_length].rstrip("-")


def _generate_title(summary: str, summarizer) -> str:
    """Generate a short meeting title from a summary. Returns empty string on failure."""
    try:
        title = summarizer.generate_title(summary)
        if not isinstance(title, str):
            return ""
        return _clean_title(title)
    except Exception:
        logging.getLogger(__name__).warning("Could not generate title", exc_info=True)
        return ""


def _generate_title_slug(summary: str, summarizer) -> str:
    """Generate a title slug from a summary. Returns empty string on failure."""
    return _slugify(_generate_title(summary, summarizer))


def _transcribe(config: Config, transcriber, audio_path: Path):
    """Transcribe, labelling you vs. the other side when per-source tracks exist."""
    if config.kind in ("room", "memo"):
        from ownscribe.transcription.channels import label, split_track_paths

        # Only the mic matters (the system audio is whatever else the Mac played). In a room
        # everyone is on it, some far from the mic, so nothing quiet is dropped: it's all labelled
        # as the others for now, and the voices are told apart after (you're one of them).
        mic, _ = split_track_paths(audio_path)
        result = transcriber.transcribe(mic if mic.exists() else audio_path)
        who = config.speakers.them_label if config.kind == "room" else config.speakers.me_label
        result.segments = label(result.segments, who)
        return result
    if config.speakers.mode == "channels":
        from ownscribe.transcription.channels import transcribe_tracks

        result = transcribe_tracks(
            transcriber.transcribe,
            audio_path,
            me_label=config.speakers.me_label,
            them_label=config.speakers.them_label,
        )
        if result is not None:
            return result

    result = transcriber.transcribe(audio_path)
    if config.transcription.backend == "mlx":
        # MLX Whisper has no voice-activity filter; drop what it "hears" in silence.
        from ownscribe.transcription.channels import drop_quiet_segments

        result.segments = drop_quiet_segments(result.segments, audio_path)
    return result


def _clean_title(title: str) -> str:
    """A model's title without quotes, a "Title:" label or a trailing full stop."""
    title = (title or "").strip().splitlines()[0] if (title or "").strip() else ""
    title = re.sub(r"^(?:title|meeting title)\s*:\s*", "", title, flags=re.IGNORECASE)
    title = title.strip().strip("\"'*#\u201c\u201d\u2018\u2019").strip().rstrip(".").strip()
    return title if 0 < len(title) <= 80 else ""


def _split_voices(config: Config, result, audio_path: Path, out_dir: Path | None = None) -> list:
    """Tell the other people on the call apart by voice; relabels *result* in place.

    Returns the SpeakerInfo list for speakers.json (empty when there's nothing to split,
    or the speaker models aren't available). Never fails the run.
    """
    if config.kind == "memo" or not config.speakers.split_them:
        return []
    from ownscribe.transcription.channels import split_track_paths

    if config.kind == "room":  # everyone is on the mic
        them_track = split_track_paths(audio_path)[0]
        them_track = them_track if them_track.exists() else audio_path
    elif config.speakers.mode != "channels":
        return []
    else:
        them_track = split_track_paths(audio_path)[1]
    them_label = config.speakers.them_label
    if not them_track.exists() or not any(seg.speaker == them_label for seg in result.segments):
        return []
    try:
        from ownscribe.speakers.assign import assign_voices
        from ownscribe.speakers.diarize import find_voices
        from ownscribe.speakers.library import VoiceLibrary
        from ownscribe.speakers.models import ensure_models

        models = ensure_models()
        voices = find_voices(them_track, models, config.speakers.cluster_threshold)
        remember = config.speakers.remember_voices
        library = VoiceLibrary() if remember else None
        if library is not None and library.names:
            from ownscribe.correct import meeting_folders

            with contextlib.suppress(OSError, ValueError):
                if library.follow_names(meeting_folders(config.output.resolved_dir)):
                    library.save()
        attendees: list[str] = []
        named: dict[int, str] = {}
        if out_dir is not None:
            from ownscribe.meeting_info import read_info
            from ownscribe.speakers.assign import named_voices

            with contextlib.suppress(OSError):
                info = read_info(out_dir)
                found = info.get("attendees")
                attendees = [a for a in found if isinstance(a, str)] if isinstance(found, list) else []
                named = named_voices(voices, info.get("named"))
        if library is not None and named:
            from ownscribe.speakers.library import MIN_SECONDS_TO_REMEMBER

            for voice in voices:
                if voice.index in named and voice.embedding is not None and voice.seconds >= MIN_SECONDS_TO_REMEMBER:
                    library.add(named[voice.index], voice.embedding)
            with contextlib.suppress(OSError):
                library.save()
        return assign_voices(
            result,
            voices,
            them_label,
            library=library,
            keep_embeddings=remember,
            match_threshold=config.speakers.match_threshold,
            attendees=attendees,
            named=named,
        )
    except Exception:
        logging.getLogger(__name__).warning("Could not tell the speakers apart", exc_info=True)
        return []


def _suggest_names(summarizer, result, speakers: list) -> None:
    """Fill in name suggestions from the conversation for unnamed speakers. Never fails."""
    unnamed = [s for s in speakers if not s.named and not s.suggestion]
    if not unnamed:
        return
    try:
        from ownscribe.speakers.clues import condensed_for_names

        # Long calls: only the stretches where names are said, so a clue late in the call isn't cut off.
        text = condensed_for_names(result.speaker_text, 24000)
        guesses = summarizer.suggest_speaker_names(text, [s.label for s in unnamed])
    except Exception:
        logging.getLogger(__name__).warning("Could not suggest speaker names", exc_info=True)
        return
    for info in unnamed:
        if guess := guesses.get(info.label):
            info.suggestion = guess
            info.suggestion_source = "conversation"


_LANGUAGE_NAMES = {
    "en": "English", "es": "Spanish", "pt": "Portuguese", "fr": "French", "de": "German",
    "it": "Italian", "nl": "Dutch", "hi": "Hindi", "zh": "Chinese", "ja": "Japanese",
}


def _translate_segments(config: Config, result) -> int:
    """Adds a translation to every segment spoken in another language than
    [transcription] translate_to. Uses the local summary model if it's downloaded (never
    downloads it for this) and never fails the run. Returns how many lines were translated."""
    target = (config.transcription.translate_to or "").strip().lower()
    if not target:
        return 0
    from ownscribe.transcription.textlang import tag_languages

    tag_languages(result.segments, target)
    found = list(dict.fromkeys(seg.language for seg in result.segments if seg.language))
    if len(found) > 1:
        result.language = ", ".join(found)
    todo = [seg for seg in result.segments
            if seg.text.strip() and seg.language and seg.language.lower() != target]
    if not todo:
        return 0
    from ownscribe.summarization import model_is_cached

    if config.summarization.backend == "local" and not model_is_cached(config.summarization.model):
        return 0
    try:
        summarizer = create_summarizer(config)
    except ImportError:
        return 0
    try:
        if not summarizer.is_available():
            return 0
        name = _LANGUAGE_NAMES.get(target, target)
        click.echo(f"Translating {len(todo)} lines into {name}...")
        translations = summarizer.translate_lines([seg.text.strip() for seg in todo], name)
        done = 0
        for seg, text in zip(todo, translations, strict=False):
            if text and text.strip().lower() != seg.text.strip().lower():
                seg.translation = text
                done += 1
        return done
    except Exception:
        logging.getLogger(__name__).warning("Could not translate the transcript", exc_info=True)
        return 0
    finally:
        summarizer.close()


def _extract_actions(
    config: Config, result, out_dir: Path, summary: str | None = None, title: str = "", speakers: list | None = None,
) -> int:
    """Writes the meeting's action items to actions.json with the summary model, if it's
    downloaded, and with a *summary*, drafts the follow-up email (Follow-up.md) in the same
    session, then the chapters (chapters.json). Never downloads the model for this and never
    fails the run. Returns the count."""
    want_followup = bool(config.export.followup_email and summary and summary.strip() and config.kind != "memo")
    if not config.export.action_items and not want_followup and not config.export.chapters:
        return 0
    from ownscribe.summarization import model_is_cached

    if config.summarization.backend == "local" and not model_is_cached(config.summarization.model):
        return 0
    try:
        summarizer = create_summarizer(config)
    except ImportError:
        return 0
    try:
        if not summarizer.is_available():
            return 0
        from ownscribe.actions import extract_actions, write_actions
        from ownscribe.output.export import started_at

        click.echo("Listing action items...")
        try:
            meeting_date = started_at(out_dir).date()
        except (ValueError, AttributeError):
            meeting_date = None
        items = []
        if config.export.action_items:
            try:
                from ownscribe.corrections import load as load_corrections

                items = extract_actions(summarizer, result, config.speakers.me_label, meeting_date,
                                        learned=load_corrections(config.output.resolved_dir))
                write_actions(out_dir, items)
            except Exception:
                logging.getLogger(__name__).warning("Could not list action items", exc_info=True)
        if want_followup:
            _draft_followup(config, summarizer, out_dir, summary, title, speakers, items)
        if config.export.chapters:
            _write_chapters(summarizer, result, out_dir)
        return len(items)
    except Exception:
        logging.getLogger(__name__).warning("Could not list action items", exc_info=True)
        return 0
    finally:
        summarizer.close()


def _write_chapters(summarizer, result, out_dir: Path) -> None:
    """chapters.json: the meeting's topics and where each starts. Never fails the run."""
    from ownscribe.chapters import extract_chapters, write_chapters

    try:
        click.echo("Finding the chapters...")
        chapters = extract_chapters(summarizer, result)
        if chapters:
            write_chapters(out_dir, chapters)
    except Exception:
        logging.getLogger(__name__).warning("Could not find the chapters", exc_info=True)


def _draft_followup(config: Config, summarizer, out_dir: Path, summary: str, title: str,
                    speakers: list | None, items: list) -> None:
    """Follow-up.md from the summary and action items. Never fails the run."""
    from ownscribe.followup import draft_followup, notes_for_followup, write_followup

    me = config.speakers.me_label
    people = [me] + [s.label for s in speakers or [] if getattr(s, "named", False) and s.label != me]
    try:
        click.echo("Drafting the follow-up email...")
        followup = draft_followup(
            summarizer, notes=notes_for_followup(summary, items), title=title, me=me, people=people,
        )
        if followup is not None:
            write_followup(out_dir, followup)
    except Exception:
        logging.getLogger(__name__).warning("Could not draft the follow-up email", exc_info=True)


def _title_from_transcript(config: Config, result, speakers: list | None = None, want_title: bool = True) -> str:
    """A title written by the summary model from the transcript, or "".

    Used when the meeting app gave no name and there is no summary. The same model load
    also suggests names for unnamed *speakers*. Never downloads a model for this (the
    first summary or question does that), and never fails the run.
    """
    want_names = bool(speakers) and any(not s.named for s in speakers)
    want_title = want_title and config.export.titles_from_transcript
    if not (want_title or want_names):
        return ""
    from ownscribe.summarization import model_is_cached

    if config.summarization.backend == "local" and not model_is_cached(config.summarization.model):
        return ""
    try:
        summarizer = create_summarizer(config)
    except ImportError:
        return ""
    try:
        if not summarizer.is_available():
            return ""
        if want_names:
            _suggest_names(summarizer, result, speakers)
        if not want_title:
            return ""
        click.echo("Writing a title from the transcript...")
        return _clean_title(summarizer.generate_title_from_transcript(result.speaker_text))
    except Exception:
        logging.getLogger(__name__).warning("Could not write a title from the transcript", exc_info=True)
        return ""
    finally:
        summarizer.close()


def _default_title() -> str:
    """Title when there is no summary to generate one from: the app that was recorded."""
    source = os.environ.get("OWNSCRIBE_SOURCE_APP", "").strip()
    return f"{source} call" if source else "Recording"


def _rename_dir_to(directory: Path, target: Path) -> Path:
    """Rename *directory* to *target*; returns the original path if that fails."""
    try:
        directory.rename(target)
        return target
    except OSError as e:
        logging.getLogger(__name__).warning("Could not rename %s to %s: %s", directory.name, target.name, e)
        return directory


def _finalize_folder(config: Config, out_dir: Path, audio_path: Path, title: str) -> tuple[Path, Path]:
    """Rename this recording's folder to "2026-10-19 Mon 14.05 – Title" (audio folder too,
    if separate).

    Only folders ownscribe created in the output directory are renamed, never a folder
    that `ownscribe resume`/`transcribe` was pointed at elsewhere.
    """
    from ownscribe.output.naming import folder_name, in_recordings_tree, parse_folder_name, unique_path

    parsed = parse_folder_name(out_dir.name)
    if parsed is None or not in_recordings_tree(out_dir, config.output.resolved_dir):
        return out_dir, audio_path

    new_name = folder_name(parsed.stamp, title)
    if new_name == out_dir.name:
        return out_dir, audio_path

    old_out_dir = out_dir
    out_dir = _rename_dir_to(out_dir, unique_path(out_dir.parent / new_name))
    audio_dir = audio_path.parent
    if audio_dir == old_out_dir:
        audio_dir = out_dir
    elif config.output.uses_separate_audio_dir and out_dir != old_out_dir and audio_dir.name == old_out_dir.name:
        audio_dir = _rename_dir_to(audio_dir, unique_path(audio_dir.parent / out_dir.name))
    return out_dir, audio_dir / audio_path.name


def _write_notes(
    config: Config, out_dir: Path, result, summary: str | None, title: str, bookmarks: list[float] | None = None,
) -> Path | None:
    """Save the one-file notes (Notes.md) in the recording's folder, plus an optional copy
    elsewhere named after the folder. Never fails the run; returns the notes path."""
    from ownscribe.output.export import format_export, resolve_export_dir, started_at, write_export
    from ownscribe.output.naming import NOTES_FILE

    if not config.export.notes:
        return None
    source = os.environ.get("OWNSCRIBE_SOURCE_APP", "").strip()
    content = format_export(
        title=title,
        started=started_at(out_dir),
        result=result,
        summary=summary,
        source=source,
        include_transcript=config.export.include_transcript,
        bookmarks=bookmarks,
    )
    filename = f"{out_dir.name}.md"  # the copy stands alone, so it carries the full name
    notes_path = out_dir / NOTES_FILE
    try:
        write_text(notes_path, content)
    except OSError as exc:
        click.echo(f"Warning: could not write notes to {notes_path}: {exc}", err=True)
        return None

    copy_dir = resolve_export_dir(config.export.copy_target)
    if copy_dir is not None:
        try:
            copied = write_export(copy_dir, filename, content)
            click.echo(f"Copied notes to {copied}")
        except OSError as exc:
            click.echo(f"Warning: could not copy notes to {copy_dir}: {exc}", err=True)
    return notes_path


@dataclass
class RuntimeExtras:
    """What a launcher learned about the call while it was being recorded."""

    title: str = ""  # the meeting's name, e.g. from the meeting app's window
    bookmarks: list[float] = field(default_factory=list)  # Unix times the user marked
    notes: list[tuple[float, str]] = field(default_factory=list)  # (Unix time, text) typed during the call
    attendees: list[str] = field(default_factory=list)  # invited, from the calendar event
    invite: str = ""  # the calendar event's description (agenda, Outlook invite text)
    named: list[tuple[float, float, str]] = field(default_factory=list)  # (Unix from, to, who was talking)
    discard: bool = False  # the user threw the call away: delete it, transcribe nothing


def with_invite(folder: Path, transcript_text: str) -> str:
    """The transcript with the calendar invite's text (agenda) above it, when the meeting has one."""
    from ownscribe.meeting_info import read_info

    try:
        invite = str(read_info(folder).get("invite") or "").strip()
    except OSError:
        invite = ""
    if not invite:
        return transcript_text
    return ("Calendar invite for this meeting (context only, not part of the conversation):\n"
            + invite[:3000] + "\n\nTranscript:\n" + transcript_text)


def _runtime_options() -> dict:
    """What's in the launcher's options file (OWNSCRIBE_OPTIONS_FILE) now; {} without one."""
    target = os.environ.get("OWNSCRIBE_OPTIONS_FILE")
    if not target:
        return {}
    try:
        data = json.loads(Path(target).expanduser().read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _apply_runtime_options(config: Config, data: dict | None = None) -> RuntimeExtras:
    """Apply choices a launcher may change while recording (OWNSCRIBE_OPTIONS_FILE, or *data* that was
    read from it).

    The file is JSON with optional booleans "summarize" and "keep_recording", plus an
    optional "title" (string), "bookmarks" (Unix timestamps), "notes" (a list of
    {"at": Unix timestamp, "text": "..."} typed during the call) and "discard" (true
    deletes the recording instead of transcribing it). It is read once
    recording stops, so e.g. TeamsWatcher's menu toggles count for the call in progress.
    """
    extras = RuntimeExtras()
    data = _runtime_options() if data is None else data
    if isinstance(data.get("summarize"), bool):
        config.summarization.enabled = data["summarize"]
    if isinstance(data.get("keep_recording"), bool):
        config.output.keep_recording = data["keep_recording"]
    if data.get("discard") is True:
        extras.discard = True
    if isinstance(data.get("title"), str):
        extras.title = data["title"].strip()
    if isinstance(data.get("bookmarks"), list):
        extras.bookmarks = [
            float(v) for v in data["bookmarks"] if isinstance(v, int | float) and not isinstance(v, bool)
        ]
    if isinstance(data.get("attendees"), list):
        extras.attendees = [a.strip() for a in data["attendees"] if isinstance(a, str) and a.strip()]
    if isinstance(data.get("invite"), str):
        extras.invite = data["invite"].strip()[:6000]
    for moment in data["named"] if isinstance(data.get("named"), list) else []:
        with contextlib.suppress(AttributeError, KeyError, TypeError, ValueError):
            if name := moment["name"].strip():
                extras.named.append((float(moment["from"]), float(moment["to"]), name))
    if isinstance(data.get("notes"), list):
        for note in data["notes"]:
            if not isinstance(note, dict):
                continue
            at, text = note.get("at"), note.get("text")
            if isinstance(at, int | float) and not isinstance(at, bool) and isinstance(text, str) and text.strip():
                extras.notes.append((float(at), text.strip()))
    return extras


def _bookmarks(extras: RuntimeExtras, start_time: float) -> list[float]:
    """The bookmarks and typed notes, as offsets into the recording."""
    from ownscribe.output.bookmarks import Mark

    return [stamp - start_time for stamp in extras.bookmarks] \
        + [Mark(stamp - start_time, text) for stamp, text in extras.notes]


def _save_invite(out_dir: Path, extras: RuntimeExtras, start_time: float | None = None) -> None:
    """Keeps who was invited, the invite's text and who you said was talking in meeting.json."""
    named = [{"from": round(a - start_time, 1), "to": round(b - start_time, 1), "name": name}
             for a, b, name in extras.named] if start_time is not None else []
    if not extras.attendees and not extras.invite and not named:
        return
    from ownscribe.meeting_info import update_info

    values = {}
    if extras.attendees:
        values["attendees"] = extras.attendees
    if extras.invite:
        values["invite"] = extras.invite
    if named:
        values["named"] = named
    with contextlib.suppress(OSError):
        update_info(out_dir, **values)


def _discard_recording(out_dir: Path, audio_dir: Path) -> None:
    """Delete a recording the user threw away (Discard This Call), audio included."""
    import shutil

    for directory in {out_dir, audio_dir}:
        shutil.rmtree(directory, ignore_errors=True)
    click.echo("\n\nRecording discarded; nothing was saved.")
    _write_result_file(discarded="1")


#: An audio helper that ends sooner than this didn't start, rather than stop.
_STARTED_SECONDS = 15
SHORT_CALL_SECONDS = 120
SHORT_CALL_WORDS = 30


def is_too_short(result) -> bool:
    """A call that never really happened: under 2 minutes with almost nothing said."""
    duration = result.duration or max((seg.end for seg in result.segments), default=0.0)
    words = sum(len(seg.text.split()) for seg in result.segments)
    return duration < SHORT_CALL_SECONDS and words < SHORT_CALL_WORDS


def _trash_recording(out_dir: Path, audio_dir: Path) -> None:
    """Moves a too-short call to the Trash (it can be put back from there)."""
    import shutil

    from ownscribe.output.naming import unique_path

    with contextlib.suppress(OSError):  # put back from the Trash, it's a call like any other
        (out_dir / unfinished.MARK_FILE).unlink(missing_ok=True)
    trash = Path.home() / ".Trash"
    for directory in {out_dir, audio_dir}:
        if not directory.exists():
            continue
        target = unique_path(trash / directory.name) if trash.is_dir() else None
        try:
            if target is None:
                raise OSError("no Trash")
            shutil.move(str(directory), str(target))
        except OSError:
            shutil.rmtree(directory, ignore_errors=True)
    click.echo("\n\nUnder 2 minutes with almost nothing said: moved to the Trash.")
    _write_result_file(discarded="short")


def _system_audio_was_silent(audio_path: Path) -> bool:
    """True when the system-audio (them) track exists and is digital silence throughout.

    Exact zeros for a whole recording mean no app audio reached the recorder at all,
    which usually points at a missing Screen & System Audio Recording permission.
    """
    from ownscribe.transcription.channels import split_track_paths

    _, them = split_track_paths(audio_path)
    return them.exists() and _is_silent(them, float(np.finfo("float32").tiny))


def _write_result_file(**paths: Path | str | None) -> None:
    """Tell a launcher (e.g. TeamsWatcher) where the outputs ended up.

    Written only when OWNSCRIBE_RESULT_FILE is set. Values are paths, plus
    "speech": "none" when nothing was transcribed.
    """
    target = os.environ.get("OWNSCRIBE_RESULT_FILE")
    if not target:
        return
    data = {key: str(path) for key, path in paths.items() if path is not None}
    try:
        write_text(Path(target).expanduser(), json.dumps(data, indent=2))
    except OSError:
        logging.getLogger(__name__).warning("Could not write result file %s", target)


def run_pipeline(config: Config) -> None:
    """Run the full pipeline: record, transcribe, summarize, output."""
    out_dir = _get_output_dir(config)
    audio_dir = _get_output_audio_dir(config, out_dir)
    audio_path = audio_dir / "recording.wav"
    claim = unfinished.start(out_dir, **_facts(config))

    # 1. Record
    recorder = _create_recorder(config)

    from ownscribe.audio.coreaudio import CoreAudioRecorder

    can_mute = isinstance(recorder, CoreAudioRecorder) and config.audio.mic
    is_tty = sys.stdin.isatty()

    hints = []
    if can_mute and is_tty:
        hints.append("Press 'm' to mute/unmute mic.")
    silence_timeout = config.audio.silence_timeout
    if silence_timeout > 0:
        mins, secs = divmod(int(silence_timeout), 60)
        if mins > 0 and secs > 0:
            hints.append(f"Auto-stops after {mins}m {secs}s of silence.")
        elif mins > 0:
            hints.append(f"Auto-stops after {mins}m of silence.")
        else:
            hints.append(f"Auto-stops after {silence_timeout}s of silence.")
    hints.append("Press Ctrl+C to stop.")
    click.echo(f"Starting recording... {' '.join(hints)}\n")
    recorder.start(audio_path)

    start_time = time.time()
    options = _runtime_options()
    claim.update(started=start_time, options=options)
    options_read = start_time
    stop_event = False

    def on_interrupt(sig, frame):
        nonlocal stop_event
        stop_event = True

    watched = _watched_pid()
    original_handler = signal.getsignal(signal.SIGINT)
    signal.signal(signal.SIGINT, on_interrupt)

    old_termios = None
    if can_mute and is_tty:
        old_termios = termios.tcgetattr(sys.stdin)
        tty.setcbreak(sys.stdin.fileno())

    warned_no_data = False
    try:
        while not stop_event and recorder.is_recording and _is_running(watched):
            elapsed = time.time() - start_time
            mins, secs = divmod(int(elapsed), 60)
            if time.time() - options_read >= 5:  # so a crash doesn't lose the name, bookmarks or notes
                options_read = time.time()
                if (now := _runtime_options()) and now != options:
                    options = now
                    claim.update(options=options)
            mute_indicator = "  [MIC MUTED]" if recorder.is_muted else ""
            click.echo(
                f"\r  Recording: {mins:02d}:{secs:02d}{mute_indicator}\033[K",
                nl=False,
            )
            if (
                not warned_no_data
                and elapsed >= 3
                and audio_path.exists()
                and audio_path.stat().st_size <= _WAV_HEADER_SIZE
            ):
                click.echo(
                    "\n\n  Warning: No audio data received yet.\n",
                    err=True,
                )
                warned_no_data = True
            if old_termios is not None:
                readable, _, _ = select.select([sys.stdin], [], [], 0.5)
                if readable:
                    ch = sys.stdin.read(1)
                    if ch in ("m", "M"):
                        recorder.toggle_mute()
                    elif ch == "\x03":
                        stop_event = True
            else:
                time.sleep(0.5)
    finally:
        if old_termios is not None:
            termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old_termios)
        signal.signal(signal.SIGINT, original_handler)

    options = _runtime_options() or options
    claim.update(options=options)
    recorder.stop()
    options = _runtime_options() or options
    claim.update(options=options)
    extras = _apply_runtime_options(config, options)
    if extras.discard:
        _discard_recording(out_dir, audio_dir)
        claim.release()
        return
    bookmarks = _bookmarks(extras, start_time)
    _save_invite(out_dir, extras, start_time)
    if getattr(recorder, "silence_timed_out", False):
        click.echo("\n\nRecording auto-stopped after silence timeout.")
    else:
        click.echo("\n\nStopping recording...")

    from ownscribe.audio.rescue import parts_of, rescue

    if time.time() - start_time >= _STARTED_SECONDS:
        try:
            rescue(audio_path)  # the audio helper ended before it joined its files
        except RuntimeError as exc:
            claim.release()
            raise click.ClickException(f"{exc}\nTry again with: ownscribe recover") from None
    else:  # it never got going (no permission, say): the reason is above
        for part in parts_of(audio_path):
            part.unlink(missing_ok=True)
    if not audio_path.exists() or audio_path.stat().st_size <= _WAV_HEADER_SIZE:
        claim.finish()
        _drop_empty(out_dir, audio_path)
        message = (
            "Error: No audio was captured. Make sure audio is playing on your system, "
            "or use --device to capture mic-only."
        )
        # The mic is captured by default, and the helper stops the whole recording
        # when it cannot open the microphone (no input device, permission denied).
        if config.audio.mic:
            message += "\nIf the microphone is unavailable, use --no-mic to record system audio only."
        click.echo(message, err=True)
        raise SystemExit(1)

    click.echo(f"Audio saved to {audio_path}\n")

    # Check for silent audio before spending time on transcription
    # Skip if the recorder already reported a silence warning (CoreAudio helper)
    if not getattr(recorder, "silence_warning", False):
        try:
            _check_audio_silence(audio_path)
        except SystemExit:
            claim.finish()
            raise

    if not _can_transcribe(config):  # setup is still downloading it: written up when it's there
        claim.update(waiting="models")
        claim.release()
        click.echo("The transcription model isn't downloaded yet. The recording is kept, and written up "
                   "by `ownscribe recover` once it is.")
        _write_result_file(waiting="models", output_dir=out_dir)
        return

    # 2. Transcribe
    try:
        folder = _do_transcribe_and_summarize(config, audio_path, out_dir, meeting_title=extras.title,
                                              bookmarks=bookmarks, skip_short=_skips_short(config))
        claim.finish(*([folder] if folder else []))
    finally:
        claim.release()  # it failed: the call stays marked, for `ownscribe recover`


def _can_transcribe(config: Config) -> bool:
    """False while the transcription model still has to be downloaded. (The WhisperX backend, only
    used from Terminal, downloads its own when it first runs.)"""
    if config.transcription.backend != "mlx":
        return True
    from ownscribe.transcription.mlx_transcriber import model_ready

    return model_ready(config.transcription.model)


def _skips_short(config: Config) -> bool:
    return config.kind == "call" and config.output.skip_short_calls


def _drop_empty(out_dir: Path, audio_path: Path) -> None:
    """Removes a recording that has no audio in it, and its folder if nothing else is there."""
    with contextlib.suppress(OSError):
        if audio_path.exists() and audio_path.stat().st_size <= _WAV_HEADER_SIZE:
            audio_path.unlink()
    for directory in {out_dir, audio_path.parent}:
        with contextlib.suppress(OSError):
            directory.rmdir()


def _facts(config: Config) -> dict:
    """What `ownscribe recover` needs to know about a recording, besides the launcher's options."""
    return {"kind": config.kind, "source": os.environ.get("OWNSCRIBE_SOURCE_APP", "").strip(),
            "summarize": config.summarization.enabled, "keep_recording": config.output.keep_recording}


def _watched_pid() -> int:
    """The app that started this recording (OWNSCRIBE_WATCH_PID), or 0."""
    value = os.environ.get("OWNSCRIBE_WATCH_PID", "")
    return int(value) if value.isdigit() else 0


def _is_running(pid: int) -> bool:
    """False once the app that would stop this recording is gone: then it stops by itself, and is
    written up, instead of recording until someone notices."""
    if not pid:
        return True
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except OSError:
        pass
    return True


def run_import(config: Config, media: str, title: str = "", started: datetime | None = None) -> Path:
    """Transcribe and summarize an audio or video file as a new recording, dated when it was
    recorded (the file's date unless *started* is given). The file itself is left alone."""
    import shutil
    import subprocess

    from ownscribe.output.naming import month_dir, stamp_for, unique_path

    source = Path(media).expanduser().resolve()
    if not source.is_file():
        raise click.ClickException(f"No such file: {source}")
    if started is None:
        stat = source.stat()
        started = datetime.fromtimestamp(getattr(stat, "st_birthtime", stat.st_mtime))
    out_dir = unique_path(month_dir(config.output.resolved_dir, started) / stamp_for(started))
    out_dir.mkdir(parents=True, exist_ok=True)
    audio_dir = _get_output_audio_dir(config, out_dir)
    audio_path = audio_dir / "recording.wav"
    claim = unfinished.start(out_dir, options={"title": title}, **_facts(config))
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        claim.finish()
        raise click.ClickException("ffmpeg is needed to read the file. Install it with: brew install ffmpeg")
    click.echo(f"Reading {source.name}…")
    done = subprocess.run(
        [ffmpeg, "-nostdin", "-loglevel", "error", "-y", "-i", str(source), "-vn", "-ac", "1", "-ar", "16000",
         str(audio_path)],
        capture_output=True, text=True,
    )
    if done.returncode != 0 or not audio_path.exists():
        claim.finish()
        with contextlib.suppress(OSError):
            out_dir.rmdir()
        raise click.ClickException(f"Couldn't read the audio in {source.name}: {done.stderr.strip()[:300]}")
    from ownscribe.meeting_info import update_info

    update_info(out_dir, kind=config.kind, imported_from=source.name)
    try:
        folder = _do_transcribe_and_summarize(config, audio_path, out_dir, meeting_title=title) or out_dir
        claim.finish(folder)
    finally:
        claim.release()
    return folder


def run_transcribe(config: Config, audio_file: str) -> None:
    """Transcribe an audio file and save the transcript alongside the input."""
    audio_path = Path(audio_file).resolve()
    _check_audio_silence(audio_path)
    out_dir = audio_path.parent
    out_dir.mkdir(parents=True, exist_ok=True)
    _do_transcribe_and_summarize(config, audio_path, out_dir, summarize=False)


def run_warmup(config: Config) -> None:
    """Prefetch transcription/diarization models without processing audio."""
    whisperx = config.transcription.backend != "mlx"
    diar_enabled = whisperx and config.diarization.enabled and bool(config.diarization.hf_token)
    hf_token_warning = whisperx and config.diarization.enabled and not config.diarization.hf_token
    local_sum = config.summarization.enabled and config.summarization.backend == "local"

    with PipelineProgress(
        diarize=False,
        summarize=False,
        transcribe=False,
        include_prepare=True,
        download_summarizer=local_sum,
    ) as progress:
        try:
            transcriber = _create_transcriber(config, progress=progress)
        except ImportError:
            click.echo(
                "Error: WhisperX is not installed. Install with:\n  uv pip install 'ownscribe[transcription]'",
                err=True,
            )
            raise SystemExit(1) from None

        transcriber.prepare_models(language=config.transcription.language or None)

        if local_sum:
            progress.begin("downloading_model")
            try:
                _download_summarization_model(config.summarization.model, progress, "downloading_model")
                progress.complete("downloading_model")
            except Exception as exc:
                progress.fail("downloading_model")
                click.echo(f"Error: {exc}", err=True)
                raise SystemExit(1) from None

    if not whisperx:
        from ownscribe.transcription.mlx_transcriber import resolve_mlx_repo

        click.echo(f"MLX Whisper model ready: {resolve_mlx_repo(config.transcription.model)}")
    else:
        click.echo(f"Whisper model ready: {config.transcription.model}")
        if config.transcription.language:
            click.echo(f"Alignment model ready: {config.transcription.language}")
        else:
            click.echo("Alignment model not preloaded (language auto-detect).")

    if diar_enabled:
        click.echo("Diarization pipeline ready.")
    elif hf_token_warning:
        click.echo(
            "Warning: Diarization enabled but no HF token configured. Skipping diarization warmup.",
            err=True,
        )

    if local_sum:
        click.echo(f"Summarization model ready: {config.summarization.model}")

    if config.speakers.mode == "channels" and config.speakers.split_them:
        from ownscribe.speakers.models import ensure_models

        try:
            ensure_models()
            click.echo("Speaker models ready.")
        except Exception as exc:
            click.echo(f"Warning: couldn't download the speaker models ({exc}); they download on first use.", err=True)


def run_summary_model_warmup(config: Config) -> None:
    """Download the local summary model, whether or not summaries are turned on: it also
    titles recordings and answers `ask`."""
    if config.summarization.backend != "local":
        click.echo(f"Summaries use {config.summarization.backend}; nothing to download.")
        return
    model = config.summarization.model
    with PipelineProgress(
        diarize=False, summarize=False, transcribe=False, download_summarizer=True
    ) as progress:
        progress.begin("downloading_model")
        try:
            _download_summarization_model(model, progress, "downloading_model")
            progress.complete("downloading_model")
        except Exception as exc:
            progress.fail("downloading_model")
            click.echo(f"Error: could not download {model}: {exc}", err=True)
            raise SystemExit(1) from None
    click.echo(f"Summarization model ready: {model}")


def _load_transcript_text(transcript_path: Path) -> str:
    """Read a saved transcript back as the text the summarizer expects.

    transcript.md carries a [MM:SS] stamp on every segment and transcript.json
    carries every word with timings and scores; neither belongs in an LLM
    prompt. Parse the file back to a TranscriptResult so the summarizer sees the
    same normalised, speaker-aware text as the inline path. Falls back to the
    raw file contents for anything that is not a transcript ownscribe wrote.
    """
    raw = transcript_path.read_text()

    if transcript_path.suffix.lower() == ".json":
        from ownscribe.output.json_output import parse_transcript_json

        result = parse_transcript_json(raw)
    else:
        from ownscribe.output.markdown import parse_transcript

        result = parse_transcript(raw)

    if result is None or not result.segments:
        return raw
    return result.speaker_text


def run_summarize(config: Config, transcript_file: str, keep_title: bool = False, summarizer=None) -> Path:
    """Summarize a transcript file and save the summary alongside the input.

    The template is the configured one, else picked from the recording folder's title. With
    *keep_title*, the folder keeps its name (used when re-summarizing with another template).
    The notes file's summary is replaced too, when it holds the previous one.

    Pass a loaded *summarizer* to reuse it (e.g. for many recordings in a row); it's left
    open. Returns the recording's folder, renamed if it was retitled.
    """
    transcript_path = Path(transcript_file).resolve()
    transcript_text = _load_transcript_text(transcript_path)
    from ownscribe.output.naming import parse_folder_name
    from ownscribe.summarization.prompts import pick_template

    parsed = parse_folder_name(transcript_path.parent.name)
    folder_title = (parsed.title if parsed else "") or ""
    template = pick_template(folder_title, config.summarization.template, config.templates)
    from ownscribe.meeting_info import read_info

    if read_info(transcript_path.parent).get("kind") == "memo":
        template = "memo"

    if summarizer is not None:
        summary = summarizer.summarize(transcript_text, template=template)
        title = "" if keep_title else _generate_title(summary, summarizer)
        return _save_summary(config, transcript_path.parent, summary, template, title, quiet=True)

    try:
        summarizer = create_summarizer(config)
    except ImportError as exc:
        click.echo(f"Error: {exc}", err=True)
        raise SystemExit(1) from None
    if not summarizer.is_available():
        if config.summarization.backend == "local":
            click.echo(
                f"Error: Local summarization model '{config.summarization.model}' is not available.",
                err=True,
            )
        else:
            click.echo(
                f"Error: {config.summarization.backend} is not reachable at {config.summarization.host}. "
                "Is the server running?",
                err=True,
            )
        raise SystemExit(1)

    out_dir = transcript_path.parent
    local_sum = config.summarization.backend == "local"

    try:
        with PipelineProgress(
            transcribe=False,
            diarize=False,
            summarize=True,
            download_summarizer=local_sum,
        ) as progress:
            progress.begin("summarizing")
            if local_sum:
                progress.begin("downloading_model")
                try:
                    _download_summarization_model(
                        config.summarization.model,
                        progress,
                        "downloading_model",
                    )
                    progress.complete("downloading_model")
                except Exception:
                    progress.fail("downloading_model")
                    click.echo(
                        f"Error: Failed to download summarization model '{config.summarization.model}'.\n"
                        "Check your internet connection and try again.",
                        err=True,
                    )
                    raise SystemExit(1) from None
            summary = summarizer.summarize(transcript_text, template=template)
            title = "" if keep_title else _generate_title(summary, summarizer)
            progress.complete("summarizing")
    finally:
        summarizer.close()

    return _save_summary(config, out_dir, summary, template, title)


def _save_summary(config: Config, out_dir: Path, summary: str, template: str, title: str,
                  quiet: bool = False) -> Path:
    """Writes Summary.md (and the notes file's summary), records the template, and retitles
    the folder when *title* is given. Returns the folder."""
    from ownscribe.meeting_info import update_info
    from ownscribe.output.markdown import format_summary
    from ownscribe.output.naming import summary_name

    if not summary.strip():  # keep the one there is
        raise click.ClickException("The model returned no summary. Nothing was changed.")
    summary_md = format_summary(summary)
    summary_path = out_dir / summary_name("md")
    previous = summary_path.read_text() if summary_path.is_file() else ""
    write_text(summary_path, summary_md)
    _replace_notes_summary(out_dir, previous, summary)
    with contextlib.suppress(OSError):
        update_info(out_dir, template=template)

    if title:
        # Retitle the recording's folder ("2026-10-19 Mon 14.05 – Title"), and a separate
        # audio folder of the same name if one exists. _finalize_folder leaves folders
        # outside the output tree alone.
        audio_dir = out_dir
        if config.output.uses_separate_audio_dir:
            candidate = _audio_dir_for(config, out_dir)
            if candidate.is_dir():
                audio_dir = candidate
        out_dir, _ = _finalize_folder(config, out_dir, audio_dir / "recording.wav", title)

    summary_path = out_dir / summary_path.name

    if not quiet:
        click.echo(f"\n{summary_md}")
        click.echo(f"Summary saved to {summary_path}")
    return out_dir


def _replace_notes_summary(out_dir: Path, previous_summary_md: str, summary: str) -> None:
    """Puts *summary* in the folder's notes file in place of the previous summary, if the
    notes hold it word for word (they're written from the same text). Otherwise leaves them."""
    from ownscribe.output.naming import find_notes

    notes = find_notes(out_dir)
    old = previous_summary_md.replace("# Meeting Summary", "", 1).strip()
    if notes is None or not old:
        return
    try:
        text = notes.read_text()
        if old in text:
            write_text(notes, text.replace(old, summary.strip(), 1))
    except OSError:
        pass


def _do_transcribe_and_summarize(
    config: Config,
    audio_path: Path,
    out_dir: Path,
    summarize: bool = True,
    meeting_title: str = "",
    bookmarks: list[float] | None = None,
    skip_short: bool = False,
) -> Path | None:
    """Shared logic for transcribe + optional summarize. Returns the recording's folder, which may have
    been renamed (None when the call was too short to keep).

    *meeting_title* (e.g. from the meeting app's window) names the folder and notes in
    place of a generated title. *bookmarks* are offsets in seconds into the recording.
    """
    diar_enabled = (
        config.transcription.backend != "mlx"
        and config.diarization.enabled
        and bool(config.diarization.hf_token)
    )
    sum_enabled = summarize and config.summarization.enabled

    summary = None
    summary_str = None
    title = ""
    sum_unavailable = False
    sum_failed = ""

    local_sum = sum_enabled and config.summarization.backend == "local"

    with PipelineProgress(
        diarize=diar_enabled,
        summarize=sum_enabled,
        download_summarizer=local_sum,
    ) as progress:
        try:
            transcriber = _create_transcriber(config, progress=progress)
        except ImportError:
            click.echo(
                "Error: WhisperX is not installed. Install with:\n  uv pip install 'ownscribe[transcription]'",
                err=True,
            )
            raise SystemExit(1) from None

        result = _transcribe(config, transcriber, audio_path)
        if skip_short and not bookmarks and is_too_short(result):
            _trash_recording(out_dir, audio_path.parent)
            return None
        no_speech = not any(seg.text.strip() for seg in result.segments)
        speakers = [] if no_speech else _split_voices(config, result, audio_path, out_dir)
        if not no_speech:
            _translate_segments(config, result)
        names_suggested = False
        system_silent = config.speakers.mode == "channels" and _system_audio_was_silent(audio_path)

        # Save transcript — silent, no echo
        transcript_str, _ = _format_output(config, result)
        if bookmarks and config.output.format != "json":
            from ownscribe.output.markdown import format_transcript

            transcript_str = format_transcript(result, bookmarks)
        from ownscribe.output.naming import summary_name, transcript_name

        ext = "json" if config.output.format == "json" else "md"
        transcript_path = out_dir / transcript_name(ext)
        write_text(transcript_path, transcript_str)

        # Nothing to summarize: an LLM given an empty transcript just asks for one.
        if sum_enabled and no_speech:
            progress.complete("summarizing")
        elif sum_enabled:
            try:
                summarizer = create_summarizer(config)
            except ImportError as exc:
                click.echo(f"Error: {exc}", err=True)
                raise SystemExit(1) from None
            try:
                if not summarizer.is_available():
                    sum_unavailable = True
                else:
                    try:
                        progress.begin("summarizing")
                        if local_sum:
                            progress.begin("downloading_model")
                            _download_summarization_model(
                                config.summarization.model,
                                progress,
                                "downloading_model",
                            )
                            progress.complete("downloading_model")
                        _suggest_names(summarizer, result, speakers)
                        names_suggested = True
                        if bookmarks:
                            from ownscribe.output.bookmarks import annotated_speaker_text

                            summary_input = annotated_speaker_text(result, bookmarks, config.speakers.me_label)
                        else:
                            summary_input = result.speaker_text
                        summary_input = with_invite(out_dir, summary_input)
                        from ownscribe.meeting_info import update_info
                        from ownscribe.summarization.prompts import pick_template

                        template = "memo" if config.kind == "memo" else pick_template(
                            meeting_title, config.summarization.template, config.templates)
                        written = summarizer.summarize(summary_input, template=template)
                        if not written.strip():
                            raise RuntimeError("the model returned no summary")
                        summary = written
                        update_info(out_dir, template=template)
                        _, summary_str = _format_output(config, result, summary)
                        summary_path = out_dir / summary_name(ext)
                        write_text(summary_path, summary_str or summary)
                        if not meeting_title:
                            title = _generate_title(summary, summarizer)
                        progress.complete("summarizing")
                    except Exception as exc:
                        progress.fail("summarizing")
                        sum_failed = str(exc) or type(exc).__name__
            finally:
                summarizer.close()

    # --- All user-facing output after TUI exits ---
    click.echo(f"Transcript saved to {transcript_path}")

    if no_speech:
        click.echo("\nWarning: no speech was detected, so there is nothing to summarize or export.", err=True)
    if system_silent:
        click.echo(
            "Warning: the system-audio track is completely silent; no call or app audio was captured.\n"
            "If audio was playing, check System Settings > Privacy & Security > Screen & System Audio "
            "Recording for the app that started ownscribe (TeamsWatcher or your terminal), then restart it.",
            err=True,
        )

    if sum_unavailable:
        if config.summarization.backend == "local":
            click.echo(
                f"\nWarning: Local summarization model '{config.summarization.model}' is not available. "
                "Skipping summarization.",
                err=True,
            )
        else:
            click.echo(
                f"\nWarning: {config.summarization.backend} is not reachable "
                f"at {config.summarization.host}. "
                "Skipping summarization. Is the server running?",
                err=True,
            )
    elif sum_failed:
        click.echo(
            f"\nWarning: Summarization failed ({sum_failed}). "
            f"Transcript is saved at {transcript_path}\n"
            f"Resume with: ownscribe resume {out_dir}",
            err=True,
        )

    if summary is not None:
        click.echo(f"Summary saved to {out_dir / summary_name(ext)}")
        # summary.json holds machine-readable JSON; the console still shows the text.
        displayed = summary if config.output.format == "json" else (summary_str or summary)
        click.echo(f"\n{displayed}")
    elif not summarize:
        click.echo(f"\n{transcript_str}")

    # One folder per recording: "2026-10-19 Mon 14.05 – Title", with the notes inside.
    notes_path = None
    if summarize:
        need_title = not (meeting_title or title or no_speech)
        if need_title or (speakers and not names_suggested):
            title = _title_from_transcript(config, result, speakers, want_title=need_title) or title
        title = meeting_title or title or _default_title()
        if not no_speech:
            _extract_actions(config, result, out_dir, summary=summary, title=title, speakers=speakers)
    if config.kind != "call":
        from ownscribe.meeting_info import update_info

        with contextlib.suppress(OSError):
            update_info(out_dir, kind=config.kind)
    speakers_path = None
    if speakers:
        from ownscribe.speakers.assign import write_record

        speakers_path = write_record(out_dir, speakers, config.speakers.me_label, config.speakers.them_label)
    if summarize:
        out_dir, audio_path = _finalize_folder(config, out_dir, audio_path, title)
        if not no_speech:
            notes_path = _write_notes(config, out_dir, result, summary, title, bookmarks)
        click.echo(f"Saved to {out_dir}")

    transcript_path = out_dir / transcript_path.name
    summary_path = out_dir / summary_name(ext) if summary is not None else None

    unnamed_left = None
    if speakers_path is not None:
        from ownscribe.speakers.assign import read_record

        speakers_path = out_dir / speakers_path.name
        # Names the conversation gives away ("hey Mike…" and Mike answers): saved as suggestions
        # with the lines that show it, and applied when the same clue comes up more than once.
        if not no_speech:
            try:
                from ownscribe.output.export import resolve_export_dir
                from ownscribe.speakers.clues import apply_clues
                from ownscribe.speakers.rename import notes_copy_path

                copy = notes_copy_path(resolve_export_dir(config.export.copy_target), out_dir)
                done = apply_clues(out_dir, auto=config.speakers.auto_name,
                                   extra_notes=[copy] if copy else None)
                if done["named"]:
                    click.echo("Named from the conversation: " + ", ".join(done["named"].values()))
            except Exception:
                logging.getLogger(__name__).warning("Could not look for names in the conversation", exc_info=True)
        record = read_record(out_dir) or {}
        unnamed_left = sum(1 for s in record.get("speakers", [])
                           if not s.get("named") and not s.get("ignored") and s.get("label") != record.get("them"))
    _write_result_file(
        output_dir=out_dir,
        transcript=transcript_path,
        summary=summary_path,
        notes=notes_path,
        speakers=speakers_path,
        unnamed_speakers=str(unnamed_left) if unnamed_left is not None else None,
        speech="none" if no_speech else None,
        system_audio="silent" if system_silent else None,
    )

    # Delete recording if configured — use the (possibly renamed) audio_path
    if not config.output.keep_recording:
        from ownscribe.transcription.channels import split_track_paths

        for track in split_track_paths(audio_path):
            track.unlink(missing_ok=True)
    if not config.output.keep_recording and audio_path.exists():
        audio_path.unlink()
        # Also remove the parent directory if it is now empty, which is expected
        # when a separate audio_dir is configured.
        if not any(audio_path.parent.iterdir()):
            audio_path.parent.rmdir()
        click.echo(f"Recording deleted (keep_recording=false): {audio_path}")
    return out_dir


_AUDIO_EXTENSIONS = {".wav", ".mp3", ".m4a", ".flac", ".ogg", ".webm"}
# Video containers whose audio track ffmpeg/WhisperX can decode (e.g. meeting recordings).
_VIDEO_EXTENSIONS = {".mp4", ".m4v", ".mov", ".mkv"}
_MEDIA_EXTENSIONS = _AUDIO_EXTENSIONS | _VIDEO_EXTENSIONS


def _find_audio(directory: Path) -> Path | None:
    """Find an audio or video file in directory, preferring 'recording.wav'."""
    recording = directory / "recording.wav"
    if recording.exists():
        return recording
    for f in directory.iterdir():
        # Not one side of the call, nor a file the audio helper was still writing.
        if f.is_file() and f.suffix.lower() in _MEDIA_EXTENSIONS and not f.name.startswith(".") \
                and not f.name.endswith((".me.wav", ".them.wav", ".tmp.wav")):
            return f
    return None


def _find_transcript(directory: Path) -> Path | None:
    """Find a transcript file in directory (Transcript.md, or the older transcript.md)."""
    from ownscribe.output.naming import find_transcript

    return find_transcript(directory)


def _find_summary(directory: Path) -> Path | None:
    """Find a summary file in directory (Summary.md, or the older summary.md)."""
    from ownscribe.output.naming import find_summary

    return find_summary(directory)


def run_resume(config: Config, directory: str) -> None:
    """Resume a partially-completed pipeline in the given directory."""
    dir_path = Path(directory).resolve()
    if not dir_path.is_dir():
        click.echo(f"Error: {dir_path} is not a directory.", err=True)
        raise SystemExit(1)

    from ownscribe.audio.rescue import rescue, still_recording

    recordings = [d / "recording.wav" for d in {dir_path, audio_folder_of(config, dir_path)}]
    if unfinished.in_use(dir_path) or any(still_recording(r) for r in recordings):
        click.echo("Error: this recording is being made or written up right now.", err=True)
        raise SystemExit(1)
    try:
        for recording in recordings:
            rescue(recording)
    except RuntimeError as exc:
        raise click.ClickException(str(exc)) from None
    claim = unfinished.claim(dir_path)  # left by a recording that was cut off

    # First look for an audio file in the target directory, since the user is
    # explicitly resuming there. If none is found and a separate directory is
    # configured for audio, search that directory as well.
    audio = _find_audio(dir_path)
    if audio is None and config.output.uses_separate_audio_dir:
        candidate = _audio_dir_for(config, dir_path)
        if candidate != dir_path and candidate.is_dir():
            audio = _find_audio(candidate)
    transcript = _find_transcript(dir_path)
    summary = _find_summary(dir_path)

    if claim is not None:
        try:
            if audio is not None and not _written_up(dir_path):
                _finish_recording(config, claim, audio)
                return
            claim.finish()
        finally:
            claim.release()

    if transcript and summary:
        click.echo("Nothing to resume — transcript and summary already exist.")
        return

    if not audio and not transcript:
        click.echo(
            f"Error: No audio or transcript found in {dir_path}.\nA recording or transcript is needed to resume.",
            err=True,
        )
        raise SystemExit(1)

    if transcript:
        # Have transcript, missing summary — summarize only
        click.echo(f"Found transcript: {transcript}")
        click.echo("Resuming: summarize only.\n")
        run_summarize(config, str(transcript))
    else:
        # Have audio, missing transcript (and summary) — full transcribe + summarize
        click.echo(f"Found audio: {audio}")
        click.echo("Resuming: transcribe + summarize.\n")
        _do_transcribe_and_summarize(config, audio, dir_path)


def _written_up(folder: Path) -> bool:
    """The notes file comes last. With it there, only the mark was left behind: writing everything
    again would undo names and other corrections made since."""
    from ownscribe.output.naming import find_notes

    return find_notes(folder) is not None


def _finish_recording(config: Config, claim: unfinished.Claim, audio: Path, skip_short: bool = False) -> Path | None:
    """Writes up a recording that was cut off, as it would have been: with its name, bookmarks and typed
    notes, and what was asked for then. Raises if that fails; the call then stays marked."""
    facts = claim.facts
    config = copy.deepcopy(config)
    if facts.get("kind") in ("call", "room", "memo"):
        config.kind = facts["kind"]
    if isinstance(facts.get("summarize"), bool):
        config.summarization.enabled = facts["summarize"]
    if isinstance(facts.get("keep_recording"), bool):
        config.output.keep_recording = facts["keep_recording"]
    if facts.get("source"):
        os.environ["OWNSCRIBE_SOURCE_APP"] = str(facts["source"])
    options = facts.get("options")
    extras = _apply_runtime_options(config, options if isinstance(options, dict) else {})
    if extras.discard:  # thrown away just before it was cut off
        _discard_recording(claim.folder, audio.parent)
        return None
    started = facts.get("started")
    bookmarks = _bookmarks(extras, started) if isinstance(started, int | float) else []
    _save_invite(claim.folder, extras, started if isinstance(started, int | float) else None)
    folder = _do_transcribe_and_summarize(config, audio, claim.folder, meeting_title=extras.title,
                                          bookmarks=bookmarks, skip_short=skip_short and _skips_short(config))
    claim.finish(*([folder] if folder else []))
    return folder


def run_recover(config: Config) -> list[dict]:
    """Finishes the recordings that were cut off (see unfinished.py). Returns a row for each:
    {"folder", "status", "error"}, where the status is "finished", "failed" (it's tried again next
    time), "waiting" (for the transcription model to be downloaded), "gave_up" (it failed too often),
    "discarded" (too short, as for any call) or "empty" (nothing was recorded). One that's still being
    recorded or written up is left alone."""
    from ownscribe.audio.rescue import parts_of, rescue, still_recording

    rows = []
    for folder in unfinished.find(config.output.resolved_dir):
        audio_dir = audio_folder_of(config, folder)
        recording = audio_dir / "recording.wav"
        claim = None if still_recording(recording) else unfinished.claim(folder)
        if claim is None:
            continue
        tries = claim.facts.get("tries")
        tries = tries if isinstance(tries, int) else 0
        try:
            if _written_up(folder):
                claim.finish()
                continue
            if not _can_transcribe(config):  # not a try
                rows.append({"folder": str(folder), "status": "waiting"})
                continue
            if tries >= unfinished.MAX_TRIES:
                rows.append({"folder": str(folder), "status": "gave_up"})
                continue
            claim.update(tries=tries + 1)
            rescue(recording)
            audio = _find_audio(audio_dir) if audio_dir.is_dir() else None
            if audio is None or audio.stat().st_size <= _WAV_HEADER_SIZE:
                claim.finish()
                for part in parts_of(recording):
                    part.unlink(missing_ok=True)
                _drop_empty(folder, recording)
                rows.append({"folder": str(folder), "status": "empty"})
                continue
            click.echo(f"Finishing {folder.name}…", err=True)
            done = _finish_recording(config, claim, audio, skip_short=True)
            rows.append({"folder": str(done or folder), "status": "finished" if done else "discarded"})
        except KeyboardInterrupt:  # stopped, for a call say: that wasn't a try
            claim.update(tries=tries)
            raise
        except (Exception, SystemExit) as exc:  # the next one may still work
            logging.getLogger(__name__).warning("Couldn't finish %s", folder.name, exc_info=True)
            rows.append({"folder": str(folder), "status": "failed", "error": str(exc) or type(exc).__name__})
        finally:
            claim.release()
    return rows
