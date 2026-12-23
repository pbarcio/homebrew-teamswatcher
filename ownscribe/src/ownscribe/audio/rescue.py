"""Puts together a recording the audio helper didn't get to finish.

The helper records your microphone and the call's audio into two files and joins them when it
stops. When it's killed first (a crash, the Mac restarting), the two files are still there.
"""

from __future__ import annotations

import contextlib
import shutil
import subprocess
import time
from pathlib import Path

_RATE = 24000  # as the helper writes it
_QUIET_SECONDS = 20


def parts_of(audio_path: Path) -> tuple[Path, Path]:
    """(the call's audio, your microphone): the helper's own files while it records *audio_path*."""
    return Path(f"{audio_path}.sys.tmp.wav"), Path(f"{audio_path}.mic.tmp.wav")


def still_recording(audio_path: Path) -> bool:
    """The helper's files are there and it was writing just now: it outlived the ownscribe that
    started it, and is about to stop and join them itself."""
    from ownscribe.transcription.channels import split_track_paths

    parts = parts_of(audio_path)
    if not any(part.exists() for part in parts):
        return False
    for path in (*parts, audio_path, *split_track_paths(audio_path)):
        with contextlib.suppress(OSError):
            if time.time() - path.stat().st_mtime < _QUIET_SECONDS:
                return True
    return False


def rescue(audio_path: Path) -> bool:
    """Writes *audio_path* and its two tracks from the helper's files, if it left any. They're only
    deleted once that worked; if it can't be done, RuntimeError says why (what's at *audio_path* then
    may be half a recording). Returns whether there's a recording at *audio_path* now."""
    from ownscribe.transcription.channels import split_track_paths

    audio_path = Path(audio_path)
    system, mic = parts_of(audio_path)
    if not any(part.exists() and _has_audio(part) for part in (system, mic)):
        return audio_path.exists()
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg is None:
        raise RuntimeError("ffmpeg is needed to put the recording together. Install it with: brew install ffmpeg")

    def run(*args: str) -> None:
        done = subprocess.run([ffmpeg, "-nostdin", "-loglevel", "error", "-y", *args], capture_output=True, text=True)
        if done.returncode != 0:
            raise RuntimeError(f"The recording couldn't be put together: {done.stderr.strip()[-300:]}")

    me, them = split_track_paths(audio_path)
    tracks = []
    for part, track in ((mic, me), (system, them)):
        # The length in the file's header was never filled in, so read to the end of the file.
        if part.exists() and _has_audio(part):
            run("-ignore_length", "1", "-i", str(part), "-ac", "1", "-ar", str(_RATE), "-c:a", "pcm_f32le", str(track))
            tracks.append(track)
    joined = audio_path.with_name(f".{audio_path.stem}.joining.wav")
    inputs = [arg for track in tracks for arg in ("-i", str(track))]
    mix = ["-filter_complex", "amix=inputs=2:duration=longest:normalize=0"] if len(tracks) == 2 else []
    try:
        run(*inputs, *mix, "-c:a", "pcm_f32le", str(joined))
        joined.replace(audio_path)
    finally:
        joined.unlink(missing_ok=True)
    for part in (system, mic):
        part.unlink(missing_ok=True)
    return True


def _has_audio(path: Path) -> bool:
    return path.stat().st_size > 8192  # more than a header (the helper's is 4 KB)
