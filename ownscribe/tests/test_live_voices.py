"""Naming live captions by voice."""

from __future__ import annotations

import io
import json

import numpy as np

from ownscribe.speakers.library import VoiceLibrary
from ownscribe.speakers.live import LiveVoices, serve, speech_only


def _voice(*parts):
    v = np.array(parts, dtype=np.float32)
    return v / np.linalg.norm(v)


ANA, BO = _voice(1, 0, 0, 0), _voice(0, 1, 0, 0)


def _audio(kind, seconds=3.0):
    """Stand-in audio: its level says which voice it is."""
    return np.full(int(16000 * seconds), {"ana": 0.1, "bo": 0.2, "blend": 0.3}[kind], dtype=np.float32)


def _embed(speech):
    return {1: ANA, 2: BO, 3: _voice(1, 1, 0, 0)}[round(float(speech[0]) * 10)]


def _ask(library, *requests):
    raw = b""
    for request, audio in requests:
        raw += json.dumps(request).encode() + b"\n" + (audio.astype("<f4").tobytes() if audio is not None else b"")
    out = []
    serve(LiveVoices(_embed, library), io.BytesIO(raw), lambda s: out.append(json.loads(s)))
    return out


def _line(name, kind, seconds=3.0):
    audio = _audio(kind, seconds)
    return {"id": name, "samples": len(audio)}, audio


def test_a_remembered_voice_is_named_and_a_doubtful_one_is_not(tmp_path):
    library = VoiceLibrary(tmp_path / "v.json")
    library.add("Ana", ANA)
    library.add("Bo", BO)
    assert _ask(library, _line("1", "ana"), _line("2", "blend"), _line("3", "bo", 1.0)) == [{"id": "1", "name": "Ana"}]


def test_naming_one_line_names_the_rest_of_that_voice():
    out = _ask(None, _line("1", "ana"), _line("2", "bo"), _line("3", "ana"), ({"id": "1", "is": "Ana"}, None),
               _line("4", "ana"), _line("5", "bo"))
    assert out == [{"id": "3", "name": "Ana"}, {"id": "4", "name": "Ana"}]


def test_your_word_beats_a_remembered_match(tmp_path):
    library = VoiceLibrary(tmp_path / "v.json")
    library.add("Wrong", ANA)
    out = _ask(library, _line("1", "ana"), ({"id": "1", "is": "Ana"}, None), _line("2", "ana"))
    assert out == [{"id": "1", "name": "Wrong"}, {"id": "2", "name": "Ana"}]


def test_broken_input_stops_quietly():
    out = []
    serve(LiveVoices(_embed, None), io.BytesIO(b'{"id": "1", "samples": 99}\nabc'), out.append)
    serve(LiveVoices(_embed, None), io.BytesIO(b"nonsense\n"), out.append)
    assert out == []


def test_pauses_do_not_count():
    speech = np.concatenate([np.full(16000, 0.2), np.zeros(48000), np.full(16000, 0.2)]).astype(np.float32)
    assert abs(len(speech_only(speech)) - 32000) < 700
