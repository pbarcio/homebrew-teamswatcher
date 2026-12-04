"""Remove part of a recording: what was said between two times is taken out of the
transcript (Transcript.md, the transcript in Notes.md and transcript.json) and the audio
is silenced there, so it can't be played back.

The summary, action items and follow-up email are not rewritten here: TeamsWatcher offers
to rewrite the summary afterwards.
"""

from __future__ import annotations

import json
import re
import wave
from pathlib import Path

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
    """Zeroes the audio between *start* and *end*, in place. False when it isn't a WAV."""
    try:
        source = wave.open(str(path), "rb")  # noqa: SIM115 - closed by the with below
    except (wave.Error, EOFError, OSError):
        return False
    temp = path.with_name(path.name + ".part")
    with source, wave.open(str(temp), "wb") as dest:
        dest.setparams(source.getparams())
        rate, width = source.getframerate(), source.getsampwidth() * source.getnchannels()
        first, last = int(max(0.0, start) * rate), int(end * rate)
        position, chunk = 0, rate * 10
        while True:
            frames = source.readframes(chunk)
            if not frames:
                break
            count = len(frames) // width
            lo, hi = max(first, position), min(last, position + count)
            if lo < hi:
                buf = bytearray(frames)
                buf[(lo - position) * width : (hi - position) * width] = bytes((hi - lo) * width)
                frames = bytes(buf)
            dest.writeframes(frames)
            position += count
    temp.replace(path)
    return True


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
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    return len(segments) - len(kept)


def cut_range(folder: Path, start: float, end: float, audio: bool = True) -> dict:
    """Takes *start*–*end* (seconds) out of the recording in *folder*. Returns what changed."""
    from ownscribe.meeting_info import read_info, update_info
    from ownscribe.output.naming import NOTES_FILE

    if end <= start:
        raise ValueError("The end must be after the start.")
    folder = Path(folder)
    removed = 0
    files: list[str] = []
    for name in ("Transcript.md", "transcript.md"):
        path = folder / name
        if path.exists():
            text, count = cut_markdown(path.read_text(), start, end)
            if count:
                path.write_text(text)
                removed = max(removed, count)
                files.append(name)
    notes = folder / NOTES_FILE
    if notes.exists():
        text, count = cut_notes(notes.read_text(), start, end)
        if count:
            notes.write_text(text)
            files.append(NOTES_FILE)
    for name in ("transcript.json", "Transcript.json"):
        path = folder / name
        if path.exists() and (count := _cut_json(path, start, end)):
            removed = max(removed, count)
            files.append(name)
    silenced = False
    recording = folder / "recording.wav"
    if audio and recording.exists():
        silenced = silence_wav(recording, start, end)
        if silenced:
            files.append(recording.name)
    if removed or silenced:
        cuts = read_info(folder).get("cuts") or []
        cuts.append([round(start, 1), round(end, 1)])
        update_info(folder, cuts=cuts)
    return {"removed": removed, "audio_silenced": silenced, "files": files}
