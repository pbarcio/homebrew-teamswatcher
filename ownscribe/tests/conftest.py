"""Shared fixtures for ownscribe tests."""

from __future__ import annotations

import math
import os
import struct
import sys
import tempfile
import wave
from pathlib import Path

import pytest

from ownscribe.transcription.models import Segment, TranscriptResult


@pytest.fixture(autouse=True)
def _no_local_model_titles(request, monkeypatch):
    """Keep tests from loading a real local model to title a recording, whatever happens
    to be downloaded on this machine. Mark a test `real_titles` to opt out."""
    if "real_titles" not in request.keywords:
        monkeypatch.setattr("ownscribe.pipeline._title_from_transcript", lambda *args, **kwargs: "")


@pytest.fixture(autouse=True)
def _no_model_downloads(request, monkeypatch):
    """Keep tests from asking Hugging Face about a model. Mark a test `real_downloads` to opt out."""
    if "real_downloads" not in request.keywords:
        monkeypatch.setattr("ownscribe.downloads.fetch", lambda *args, **kwargs: None)
        monkeypatch.setattr("ownscribe.downloads.fetch_repo", lambda *args, **kwargs: None)


@pytest.fixture(autouse=True)
def _no_voice_splitting(request, monkeypatch):
    """Keep tests from downloading and running the speaker models. Mark a test
    `real_voices` to opt out."""
    if "real_voices" not in request.keywords:
        monkeypatch.setattr("ownscribe.pipeline._split_voices", lambda *args, **kwargs: [])


@pytest.fixture(autouse=True)
def _no_local_model_translation(request, monkeypatch):
    """Keep tests from loading a real local model to translate. Mark a test
    `real_translation` to opt out."""
    if "real_translation" not in request.keywords:
        monkeypatch.setattr("ownscribe.pipeline._translate_segments", lambda *args, **kwargs: 0)


@pytest.fixture(autouse=True)
def _no_local_model_actions(request, monkeypatch):
    """Keep tests from loading a real local model to list action items."""
    if "real_actions" not in request.keywords:
        monkeypatch.setattr("ownscribe.pipeline._extract_actions", lambda *args, **kwargs: 0)


@pytest.fixture(autouse=True)
def _own_passage_cache(tmp_path_factory, monkeypatch):
    """Keep the search cache out of the real ~/.cache."""
    path = tmp_path_factory.mktemp("cache") / "passages.db"
    monkeypatch.setattr("ownscribe.passage_cache.cache_path", lambda: path)


@pytest.fixture
def sample_transcript() -> TranscriptResult:
    """A basic transcript with two segments, no speakers."""
    return TranscriptResult(
        segments=[
            Segment(text="Hello world.", start=0.0, end=1.5),
            Segment(text="How are you?", start=1.5, end=3.0),
        ],
        language="en",
        duration=3.0,
    )


@pytest.fixture
def diarized_transcript() -> TranscriptResult:
    """A transcript with speaker labels."""
    return TranscriptResult(
        segments=[
            Segment(text="Hi, let's get started.", start=0.0, end=2.0, speaker="SPEAKER_00"),
            Segment(text="Sounds good.", start=2.0, end=3.5, speaker="SPEAKER_01"),
            Segment(text="First topic is the budget.", start=3.5, end=6.0, speaker="SPEAKER_00"),
        ],
        language="en",
        duration=6.0,
    )


@pytest.fixture
def tmp_config_file(tmp_path):
    """Write a minimal TOML config to a temp directory and return its path."""
    config_toml = tmp_path / "config.toml"
    config_toml.write_text('[transcription]\nmodel = "large-v3"\n\n[output]\ndir = "/tmp/test-notes"\n')
    return config_toml


@pytest.fixture
def synthetic_wav() -> Path:
    """Generate a 0.5s 440Hz sine wave WAV file (16-bit PCM, 16kHz mono)."""
    sample_rate = 16000
    duration = 0.5
    frequency = 440.0
    n_samples = int(sample_rate * duration)

    samples = []
    for i in range(n_samples):
        t = i / sample_rate
        value = int(32767 * 0.5 * math.sin(2 * math.pi * frequency * t))
        samples.append(struct.pack("<h", value))

    raw = b"".join(samples)

    fd, path = tempfile.mkstemp(suffix=".wav")
    os.close(fd)

    with wave.open(path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(raw)

    yield Path(path)

    Path(path).unlink(missing_ok=True)


def pytest_collection_modifyitems(config: pytest.Config, items: list[pytest.Item]) -> None:
    """Auto-skip tests based on platform and environment."""
    in_ci = os.environ.get("CI", "").lower() in ("true", "1", "yes")

    for item in items:
        if "hardware" in item.keywords and in_ci:
            item.add_marker(pytest.mark.skip(reason="hardware tests disabled in CI"))
        if "macos" in item.keywords and sys.platform != "darwin":
            item.add_marker(pytest.mark.skip(reason="macOS-only test"))


@pytest.fixture(autouse=True)
def _no_embedding_model(request, tmp_path_factory, monkeypatch):
    """Keep the meaning index out of the real ~/.cache, and tests from loading its model. Tests that
    search by meaning give their own Embedder and turn model_ready back on."""
    path = tmp_path_factory.mktemp("meaning") / "meaning.db"
    monkeypatch.setattr("ownscribe.meaning.cache_path", lambda: path)
    monkeypatch.setattr("ownscribe.meaning.model_ready", lambda: False)
