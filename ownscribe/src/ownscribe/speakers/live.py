"""Who's talking, during the call: `ownscribe voices live`, run by TeamsWatcher's live captions.

Reads requests on stdin, a JSON line each:

    {"invited": ["Dana Fox"]}                       people in the meeting
    {"id": "A1", "samples": 48000}                  a caption's audio, followed by that many float32 at 16 kHz
    {"id": "A1", "is": "Dana"}                      you said who that was

and writes {"id": "A1", "name": "Dana"} for each caption it's sure about, earlier ones included once
you've named someone. Nothing is saved: the voices are told apart again, better, after the call.
"""

from __future__ import annotations

import json
from collections.abc import Callable
from typing import BinaryIO

import numpy as np

from ownscribe.speakers.library import VoiceLibrary

SAMPLE_RATE = 16000
#: Less speech than this in a caption says too little about the voice.
MIN_SECONDS = 2.0
#: One caption is a much shorter sample than a whole call, so it must match better.
LIBRARY_THRESHOLD = 0.55
#: Against captions you named in this call: same microphone, same line.
CALL_THRESHOLD = 0.6
_MARGIN = 0.08


def speech_only(samples: np.ndarray) -> np.ndarray:
    """*samples* without the pauses (20 ms steps much quieter than the loud ones)."""
    step = SAMPLE_RATE // 50
    frames = samples[: len(samples) // step * step].reshape(-1, step)
    if not len(frames):
        return samples[:0]
    loud = np.sqrt((frames**2).mean(axis=1))
    return frames[loud > max(1e-4, float(np.percentile(loud, 90)) * 0.1)].reshape(-1)


class LiveVoices:
    def __init__(self, embed: Callable[[np.ndarray], np.ndarray | None], library: VoiceLibrary | None) -> None:
        self._embed = embed
        self._library = library
        self._invited: set[str] = set()
        self._heard: dict[str, np.ndarray] = {}
        self._said: dict[str, str] = {}  # what you named
        self._told: dict[str, str] = {}  # what was sent

    def invite(self, names: list[str]) -> None:
        self._invited = self._library.invited(names) if self._library else set()

    def hear(self, line: str, samples: np.ndarray) -> list[dict]:
        speech = speech_only(samples)
        if len(speech) < MIN_SECONDS * SAMPLE_RATE:
            return []
        voice = self._embed(speech)
        if voice is None:
            return []
        self._heard[line] = voice
        return self._tell([line])

    def name(self, line: str, name: str) -> list[dict]:
        self._said[line] = name
        self._told[line] = name
        return self._tell([i for i in self._heard if i not in self._said])

    def _tell(self, lines: list[str]) -> list[dict]:
        out = []
        for line in lines:
            name = self._said.get(line) or self._who(self._heard[line])
            if name and self._told.get(line) != name:
                self._told[line] = name
                out.append({"id": line, "name": name})
        return out

    def _who(self, voice: np.ndarray) -> str | None:
        scores: dict[str, float] = {}
        for line, name in self._said.items():
            if line in self._heard:
                scores[name] = max(scores.get(name, -1.0), float(np.dot(voice, self._heard[line])))
        ranked = sorted(scores.items(), key=lambda kv: kv[1], reverse=True)
        if ranked and ranked[0][1] >= CALL_THRESHOLD and (len(ranked) == 1 or ranked[0][1] - ranked[1][1] >= _MARGIN):
            return ranked[0][0]
        if self._library is None:
            return None
        match = self._library.match(voice, threshold=LIBRARY_THRESHOLD, invited=self._invited)
        if not match or not match.confident:
            return None
        # Two people at once sound a bit like both of them.
        from ownscribe.speakers.library import same_person

        rivals = [self._library.score(voice, n) or 0.0 for n in self._library.names if not same_person(n, match.name)]
        return match.name if match.score - max(rivals, default=-1.0) >= _MARGIN else None


def serve(voices: LiveVoices, source: BinaryIO, write: Callable[[str], None]) -> None:
    """Answers requests from *source* until it closes."""
    while header := source.readline():
        try:
            request = json.loads(header)
        except ValueError:
            return  # out of step with the audio: nothing after this can be trusted
        if "invited" in request:
            voices.invite([str(n) for n in request["invited"]])
            continue
        line = str(request.get("id"))
        if "is" in request:
            found = voices.name(line, str(request["is"]))
        else:
            size = int(request["samples"]) * 4
            data = source.read(size)
            if len(data) < size:
                return
            found = voices.hear(line, np.frombuffer(data, dtype="<f4"))
        for row in found:
            write(json.dumps(row, ensure_ascii=False))


def embedder(models) -> Callable[[np.ndarray], np.ndarray | None]:
    import sherpa_onnx as so

    from ownscribe.speakers.diarize import voiceprint

    extractor = so.SpeakerEmbeddingExtractor(so.SpeakerEmbeddingExtractorConfig(
        model=str(models.embedding), num_threads=2))  # leaves the rest for the call and the captions
    return lambda speech: voiceprint(speech, [(0.0, len(speech) / SAMPLE_RATE)], extractor)
