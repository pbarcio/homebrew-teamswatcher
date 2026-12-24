"""Put voices on transcript lines, and keep a record of them for naming after the call."""

from __future__ import annotations

import json
import logging
from dataclasses import asdict, dataclass, field
from pathlib import Path

from ownscribe.files import write_json
from ownscribe.speakers.diarize import Voice
from ownscribe.speakers.library import VoiceLibrary
from ownscribe.transcription.models import Segment, TranscriptResult

logger = logging.getLogger(__name__)

RECORD_FILE = "speakers.json"
_SAMPLES_PER_SPEAKER = 3


@dataclass
class SpeakerInfo:
    """One of the other people on the call, as written in speakers.json."""

    label: str  # what the transcript calls them now: "Speaker 2", "Sarah", or "Them"
    seconds: float = 0.0  # how long they spoke
    samples: list[dict] = field(default_factory=list)  # a few {"start", "text"} lines they said
    named: bool = False  # label is a real name (recognized, or named after the call)
    recognized: bool = False  # named automatically from a remembered voice
    score: float | None = None  # similarity to the remembered voice
    suggestion: str | None = None  # a name that may fit, for the person to confirm
    suggestion_source: str | None = None  # "voice" or "conversation"
    embedding: list[float] | None = None  # the voiceprint; only kept when voices are remembered


def _overlap(start: float, end: float, turns: list[tuple[float, float]]) -> float:
    return sum(max(0.0, min(end, b) - max(start, a)) for a, b in turns)


def _distance(start: float, end: float, turns: list[tuple[float, float]]) -> float:
    mid = (start + end) / 2
    return min((0.0 if a <= mid <= b else min(abs(mid - a), abs(mid - b))) for a, b in turns)


def voice_for(seg: Segment, voices: list[Voice]) -> Voice | None:
    """The voice that speaks most during *seg* (or nearest to it, if none overlaps)."""
    candidates = [v for v in voices if v.turns]
    if not candidates:
        return None
    best = max(candidates, key=lambda v: _overlap(seg.start, seg.end, v.turns))
    if _overlap(seg.start, seg.end, best.turns) > 0:
        return best
    return min(candidates, key=lambda v: _distance(seg.start, seg.end, v.turns))


def _clean(name: str) -> str:
    from ownscribe.speakers.rename import clean_name

    return clean_name(name)


def named_voices(voices: list[Voice], moments) -> dict[int, str]:
    """The voices you named during the call: for each {"from", "to", "name"} moment (seconds), whoever
    talked most then. Captions come a little after the words, so it looks a second back."""
    found: dict[int, str] = {}
    for moment in moments if isinstance(moments, list) else []:
        try:
            start, end, name = float(moment["from"]) - 1.0, float(moment["to"]), _clean(moment["name"])
        except (KeyError, TypeError, ValueError):
            continue
        heard = [(o, v.index) for v in voices if (o := _overlap(start, end, v.turns)) > 0]
        if heard and name:
            found[max(heard)[1]] = name  # named twice: the last one counts
    return found


def _samples(segments: list[Segment]) -> list[dict]:
    """A few of the longest things someone said, in the order they said them."""
    useful = [s for s in segments if len(s.text.split()) >= 4] or segments
    longest = sorted(useful, key=lambda s: len(s.text), reverse=True)[:_SAMPLES_PER_SPEAKER]
    return [{"start": round(s.start, 1), "end": round(s.end, 1), "text": s.text.strip()}
            for s in sorted(longest, key=lambda s: s.start)]


def assign_voices(
    result: TranscriptResult,
    voices: list[Voice],
    them_label: str,
    library: VoiceLibrary | None = None,
    keep_embeddings: bool = False,
    match_threshold: float | None = None,
    attendees: list[str] | None = None,
    named: dict[int, str] | None = None,
) -> list[SpeakerInfo]:
    """Relabel the "them" lines of *result* by voice; return who's who.

    Remembered voices (when a *library* is given) are labeled with their names. Other
    voices become "Speaker 1", "Speaker 2", ... in order of first appearance, except
    that a lone unrecognized voice keeps *them_label*, as before voices were told apart.
    *named* gives the voices you named during the call; that beats any match.
    """
    named = named or {}
    theirs = [seg for seg in result.segments if seg.speaker == them_label]
    if not theirs or not voices:
        return []

    by_voice: dict[int, list[Segment]] = {}
    for seg in theirs:
        voice = voice_for(seg, voices)
        if voice is not None:
            by_voice.setdefault(voice.index, []).append(seg)
    used = sorted((v for v in voices if v.index in by_voice), key=lambda v: by_voice[v.index][0].start)
    if not used:
        return []

    matches = {}
    if library is not None:
        kwargs = {"threshold": match_threshold} if match_threshold is not None else {}
        invited = library.invited(attendees or [])
        matches = {v.index: library.match(v.embedding, invited=invited, **kwargs) for v in used}

    # Someone you pointed out isn't also another voice, unless you said so.
    pointed_out = set(named.values())
    for index, match in matches.items():
        if index in named or (match and match.name in pointed_out):
            matches[index] = None
    unknown = [v for v in used if v.index not in named and not (matches.get(v.index) and matches[v.index].confident)]
    numbered = {v.index: f"Speaker {n}" for n, v in enumerate(unknown, start=1)}
    if len(unknown) == 1 and len(used) == 1:
        numbered[unknown[0].index] = them_label

    infos: list[SpeakerInfo] = []
    for voice in used:
        segs = by_voice[voice.index]
        match = matches.get(voice.index)
        confident = bool(match and match.confident)
        label = named.get(voice.index) or (match.name if confident else numbered[voice.index])
        for seg in segs:
            seg.speaker = label
            for word in seg.words:
                word.speaker = label
        info = SpeakerInfo(
            label=label,
            seconds=round(sum(s.end - s.start for s in segs), 1),
            samples=_samples(segs),
            named=confident or voice.index in named,
            recognized=confident,
            score=round(match.score, 3) if match else None,
            suggestion=match.name if match and not confident else None,
            suggestion_source="voice" if match and not confident else None,
            embedding=(
                [round(float(x), 6) for x in voice.embedding]
                if keep_embeddings and voice.embedding is not None
                else None
            ),
        )
        # Two voices recognized as the same person are one speaker.
        existing = next((i for i in infos if i.label == label), None)
        if existing is not None:
            existing.seconds = round(existing.seconds + info.seconds, 1)
            existing.samples = sorted([*existing.samples, *info.samples], key=lambda s: s["start"])[
                :_SAMPLES_PER_SPEAKER
            ]
            continue
        infos.append(info)
    return infos


# -- speakers.json ------------------------------------------------------------------------


def write_record(folder: Path, infos: list[SpeakerInfo], me_label: str, them_label: str) -> Path:
    path = folder / RECORD_FILE
    data = {
        "version": 1,
        "me": me_label,
        "them": them_label,
        "speakers": [{k: v for k, v in asdict(i).items() if v is not None} for i in infos],
    }
    return write_json(path, data)


def read_record(folder: Path) -> dict | None:
    path = folder / RECORD_FILE
    if not path.is_file():
        return None
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) and isinstance(data.get("speakers"), list) else None


def unnamed_count(infos: list[SpeakerInfo]) -> int:
    return sum(1 for i in infos if not i.named)


def set_ignored(folder: Path, labels: list[str], ignored: bool = True) -> list[str]:
    """Marks unnamed voices as ignored (or not): ones you won't name, such as several people
    mixed into one voice. They keep their label in the transcript, but no longer count as voices
    to name and get no name suggestions. Returns the labels changed."""
    record = read_record(folder)
    if record is None:
        return []
    changed: list[str] = []
    for s in record["speakers"]:
        if s.get("label") not in labels or s.get("named") or bool(s.get("ignored")) == ignored:
            continue
        if ignored:
            s["ignored"] = True
            for key in ("suggestion", "suggestion_source", "clues", "clue_count"):
                s.pop(key, None)
        else:
            s.pop("ignored", None)
        changed.append(s["label"])
    if changed:
        write_json(folder / RECORD_FILE, record)
    return changed


def rematch_folders(folders: list[Path], library, threshold: float | None = None) -> list[dict]:
    """Suggests remembered names for unnamed voices in earlier recordings (those whose
    voiceprint was kept). Only suggestions: nothing is renamed. Returns what was suggested."""
    import numpy as np

    from ownscribe.meeting_info import read_info

    found: list[dict] = []
    for folder in folders:
        record = read_record(folder)
        if record is None:
            continue
        candidates = [s for s in record["speakers"]
                      if not s.get("named") and not s.get("ignored") and s.get("embedding")
                      and s.get("suggestion_source") != "conversation"]
        if not candidates:
            continue
        try:
            attendees = read_info(folder).get("attendees") or []
        except OSError:
            attendees = []
        invited = library.invited([a for a in attendees if isinstance(a, str)])
        taken = {s.get("label") for s in record["speakers"] if s.get("named")}
        changed = False
        for s in candidates:
            kwargs = {"threshold": threshold} if threshold is not None else {}
            match = library.match(np.asarray(s["embedding"], dtype=np.float32), invited=invited, **kwargs)
            if match is None or match.name in taken or s.get("suggestion") == match.name:
                continue
            s["suggestion"] = match.name
            s["suggestion_source"] = "voice"
            s["score"] = round(match.score, 3)
            changed = True
            found.append({"folder": str(folder), "speaker": s.get("label"), "name": match.name,
                          "score": round(match.score, 3)})
        if changed:
            write_json(folder / RECORD_FILE, record)
    return found
