"""Split one audio track into voices: who speaks when, plus a voiceprint for each voice."""

from __future__ import annotations

import logging
import os
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

from ownscribe.speakers.models import SpeakerModels

logger = logging.getLogger(__name__)

SAMPLE_RATE = 16000

#: How readily turns are grouped into one voice. Higher = fewer voices. 0.7 separated the
#: four speakers of sherpa-onnx's test recording exactly; lower values split people up.
DEFAULT_CLUSTER_THRESHOLD = 0.7

# A voiceprint is averaged over at most this much of a voice's speech, longest turns
# first: plenty for a stable print, and it keeps long calls quick.
_EMBEDDING_SECONDS = 90.0
_MIN_TURN_FOR_EMBEDDING = 1.0


@dataclass
class Voice:
    """One voice found in a track."""

    index: int  # order of first appearance, from 0
    turns: list[tuple[float, float]] = field(default_factory=list)  # (start, end) seconds
    embedding: np.ndarray | None = None  # unit-length voiceprint

    @property
    def seconds(self) -> float:
        return sum(end - start for start, end in self.turns)


def load_mono_16k(path: Path) -> np.ndarray:
    """A track as mono float32 at 16 kHz (what the models expect)."""
    import soundfile as sf

    samples, rate = sf.read(path, dtype="float32", always_2d=False)
    if samples.ndim > 1:
        samples = samples.mean(axis=1)
    if rate != SAMPLE_RATE:
        from math import gcd

        from scipy.signal import resample_poly

        g = gcd(int(rate), SAMPLE_RATE)
        samples = resample_poly(samples, SAMPLE_RATE // g, int(rate) // g).astype(np.float32)
    return np.ascontiguousarray(samples, dtype=np.float32)


def _threads() -> int:
    return max(1, min(8, (os.cpu_count() or 2) - 1))


def _segmentation_config(models: SpeakerModels):
    import sherpa_onnx as so

    return so.OfflineSpeakerSegmentationModelConfig(
        pyannote=so.OfflineSpeakerSegmentationPyannoteModelConfig(model=str(models.segmentation)),
        num_threads=_threads(),
    )


def _embedding_config(models: SpeakerModels):
    import sherpa_onnx as so

    return so.SpeakerEmbeddingExtractorConfig(model=str(models.embedding), num_threads=_threads())


def find_turns(
    samples: np.ndarray, models: SpeakerModels, threshold: float = DEFAULT_CLUSTER_THRESHOLD
) -> list[tuple[float, float, int]]:
    """(start, end, speaker) turns in *samples* (16 kHz mono), sorted by start."""
    import sherpa_onnx as so

    config = so.OfflineSpeakerDiarizationConfig(
        segmentation=_segmentation_config(models),
        embedding=_embedding_config(models),
        clustering=so.FastClusteringConfig(num_clusters=-1, threshold=threshold),
        min_duration_on=0.3,
        min_duration_off=0.5,
    )
    if not config.validate():
        raise RuntimeError("The speaker model configuration is invalid.")
    result = so.OfflineSpeakerDiarization(config).process(samples).sort_by_start_time()
    return [(float(seg.start), float(seg.end), int(seg.speaker)) for seg in result]


def _normalized(vector) -> np.ndarray | None:
    v = np.asarray(vector, dtype=np.float32)
    norm = float(np.linalg.norm(v))
    return v / norm if norm > 0 else None


def voiceprint(samples: np.ndarray, turns: list[tuple[float, float]], extractor) -> np.ndarray | None:
    """A duration-weighted average voiceprint over a voice's longest turns."""
    usable = sorted((t for t in turns if t[1] - t[0] >= _MIN_TURN_FOR_EMBEDDING), key=lambda t: t[0] - t[1])
    if not usable:
        usable = sorted(turns, key=lambda t: t[0] - t[1])[:3]
    total = np.zeros(extractor.dim, dtype=np.float32)
    used = 0.0
    for start, end in usable:
        if used >= _EMBEDDING_SECONDS:
            break
        chunk = samples[int(start * SAMPLE_RATE) : int(end * SAMPLE_RATE)]
        if len(chunk) < SAMPLE_RATE // 4:
            continue
        stream = extractor.create_stream()
        stream.accept_waveform(SAMPLE_RATE, chunk)
        stream.input_finished()
        if not extractor.is_ready(stream):
            continue
        vector = _normalized(extractor.compute(stream))
        if vector is None:
            continue
        total += vector * (end - start)
        used += end - start
    return _normalized(total) if used > 0 else None


def find_voices(
    track: Path, models: SpeakerModels, threshold: float = DEFAULT_CLUSTER_THRESHOLD
) -> list[Voice]:
    """The voices in *track*, in order of first appearance, each with a voiceprint."""
    import sherpa_onnx as so

    samples = load_mono_16k(track)
    if len(samples) < SAMPLE_RATE:
        return []
    turns = find_turns(samples, models, threshold)

    by_speaker: dict[int, Voice] = {}
    for start, end, speaker in turns:
        voice = by_speaker.setdefault(speaker, Voice(index=len(by_speaker)))
        voice.turns.append((start, end))

    extractor = so.SpeakerEmbeddingExtractor(_embedding_config(models))
    voices = sorted(by_speaker.values(), key=lambda v: v.index)
    for voice in voices:
        voice.embedding = voiceprint(samples, voice.turns, extractor)
    return voices
