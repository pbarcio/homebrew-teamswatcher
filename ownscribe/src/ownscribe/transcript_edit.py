"""Remove part of a recording: what was said between two times is taken out of the
transcript (Transcript.md, the transcript in Notes.md and transcript.json) and the audio
is silenced there, so it can't be played back.

The summary, action items and follow-up email are not rewritten here: TeamsWatcher offers
to rewrite the summary afterwards.
"""

from __future__ import annotations

import json
import re
from pathlib import Path

from ownscribe.files import write_json, write_text
from ownscribe.output.markdown import _SPEAKER_LINE_RE, _STAMPED_LINE_RE, _TRANSLATION_PREFIX, _parse_time

_TRANSLATION = _TRANSLATION_PREFIX.strip()


def _units(lines: list[str]) -> list[dict]:
    """Groups transcript lines: a speaker header with its body (and translation), a stamped
    line (and translation), or anything else, kept as it is."""
    units: list[dict] = []
    speaker = None
    awaiting_body = False
    for line in lines:
        stripped = line.strip()
        if m := _SPEAKER_LINE_RE.match(stripped):
            speaker = m.group("speaker").strip()
            units.append({"kind": "header", "start": _parse_time(m), "speaker": speaker, "lines": [line]})
            awaiting_body = True
            continue
        if stripped.startswith(_TRANSLATION) and units and units[-1]["kind"] != "other":
            units[-1]["lines"].append(line)
            continue
        if awaiting_body and stripped and not stripped.startswith(">"):
            units[-1]["lines"].append(line)
            awaiting_body = False
            continue
        if stripped:
            awaiting_body = False
        if (m := _STAMPED_LINE_RE.match(stripped)) and stripped.startswith("["):
            units.append({"kind": "line", "start": _parse_time(m), "speaker": speaker, "lines": [line],
                          "stamp": stripped[: stripped.index("]") + 1], "text": m.group("text")})
            continue
        units.append({"kind": "other", "lines": [line]})
    return units


def cut_markdown(text: str, start: float, end: float) -> tuple[str, int]:
    """*text* without the transcript lines that start at or after *start* and before *end*.
    Speaker headers are kept right: when a turn's first line goes, its next line becomes the
    header; when two turns of the same speaker meet, they join. Returns (text, lines removed)."""
    out: list[str] = []
    removed = 0
    pending = None  # speaker whose header was removed, while their turn goes on
    last_speaker = None

    def trim_blank() -> None:
        while out and not out[-1].strip():
            out.pop()

    for unit in _units(text.split("\n")):
        kind = unit["kind"]
        if kind == "other":
            out.extend(unit["lines"])
            continue
        if start <= unit["start"] < end:
            removed += 1
            if kind == "header":
                pending = unit["speaker"]
            continue
        if kind == "header":
            pending = None
            if unit["speaker"] == last_speaker and len(unit["lines"]) > 1:
                # Same speaker as the turn before: carry on that turn.
                stamp = unit["lines"][0].strip()
                stamp = stamp[stamp.rindex("[") :]
                trim_blank()
                out.append(f"{stamp} {unit['lines'][1].strip()}")
                out.extend(unit["lines"][2:])
            else:
                out.extend(unit["lines"])
            last_speaker = unit["speaker"]
            continue
        if pending is not None and unit["speaker"] == pending and last_speaker != pending:
            out += ["", f"**{pending}** {unit['stamp']}", unit["text"].strip(), *unit["lines"][1:]]
        else:
            out.extend(unit["lines"])
        pending = None
        last_speaker = unit["speaker"]
    if not removed:
        return text, 0
    return re.sub(r"\n{3,}", "\n\n", "\n".join(out)), removed


def cut_notes(text: str, start: float, end: float) -> tuple[str, int]:
    """Notes.md with the same lines cut from its "## Transcript" section."""
    match = re.search(r"^## Transcript\s*$", text, re.MULTILINE)
    if not match:
        return text, 0
    tail, removed = cut_markdown(text[match.end():], start, end)
    return text[: match.end()] + tail, removed


def silence_wav(path: Path, start: float, end: float) -> bool:
    """Zeroes the audio between *start* and *end*, in place, keeping the file's own format.
    False when it can't be read as audio."""
    import soundfile as sf

    temp = path.with_name(f".{path.name}.part")
    try:
        with sf.SoundFile(str(path)) as source, sf.SoundFile(
                str(temp), "w", samplerate=source.samplerate, channels=source.channels,
                subtype=source.subtype, format=source.format, endian=source.endian) as dest:
            first, last = int(max(0.0, start) * source.samplerate), int(end * source.samplerate)
            # What's kept is copied as it was: 16-bit audio isn't turned into floats and back.
            dtype = {"PCM_16": "int16", "PCM_U8": "int16", "PCM_24": "int32", "PCM_32": "int32",
                     "DOUBLE": "float64"}.get(source.subtype, "float32")
            position = 0
            while len(frames := source.read(source.samplerate * 10, dtype=dtype, always_2d=True)):
                lo, hi = max(first, position), min(last, position + len(frames))
                if lo < hi:
                    frames[lo - position : hi - position] = 0
                dest.write(frames)
                position += len(frames)
        temp.replace(path)
        return True
    except (sf.LibsndfileError, OSError, ValueError):
        return False
    finally:
        temp.unlink(missing_ok=True)


def _cut_json(path: Path, start: float, end: float) -> int:
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return 0
    segments = data.get("segments") if isinstance(data, dict) else None
    if not isinstance(segments, list):
        return 0
    kept = [s for s in segments if not (isinstance(s, dict) and start <= float(s.get("start") or 0) < end)]
    if len(kept) == len(segments):
        return 0
    data["segments"] = kept
    write_json(path, data)
    return len(segments) - len(kept)


def _recordings(folder: Path) -> list[Path]:
    """The audio in *folder*: the call, and each side's own track when they're kept."""
    names = ("recording.wav", "recording.flac", "recording.m4a", "recording.me.wav", "recording.them.wav")
    return [folder / name for name in names if (folder / name).is_file()]


def cut_range(folder: Path, start: float, end: float, audio: bool = True, audio_folder: Path | None = None) -> dict:
    """Takes *start*–*end* (seconds) out of the recording in *folder* (its audio may be in
    *audio_folder*). Returns what changed; "audio_left" names audio that couldn't be silenced."""
    from ownscribe.meeting_info import read_info, update_info
    from ownscribe.output.naming import NOTES_FILE

    if end <= start:
        raise ValueError("The end must be after the start.")
    folder = Path(folder)
    recordings = _recordings(folder)
    if audio_folder is not None and audio_folder != folder:
        recordings += _recordings(audio_folder)
    removed = 0
    files: list[str] = []
    for name in ("Transcript.md", "transcript.md"):
        path = folder / name
        if path.exists():
            text, count = cut_markdown(path.read_text(), start, end)
            if count:
                write_text(path, text)
                removed = max(removed, count)
                files.append(name)
    notes = folder / NOTES_FILE
    if notes.exists():
        text, count = cut_notes(notes.read_text(), start, end)
        if count:
            write_text(notes, text)
            files.append(NOTES_FILE)
    for name in ("transcript.json", "Transcript.json"):
        path = folder / name
        if path.exists() and (count := _cut_json(path, start, end)):
            removed = max(removed, count)
            files.append(name)
    silenced = False
    left = []
    for recording in recordings if audio else []:
        if silence_wav(recording, start, end):
            silenced = True
            files.append(recording.name)
        else:
            left.append(recording.name)
    if removed or silenced:
        cuts = read_info(folder).get("cuts") or []
        cuts.append([round(start, 1), round(end, 1)])
        update_info(folder, cuts=cuts)
    return {"removed": removed, "audio_silenced": silenced, "files": files, "audio_left": left}
