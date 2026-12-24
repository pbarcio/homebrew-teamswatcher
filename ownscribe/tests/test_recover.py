"""Recordings that were cut off: the mark in the folder, putting the audio back together, finishing."""
from __future__ import annotations

import json
import os
import struct
import time
from pathlib import Path
from unittest import mock

import numpy as np
import pytest
import soundfile as sf
from click.testing import CliRunner

from ownscribe import pipeline, unfinished
from ownscribe.audio.rescue import parts_of, rescue, still_recording
from ownscribe.cli import cli
from ownscribe.config import Config
from ownscribe.transcription.models import Segment, TranscriptResult

FOLDER = "2026/2026-12 December/2026-12-22 Tue 08.00"


def _tone(seconds: float, rate: int, level: float = 0.3) -> np.ndarray:
    return (level * np.sin(np.arange(int(seconds * rate)) * 0.05)).astype("float32")


def _cut_off_wav(path: Path, samples: np.ndarray, rate: int, channels: int) -> None:
    """A float WAV as the audio helper leaves it when it's killed: a 4 KB header without any lengths."""
    fmt = struct.pack("<HHIIHH", 3, channels, rate, rate * channels * 4, channels * 4, 32)
    head = b"RIFF" + struct.pack("<I", 0) + b"WAVE" + b"fmt " + struct.pack("<I", len(fmt)) + fmt
    filler = 4096 - len(head) - 8 - 8
    head += b"FLLR" + struct.pack("<I", filler) + bytes(filler) + b"data" + struct.pack("<I", 0)
    assert len(head) == 4096
    path.write_bytes(head + samples.tobytes())


def _old(*paths: Path) -> None:
    for path in paths:
        os.utime(path, (time.time() - 600,) * 2)


def test_rescue_joins_what_the_helper_left(tmp_path):
    audio = tmp_path / "recording.wav"
    system, mic = parts_of(audio)
    stereo = np.repeat(_tone(2, 48000)[:, None], 2, axis=1)
    _cut_off_wav(system, stereo, 48000, 2)
    _cut_off_wav(mic, _tone(3, 44100), 44100, 1)
    audio.write_bytes(b"RIFF half-written")
    assert still_recording(audio)  # written to just now
    _old(system, mic, audio)
    assert not still_recording(audio)
    assert rescue(audio)
    joined, rate = sf.read(audio)
    assert rate == 24000 and joined.ndim == 1
    assert 2.9 < len(joined) / rate < 3.1
    assert np.abs(joined[: rate]).max() > 0.4  # both, added up
    assert np.abs(joined[int(2.2 * rate):]).max() < 0.35  # just the microphone
    me, them = tmp_path / "recording.me.wav", tmp_path / "recording.them.wav"
    assert 2.9 < sf.info(me).duration < 3.1 and 1.9 < sf.info(them).duration < 2.1
    assert not system.exists() and not mic.exists()
    assert not list(tmp_path.glob(".*"))


def test_rescue_keeps_the_parts_when_it_fails(tmp_path):
    audio = tmp_path / "recording.wav"
    system, _ = parts_of(audio)
    system.write_bytes(b"x" * 20000)
    with pytest.raises(RuntimeError):
        rescue(audio)
    assert system.exists() and not audio.exists()
    system.unlink()
    assert not rescue(audio)  # nothing there at all
    sf.write(audio, _tone(1, 24000), 24000)
    before = audio.read_bytes()
    assert rescue(audio) and audio.read_bytes() == before


def test_a_mark_is_held_while_it_is_worked_on(tmp_path):
    mine = unfinished.start(tmp_path, kind="call")
    assert unfinished.in_use(tmp_path)
    assert unfinished.claim(tmp_path) is None
    mine.update(options={"title": "Règles"})
    mine.release()
    assert not unfinished.in_use(tmp_path)
    again = unfinished.claim(tmp_path)
    assert again.facts == {"tries": 0, "kind": "call", "options": {"title": "Règles"}}
    again.finish()
    assert not (tmp_path / unfinished.MARK_FILE).exists()
    assert unfinished.claim(tmp_path) is None


@pytest.fixture
def config(tmp_path):
    config = Config()
    config.output.dir = str(tmp_path / "out")
    config.output.audio_dir = ""
    config.summarization.enabled = False
    config.export.titles_from_transcript = False
    config.speakers.mode = "off"
    return config


def _cut_off(config, name: str = FOLDER, audio: bool = True, **facts) -> Path:
    folder = Path(config.output.dir) / name
    folder.mkdir(parents=True)
    if audio:
        sf.write(folder / "recording.wav", _tone(1, 24000), 24000)
    unfinished.start(folder, **facts).release()
    return folder


def _transcriber(text: str = "We agreed to send the runbook on Friday, everyone, and that is the plan. " * 5):
    fake = mock.MagicMock()
    fake.transcribe.return_value = TranscriptResult(
        segments=[Segment(text=text, start=0.0, end=60.0, speaker="Me")], language="en", duration=60.0)
    return mock.patch("ownscribe.pipeline._create_transcriber", return_value=fake)


def test_recover_finishes_with_name_bookmarks_and_notes(config):
    folder = _cut_off(config, started=1000.0, kind="call", summarize=False, keep_recording=True, options={
        "title": "Vendor sync", "bookmarks": [1010.0], "notes": [{"at": 1020.0, "text": "ask about price"}],
        "attendees": ["Dana Lee"], "keep_recording": True})
    with _transcriber(), mock.patch.object(pipeline, "_do_transcribe_and_summarize",
                                           wraps=pipeline._do_transcribe_and_summarize) as work:
        rows = pipeline.run_recover(config)
    done = folder.with_name(folder.name + " – Vendor sync")
    assert rows == [{"folder": str(done), "status": "finished"}]
    marks = work.call_args.kwargs["bookmarks"]
    assert [float(m) for m in marks] == [10.0, 20.0] and marks[1].note == "ask about price"
    assert (done / "Transcript.md").exists() and (done / "recording.wav").exists()
    assert json.loads((done / "meeting.json").read_text())["attendees"] == ["Dana Lee"]
    assert not (done / unfinished.MARK_FILE).exists()
    assert pipeline.run_recover(config) == []


def test_recover_tries_a_few_times_only(config):
    folder = _cut_off(config)
    with mock.patch.object(pipeline, "_do_transcribe_and_summarize", side_effect=SystemExit(1)):
        for _ in range(unfinished.MAX_TRIES):
            assert pipeline.run_recover(config) == [{"folder": str(folder), "status": "failed", "error": "1"}]
        assert pipeline.run_recover(config)[0]["status"] == "gave_up"
    assert (folder / "recording.wav").exists()
    with _transcriber():  # by hand it still works
        pipeline.run_resume(config, str(folder))
    assert not list(Path(config.output.dir).rglob(unfinished.MARK_FILE))


def test_a_stopped_recover_is_not_a_try(config):
    folder = _cut_off(config)
    with mock.patch.object(pipeline, "_do_transcribe_and_summarize", side_effect=KeyboardInterrupt), \
            pytest.raises(KeyboardInterrupt):
        pipeline.run_recover(config)
    assert json.loads((folder / unfinished.MARK_FILE).read_text())["tries"] == 0
    assert not unfinished.in_use(folder)


def test_recover_leaves_others_alone(config):
    busy = _cut_off(config)
    held = unfinished.claim(busy)
    running = _cut_off(config, FOLDER.replace("08.00", "09.00"), audio=False)
    parts_of(running / "recording.wav")[0].write_bytes(b"x" * 20000)  # the helper is still writing
    written = _cut_off(config, FOLDER.replace("08.00", "10.00"))
    (written / "Notes.md").write_text("# Mine, corrected by hand\n")
    empty = _cut_off(config, FOLDER.replace("08.00", "11.00"), audio=False)
    with mock.patch.object(pipeline, "_do_transcribe_and_summarize") as work:
        assert pipeline.run_recover(config) == [{"folder": str(empty), "status": "empty"}]
    work.assert_not_called()
    held.release()
    assert (busy / unfinished.MARK_FILE).exists() and (running / unfinished.MARK_FILE).exists()
    assert not (written / unfinished.MARK_FILE).exists()
    assert not empty.exists()


def test_recover_command_prints_json(config):
    folder = _cut_off(config)
    with mock.patch("ownscribe.cli.Config.load", return_value=config), _transcriber():
        result = CliRunner().invoke(cli, ["recover", "--json"])
    assert result.exit_code == 0, result.output
    rows = json.loads(result.stdout)["recordings"]
    assert rows[0]["status"] == "finished" and rows[0]["folder"].startswith(str(folder))


class _Recorder:
    """Records nothing; what happens during the call is up to the test."""

    is_muted = silence_timed_out = False
    silence_warning = True

    def __init__(self, during=lambda: None):
        self.is_recording, self._during = True, during

    def start(self, path):
        sf.write(path, _tone(1, 24000), 24000)

    def stop(self):
        self.is_recording = False
        self._during()


def test_a_failed_call_stays_marked_with_its_name(config, tmp_path, monkeypatch):
    options = tmp_path / "options.json"
    options.write_text(json.dumps({"title": "Budget", "summarize": False}))
    monkeypatch.setenv("OWNSCRIBE_OPTIONS_FILE", str(options))
    monkeypatch.setenv("OWNSCRIBE_SOURCE_APP", "Microsoft Teams")
    monkeypatch.setenv("OWNSCRIBE_WATCH_PID", "999999999")  # the app that started it is gone: stop by itself
    with mock.patch.object(pipeline, "_create_recorder", return_value=_Recorder()), \
            mock.patch.object(pipeline, "_do_transcribe_and_summarize", side_effect=RuntimeError("no model")), \
            pytest.raises(RuntimeError):
        pipeline.run_pipeline(config)
    (folder,) = unfinished.find(Path(config.output.dir))
    facts = json.loads((folder / unfinished.MARK_FILE).read_text())
    assert facts["options"]["title"] == "Budget" and facts["source"] == "Microsoft Teams"
    monkeypatch.delenv("OWNSCRIBE_OPTIONS_FILE")
    with _transcriber():
        (row,) = pipeline.run_recover(config)
    assert row["status"] == "finished" and row["folder"].endswith("– Budget")


def test_a_finished_or_empty_call_leaves_no_mark(config, monkeypatch):
    monkeypatch.setenv("OWNSCRIBE_WATCH_PID", "999999999")
    with mock.patch.object(pipeline, "_create_recorder", return_value=_Recorder()), _transcriber():
        pipeline.run_pipeline(config)
    out = Path(config.output.dir)
    assert len(list(out.rglob("Transcript.md"))) == 1 and unfinished.find(out) == []
    nothing = _Recorder()
    nothing.start = lambda path: path.write_bytes(b"")
    with mock.patch.object(pipeline, "_create_recorder", return_value=nothing), pytest.raises(SystemExit):
        pipeline.run_pipeline(config)
    assert unfinished.find(out) == [] and len([f for f in out.glob("*/*/*") if f.is_dir()]) == 1


def test_a_quiet_start_is_not_a_silent_recording(tmp_path):
    path = tmp_path / "recording.wav"
    sf.write(path, np.concatenate([np.zeros(24000 * 12, "float32"), _tone(1, 24000)]), 24000, subtype="FLOAT")
    pipeline._check_audio_silence(path)
    sf.write(path, np.zeros(24000 * 12, "float32"), 24000, subtype="FLOAT")
    with pytest.raises(SystemExit):
        pipeline._check_audio_silence(path)


def test_a_helper_that_was_killed(config, monkeypatch):
    """After a real call its files are joined here; one that never started is no call at all."""
    monkeypatch.setenv("OWNSCRIBE_WATCH_PID", "999999999")

    def start(path):
        _cut_off_wav(parts_of(path)[1], _tone(3, 44100), 44100, 1)

    killed = _Recorder()
    killed.start = start
    out = Path(config.output.dir)
    with mock.patch.object(pipeline, "_create_recorder", return_value=killed), pytest.raises(SystemExit):
        pipeline.run_pipeline(config)
    assert not [f for f in out.glob("*/*/*") if f.is_dir()]
    monkeypatch.setattr(pipeline, "_STARTED_SECONDS", 0)
    with mock.patch.object(pipeline, "_create_recorder", return_value=killed), _transcriber():
        pipeline.run_pipeline(config)
    (audio,) = out.rglob("recording.wav")
    assert 2.9 < sf.info(audio).duration < 3.1 and (audio.parent / "Transcript.md").exists()


def test_a_helper_with_much_to_say_does_not_block(tmp_path):
    from ownscribe.audio.coreaudio import CoreAudioRecorder

    helper = tmp_path / "helper"
    helper.write_text("#!/bin/sh\nfor i in $(seq 1 20000); do echo 'Write error: disk full' >&2; done\n"
                      "echo '[SILENCE_WARNING] quiet' >&2\ntouch \"$3\"\n")
    helper.chmod(0o755)
    recorder = CoreAudioRecorder()
    recorder._binary = helper
    recorder.start(tmp_path / "recording.wav")
    end = time.time() + 10
    while recorder.is_recording and time.time() < end:
        time.sleep(0.02)
    assert not recorder.is_recording and (tmp_path / "recording.wav").exists()
    recorder.stop()
    assert recorder.silence_warning


def test_a_call_before_the_model_is_there_waits_for_it(config, tmp_path, monkeypatch):
    """Recorded while setup downloads: kept, not tried (so never given up on), written up afterwards."""
    monkeypatch.setenv("OWNSCRIBE_WATCH_PID", "999999999")
    monkeypatch.setenv("OWNSCRIBE_RESULT_FILE", str(tmp_path / "result.json"))
    config.transcription.backend = "mlx"
    monkeypatch.setattr("ownscribe.transcription.mlx_transcriber.model_ready", lambda model: False)
    with mock.patch.object(pipeline, "_create_recorder", return_value=_Recorder()), _transcriber() as create:
        pipeline.run_pipeline(config)
        (folder,) = unfinished.find(Path(config.output.dir))
        assert json.loads((tmp_path / "result.json").read_text()) == {"waiting": "models", "output_dir": str(folder)}
        for _ in range(unfinished.MAX_TRIES + 2):
            assert pipeline.run_recover(config) == [{"folder": str(folder), "status": "waiting"}]
        create.assert_not_called()
        monkeypatch.setattr("ownscribe.transcription.mlx_transcriber.model_ready", lambda model: True)
        assert pipeline.run_recover(config)[0]["status"] == "finished"
    assert unfinished.find(Path(config.output.dir)) == []


def test_a_model_counts_once_its_whole(tmp_path, monkeypatch):
    from ownscribe.transcription.mlx_transcriber import model_ready

    have = set()
    monkeypatch.setattr("huggingface_hub.try_to_load_from_cache",
                        lambda repo, name: f"/cache/{name}" if name in have else None)
    assert not model_ready("large-v3-turbo")
    have.add("config.json")
    assert not model_ready("large-v3-turbo")
    have.add("weights.safetensors")
    assert model_ready("large-v3-turbo")
    assert model_ready(str(tmp_path))  # a folder of your own
