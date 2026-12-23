"""Join a call that was recorded in pieces (Teams dropped and rejoined, or a join that came
just before the real call) into one recording.

The second recording's transcript is added after the first's, its times moved on by when it
started (or, with audio in both, by how long the first audio is), its unnamed voices numbered
on from the first's, and its action items carried over. The audio is joined when both have
it in the same format. The first folder keeps the name; the second goes to the Trash. The
summary, chapters and follow-up email are removed so they can be written again for the
whole call.
"""

from __future__ import annotations

import json
import re
import shutil
from pathlib import Path

from ownscribe.files import write_json, write_text
from ownscribe.output.naming import find_transcript, parse_folder_name, unique_path

_TIME = re.compile(r"\[(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\]")
_SPEAKER_N = re.compile(r"^Speaker (\d+)$")
_AUDIO = ("recording.wav", "recording.flac")
_STALE = ("Summary.md", "summary.md", "Summary.json", "chapters.json", "Follow-up.md")


def _clock(seconds: float) -> str:
    total = round(seconds)
    h, rest = divmod(total, 3600)
    m, s = divmod(rest, 60)
    return f"[{h:02d}:{m:02d}:{s:02d}]" if h else f"[{m:02d}:{s:02d}]"


def shift_times(markdown: str, offset: float) -> str:
    """Every [mm:ss] in *markdown* moved on by *offset* seconds."""
    def bump(m: re.Match) -> str:
        seconds = int(m.group(1) or 0) * 3600 + int(m.group(2)) * 60 + int(m.group(3))
        return _clock(seconds + offset)
    return _TIME.sub(bump, markdown)


def _body(markdown: str) -> str:
    """The transcript without its title and Duration/Language lines."""
    lines = markdown.splitlines()
    out = [line for line in lines if not line.startswith("# ")
           and not line.startswith("**Duration:**") and not line.startswith("**Language:**")]
    return "\n".join(out).strip()


def _duration_seconds(markdown: str) -> float | None:
    m = re.search(r"\*\*Duration:\*\*\s*((?:\d+:)?\d+:\d{2})", markdown)
    if not m:
        return None
    parts = [int(p) for p in m.group(1).split(":")]
    total = 0
    for p in parts:
        total = total * 60 + p
    return float(total)


def _audio(folder: Path) -> Path | None:
    return next((folder / n for n in _AUDIO if (folder / n).is_file()), None)


def _join_audio(first: Path, second: Path, at: float | None = None) -> float | None:
    """Appends *second*'s audio to *first*'s (same format only), from *at* seconds if given. Returns
    where the second starts, in seconds."""
    try:
        import numpy as np
        import soundfile as sf
    except ImportError:
        return None
    # Written next to it first: the only copy of the first call isn't touched until that worked.
    temp = first.with_name(f".{first.name}.part")
    try:
        with sf.SoundFile(str(first)) as a, sf.SoundFile(str(second)) as b:
            if a.samplerate != b.samplerate or a.channels != b.channels:
                return None
            length = a.frames
            wanted = length if at is None else round(at * a.samplerate)
            with sf.SoundFile(str(temp), "w", samplerate=a.samplerate, channels=a.channels,
                              subtype=a.subtype, format=a.format) as out:
                left = min(length, wanted)
                while left > 0 and len(block := a.read(min(left, a.samplerate * 10), dtype="float32", always_2d=True)):
                    out.write(block)
                    left -= len(block)
                for start in range(length, wanted, a.samplerate * 10):
                    out.write(np.zeros((min(wanted - start, a.samplerate * 10), a.channels), "float32"))
                for block in b.blocks(b.samplerate * 10, dtype="float32", always_2d=True):
                    out.write(block)
            rate = a.samplerate
        temp.replace(first)
        return wanted / rate
    except Exception:
        return None
    finally:
        temp.unlink(missing_ok=True)


def merge_recordings(first: Path, second: Path, output_dir: Path | None = None) -> Path:
    """Merges *second* into *first* (the earlier one). Returns *first*. With *output_dir*, items that
    wait for one of the second's items follow it."""
    first, second = first.resolve(), second.resolve()
    a, b = parse_folder_name(first.name), parse_folder_name(second.name)
    if a is None or b is None:
        raise ValueError("Both must be recording folders.")
    if b.started_key < a.started_key:
        first, second = second, first
        a, b = b, a
    ta, tb = find_transcript(first, ("md",)), find_transcript(second, ("md",))
    if ta is None or tb is None:
        raise ValueError("Both recordings need a transcript.")
    text_a, text_b = ta.read_text(errors="replace"), tb.read_text(errors="replace")

    # Where the second part starts in the joined call.
    offset = (b.started - a.started).total_seconds()
    audio_a, audio_b = _audio(first), _audio(second)
    if audio_a and audio_b and audio_a.suffix == audio_b.suffix:
        joined = _join_audio(audio_a, audio_b)
        if joined is not None:
            offset = joined
            for track in ("recording.me.wav", "recording.them.wav"):  # each side's own, when kept
                if (first / track).is_file() and (second / track).is_file():
                    _join_audio(first / track, second / track, at=joined)
    elif audio_b and not audio_a:
        shutil.move(str(audio_b), str(first / audio_b.name))  # better than losing it

    # Unnamed voices in the second part are other people as far as we know: number them on.
    record_a = _read(first / "speakers.json")
    record_b = _read(second / "speakers.json")
    used = [int(m.group(1)) for s in (record_a or {}).get("speakers", [])
            if (m := _SPEAKER_N.match(s.get("label", "")))]
    next_n = max(used, default=0) + 1
    renames: dict[str, str] = {}
    for s in (record_b or {}).get("speakers", []):
        if _SPEAKER_N.match(s.get("label", "")) and not s.get("named"):
            renames[s["label"]] = f"Speaker {next_n}"
            next_n += 1
    body_b = shift_times(_body(text_b), offset)
    for old, new in sorted(renames.items(), key=lambda kv: -len(kv[0])):
        body_b = body_b.replace(f"**{old}**", f"**{new}**")

    total = (_duration_seconds(text_b) or 0) + offset
    header: list[str] = []
    for line in text_a.splitlines():
        if re.match(r"^\*\*[^*]+\*\*\s+\[", line) or line.startswith("["):
            break
        header.append(line)
    head = "\n".join(header) or "# Transcript"
    head = re.sub(r"\*\*Duration:\*\*\s*\S+", f"**Duration:** {_clock(total)[1:-1]}", head)
    write_text(ta, head.rstrip() + "\n\n" + _body(text_a) + "\n\n" + body_b + "\n")

    if record_a is not None or record_b is not None:
        merged = record_a or {k: v for k, v in (record_b or {}).items() if k != "speakers"} | {"speakers": []}
        for s in (record_b or {}).get("speakers", []):
            s = {**s, "label": renames.get(s.get("label"), s.get("label"))}
            same = next((x for x in merged["speakers"] if x.get("label") == s["label"]), None)
            if same:
                same["seconds"] = round(same.get("seconds", 0) + s.get("seconds", 0), 1)
            else:
                merged["speakers"].append(s)
        write_json(first / "speakers.json", merged)

    actions_a = _read(first / "actions.json") or {}
    actions_b = _read(second / "actions.json") or {}
    if actions_b.get("items"):
        items = list(actions_a.get("items", []))
        for item in actions_b["items"]:
            item = {**item, "id": "b" + str(item.get("id", ""))}
            if isinstance(item.get("at"), (int, float)):
                item["at"] = item["at"] + offset
            if item.get("owner") in renames:
                item["owner"] = renames[item["owner"]]
            items.append(item)
        write_json(first / "actions.json", {**actions_a, "items": items})

        if output_dir is not None:
            from ownscribe.rename import follow_items

            follow_items(output_dir, second.name, first.name, "b")
    for name in _STALE:
        (first / name).unlink(missing_ok=True)
    trash = Path.home() / ".Trash"
    if trash.is_dir():
        shutil.move(str(second), str(unique_path(trash / second.name)))
    else:
        shutil.rmtree(second, ignore_errors=True)
    return first


def _read(path: Path) -> dict | None:
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None
