from __future__ import annotations

from pathlib import Path
from unittest import mock

from ownscribe.config import Config
from ownscribe.pipeline import _do_transcribe_and_summarize, is_too_short
from ownscribe.transcription.models import Segment, TranscriptResult


def _result(seconds: float, words: int) -> TranscriptResult:
    text = " ".join(["word"] * words)
    return TranscriptResult(segments=[Segment(start=0.0, end=seconds, text=text)], duration=seconds)


def test_too_short():
    assert is_too_short(_result(60, 5))
    assert not is_too_short(_result(60, 80))  # short but a real exchange
    assert not is_too_short(_result(600, 5))  # long, even if quiet


def _run(tmp_path, monkeypatch, result, skip=True, bookmarks=None):
    home = tmp_path / "home"
    (home / ".Trash").mkdir(parents=True)
    monkeypatch.setattr(Path, "home", lambda: home)
    out = tmp_path / "2026-12-04 Fri 10.39"
    out.mkdir()
    audio = out / "recording.wav"
    audio.touch()
    transcriber = mock.MagicMock()
    transcriber.transcribe.return_value = result
    with mock.patch("ownscribe.pipeline._create_transcriber", return_value=transcriber):
        _do_transcribe_and_summarize(Config(), audio, out, summarize=False, skip_short=skip, bookmarks=bookmarks)
    return out, home


def test_short_call_goes_to_trash(tmp_path, monkeypatch):
    out, home = _run(tmp_path, monkeypatch, _result(70, 4))
    assert not out.exists()
    assert (home / ".Trash" / out.name / "recording.wav").exists()


def test_kept_when_off_or_bookmarked(tmp_path, monkeypatch):
    out, _ = _run(tmp_path, monkeypatch, _result(70, 4), skip=False)
    assert (out / "Transcript.md").exists()


def test_kept_when_bookmarked(tmp_path, monkeypatch):
    out, _ = _run(tmp_path, monkeypatch, _result(70, 4), bookmarks=[10.0])
    assert out.exists()
