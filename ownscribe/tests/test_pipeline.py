"""Tests for pipeline orchestration."""

from __future__ import annotations

import contextlib
import json
import logging
from unittest import mock

import pytest

from ownscribe.config import Config
from ownscribe.transcription.models import Segment, TranscriptResult


class TestCreateRecorder:
    def test_coreaudio_when_available(self):
        from ownscribe.pipeline import _create_recorder

        config = Config()
        config.audio.backend = "coreaudio"
        config.audio.device = ""

        with mock.patch("ownscribe.audio.coreaudio.CoreAudioRecorder") as mock_cls:
            mock_cls.return_value.is_available.return_value = True
            recorder = _create_recorder(config)
            assert recorder == mock_cls.return_value

    def test_fallback_to_sounddevice(self):
        from ownscribe.pipeline import _create_recorder

        config = Config()
        config.audio.backend = "coreaudio"
        config.audio.device = ""

        with (
            mock.patch("ownscribe.audio.coreaudio.CoreAudioRecorder") as mock_ca,
            mock.patch("ownscribe.audio.sounddevice_recorder.SoundDeviceRecorder") as mock_sd,
        ):
            mock_ca.return_value.is_available.return_value = False
            recorder = _create_recorder(config)
            assert recorder == mock_sd.return_value

    def test_sounddevice_when_device_set(self):
        from ownscribe.pipeline import _create_recorder

        config = Config()
        config.audio.backend = "coreaudio"
        config.audio.device = "USB Mic"

        with mock.patch("ownscribe.audio.sounddevice_recorder.SoundDeviceRecorder") as mock_sd:
            recorder = _create_recorder(config)
            assert recorder == mock_sd.return_value

    def test_silence_timeout_passed_to_coreaudio(self):
        from ownscribe.pipeline import _create_recorder

        config = Config()
        config.audio.backend = "coreaudio"
        config.audio.device = ""
        config.audio.silence_timeout = 120

        with mock.patch("ownscribe.audio.coreaudio.CoreAudioRecorder") as mock_cls:
            mock_cls.return_value.is_available.return_value = True
            _create_recorder(config)
            mock_cls.assert_called_once_with(
                mic=True, mic_device="", capture_mode="all", silence_timeout=120, apps=[], split_tracks=True
            )

    def test_capture_mode_passed_to_coreaudio(self):
        from ownscribe.pipeline import _create_recorder

        config = Config()
        config.audio.backend = "coreaudio"
        config.audio.device = ""
        config.audio.capture_mode = "picker"

        with mock.patch("ownscribe.audio.coreaudio.CoreAudioRecorder") as mock_cls:
            mock_cls.return_value.is_available.return_value = True
            _create_recorder(config)
            mock_cls.assert_called_once_with(
                mic=True, mic_device="", capture_mode="picker", silence_timeout=300, apps=[], split_tracks=True
            )

    def test_apps_and_split_tracks_passed_to_coreaudio(self):
        from ownscribe.pipeline import _create_recorder

        config = Config()
        config.audio.apps = ["com.microsoft.teams"]
        config.speakers.mode = "none"

        with mock.patch("ownscribe.audio.coreaudio.CoreAudioRecorder") as mock_cls:
            mock_cls.return_value.is_available.return_value = True
            _create_recorder(config)
            kwargs = mock_cls.call_args.kwargs
            assert kwargs["apps"] == ["com.microsoft.teams"]
            assert kwargs["split_tracks"] is False

    def test_silence_timeout_passed_to_sounddevice(self):
        from ownscribe.pipeline import _create_recorder

        config = Config()
        config.audio.backend = "sounddevice"
        config.audio.device = "USB Mic"
        config.audio.silence_timeout = 60

        with mock.patch("ownscribe.audio.sounddevice_recorder.SoundDeviceRecorder") as mock_sd:
            _create_recorder(config)
            mock_sd.assert_called_once_with(device="USB Mic", silence_timeout=60)


class TestUnsupportedAudioSettings:
    """Flags the sounddevice backend cannot honour must warn, not be ignored."""

    @staticmethod
    def _create(config, capsys):
        from ownscribe.pipeline import _create_recorder

        with mock.patch("ownscribe.audio.sounddevice_recorder.SoundDeviceRecorder"):
            _create_recorder(config)
        return capsys.readouterr().err

    def test_mic_device_warns(self, capsys):
        config = Config()
        config.audio.backend = "sounddevice"
        config.audio.device = "USB Mic"
        config.audio.mic_device = "MacBook Pro Microphone"

        assert "--mic-device" in self._create(config, capsys)

    def test_no_mic_warns(self, capsys):
        config = Config()
        config.audio.backend = "sounddevice"
        config.audio.device = "USB Mic"
        config.audio.mic = False

        assert "--no-mic" in self._create(config, capsys)

    def test_capture_mode_warns(self, capsys):
        config = Config()
        config.audio.backend = "sounddevice"
        config.audio.device = "USB Mic"
        config.audio.capture_mode = "picker"

        assert "capture_mode" in self._create(config, capsys)

    def test_defaults_do_not_warn(self, capsys):
        config = Config()
        config.audio.backend = "sounddevice"
        config.audio.device = "USB Mic"

        assert self._create(config, capsys) == ""

    def test_coreaudio_backend_honours_the_flags(self):
        from ownscribe.pipeline import _create_recorder

        config = Config()
        config.audio.backend = "coreaudio"
        config.audio.device = ""
        config.audio.mic_device = "USB Mic"

        with mock.patch("ownscribe.audio.coreaudio.CoreAudioRecorder") as mock_cls:
            mock_cls.return_value.is_available.return_value = True
            _create_recorder(config)

        assert mock_cls.call_args.kwargs["mic_device"] == "USB Mic"


class TestFormatOutput:
    def test_markdown_format(self, sample_transcript):
        from ownscribe.pipeline import _format_output

        config = Config()
        config.output.format = "markdown"

        transcript_str, summary_str = _format_output(config, sample_transcript)
        assert "# Transcript" in transcript_str
        assert summary_str is None

    def test_markdown_with_summary(self, sample_transcript):
        from ownscribe.pipeline import _format_output

        config = Config()
        config.output.format = "markdown"

        transcript_str, summary_str = _format_output(config, sample_transcript, "A great meeting.")
        assert "# Transcript" in transcript_str
        assert "# Meeting Summary" in summary_str
        assert "A great meeting." in summary_str

    def test_json_format(self, sample_transcript):
        from ownscribe.pipeline import _format_output

        config = Config()
        config.output.format = "json"

        transcript_str, _summary_str = _format_output(config, sample_transcript)
        parsed = json.loads(transcript_str)
        assert "segments" in parsed

    def test_json_summary_is_json(self, sample_transcript):
        from ownscribe.pipeline import _format_output

        config = Config()
        config.output.format = "json"

        _transcript_str, summary_str = _format_output(config, sample_transcript, "## Summary\nA great meeting.")

        # The summary used to be written to summary.json as raw markdown.
        assert json.loads(summary_str)["summary"] == "## Summary\nA great meeting."

    def test_json_summary_written_to_disk_parses(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "json"
        config.summarization.enabled = True
        audio_path = tmp_path / "recording.wav"
        audio_path.touch()

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = TranscriptResult(
            segments=[Segment(text="Hello world.", start=0.0, end=1.5)],
            language="en",
            duration=1.5,
        )

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.return_value = "## Summary\nGood meeting."
        mock_summarizer.generate_title.return_value = ""

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=True)

        written = json.loads((tmp_path / "Summary.json").read_text())
        assert written["summary"] == "## Summary\nGood meeting."


class TestSlugify:
    def test_basic(self):
        from ownscribe.pipeline import _slugify

        assert _slugify("Q3 Budget Planning Review") == "q3-budget-planning-review"

    def test_strips_special_chars(self):
        from ownscribe.pipeline import _slugify

        assert _slugify("Hello, World! @#$") == "hello-world"

    def test_truncates_to_max_length(self):
        from ownscribe.pipeline import _slugify

        result = _slugify("a " * 100, max_length=10)
        assert len(result) <= 10

    def test_empty_input(self):
        from ownscribe.pipeline import _slugify

        assert _slugify("") == ""

    def test_colons_removed(self):
        from ownscribe.pipeline import _slugify

        assert _slugify("Meeting: Budget Review") == "meeting-budget-review"


class TestGenerateTitleSlug:
    def test_returns_slug(self):
        from ownscribe.pipeline import _generate_title_slug

        mock_summarizer = mock.MagicMock()
        mock_summarizer.generate_title.return_value = "Budget Review"

        assert _generate_title_slug("summary text", mock_summarizer) == "budget-review"

    def test_returns_empty_on_empty_slug(self):
        from ownscribe.pipeline import _generate_title_slug

        mock_summarizer = mock.MagicMock()
        mock_summarizer.generate_title.return_value = "!!!"  # slugifies to empty

        assert _generate_title_slug("summary", mock_summarizer) == ""

    def test_returns_empty_on_llm_failure(self):
        from ownscribe.pipeline import _generate_title_slug

        mock_summarizer = mock.MagicMock()
        mock_summarizer.generate_title.side_effect = Exception("LLM down")

        assert _generate_title_slug("summary", mock_summarizer) == ""


class TestRenameOutputDir:
    def test_renames_when_target_does_not_exist(self, tmp_path):
        from ownscribe.pipeline import _rename_output_dir

        source = tmp_path / "2026-01-01_1200"
        source.mkdir()
        (source / "Transcript.md").write_text("hi")

        result = _rename_output_dir(source, "budget-review")

        expected = tmp_path / "2026-01-01_1200_budget-review"
        assert result == expected
        assert expected.exists()
        assert not source.exists()

    def test_skips_cleanly_when_target_exists_with_content(self, tmp_path, caplog):
        from pathlib import Path

        from ownscribe.pipeline import _rename_output_dir

        source = tmp_path / "2026-01-01_1200"
        source.mkdir()
        (source / "Transcript.md").write_text("hi")

        target = tmp_path / "2026-01-01_1200_budget-review"
        target.mkdir()
        (target / "unrelated.txt").write_text("already here")

        with mock.patch.object(Path, "rename") as mock_rename, caplog.at_level(logging.DEBUG):
            result = _rename_output_dir(source, "budget-review")

        mock_rename.assert_not_called()
        assert not [record for record in caplog.records if record.levelno >= logging.WARNING]
        assert result == source
        assert source.exists()
        assert (target / "unrelated.txt").read_text() == "already here"

    def test_renames_when_target_exists_but_is_empty(self, tmp_path):
        from ownscribe.pipeline import _rename_output_dir

        source = tmp_path / "2026-01-01_1200"
        source.mkdir()
        (source / "Transcript.md").write_text("hi")

        target = tmp_path / "2026-01-01_1200_budget-review"
        target.mkdir()

        result = _rename_output_dir(source, "budget-review")

        assert result == target
        assert (target / "Transcript.md").read_text() == "hi"

    def test_returns_original_on_unexpected_os_error(self, tmp_path, caplog):
        from pathlib import Path

        from ownscribe.pipeline import _rename_output_dir

        source = tmp_path / "2026-01-01_1200"
        source.mkdir()

        with (
            mock.patch.object(Path, "rename", side_effect=OSError("cross-device link")),
            caplog.at_level(logging.DEBUG),
        ):
            result = _rename_output_dir(source, "budget-review")

        assert result == source
        assert source.exists()
        warnings = [record for record in caplog.records if record.levelno == logging.WARNING]
        assert len(warnings) == 1
        assert "cross-device link" in warnings[0].getMessage()
        # exc_info would print a traceback to stderr, which reads like a crash.
        assert warnings[0].exc_info is None

    def test_returns_original_when_target_is_a_file(self, tmp_path, caplog):
        from ownscribe.pipeline import _rename_output_dir

        source = tmp_path / "2026-01-01_1200"
        source.mkdir()
        (source / "Transcript.md").write_text("hi")

        target = tmp_path / "2026-01-01_1200_budget-review"
        target.write_text("not a directory")

        with caplog.at_level(logging.DEBUG):
            result = _rename_output_dir(source, "budget-review")

        assert result == source
        assert (source / "Transcript.md").read_text() == "hi"
        assert target.read_text() == "not a directory"
        assert [record for record in caplog.records if record.levelno == logging.WARNING]


class TestDoTranscribeAndSummarize:
    """Test _do_transcribe_and_summarize with mocked transcriber/summarizer."""

    def _make_transcript(self) -> TranscriptResult:
        return TranscriptResult(
            segments=[Segment(text="Hello world.", start=0.0, end=1.5)],
            language="en",
            duration=1.5,
        )

    def test_summarizer_receives_speaker_labels(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        config.summarization.enabled = True
        audio_path = tmp_path / "recording.wav"
        audio_path.touch()

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = TranscriptResult(
            segments=[
                Segment(text="Let's start.", start=0.0, end=1.0, speaker="SPEAKER_00"),
                Segment(text="I'll take the deploy.", start=1.0, end=2.5, speaker="SPEAKER_01"),
            ],
            language="en",
            duration=2.5,
        )

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.return_value = "## Summary\nGood meeting."

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=True)

        summarized = mock_summarizer.summarize.call_args[0][0]
        assert summarized == "SPEAKER_00: Let's start.\nSPEAKER_01: I'll take the deploy."

    def test_transcribe_only(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        audio_path = tmp_path / "recording.wav"
        audio_path.touch()

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        with mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=False)

        assert (tmp_path / "Transcript.md").exists()
        assert not (tmp_path / "Summary.md").exists()

    def test_transcribe_and_summarize(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        config.summarization.enabled = True
        audio_path = tmp_path / "recording.wav"
        audio_path.touch()

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.return_value = "## Summary\nGood meeting."

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=True)

        assert (tmp_path / "Transcript.md").exists()
        assert (tmp_path / "Summary.md").exists()
        assert "Summary" in (tmp_path / "Summary.md").read_text()

    def test_summarizer_unavailable_skips_gracefully(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        config.summarization.enabled = True
        audio_path = tmp_path / "recording.wav"
        audio_path.touch()

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = False

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
        ):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=True)

        assert (tmp_path / "Transcript.md").exists()
        assert not (tmp_path / "Summary.md").exists()

    def test_json_output_format(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "json"
        audio_path = tmp_path / "recording.wav"
        audio_path.touch()

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        with mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=False)

        assert (tmp_path / "Transcript.json").exists()
        assert not (tmp_path / "Transcript.md").exists()

    def test_keep_recording_false_deletes_wav(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        config.output.keep_recording = False
        audio_path = tmp_path / "recording.wav"
        audio_path.write_bytes(b"fake audio data")

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        with mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=False)

        assert (tmp_path / "Transcript.md").exists()
        assert not audio_path.exists()

    def test_keep_recording_true_keeps_wav(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        config.output.keep_recording = True
        audio_path = tmp_path / "recording.wav"
        audio_path.write_bytes(b"fake audio data")

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        with mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=False)

        assert (tmp_path / "Transcript.md").exists()
        assert audio_path.exists()

    def test_summarization_failure_preserves_transcript(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        config.summarization.enabled = True
        audio_path = tmp_path / "recording.wav"
        audio_path.touch()

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.side_effect = Exception("GPU OOM")

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=True)

        assert (tmp_path / "Transcript.md").exists()
        assert "Hello world." in (tmp_path / "Transcript.md").read_text()
        assert not (tmp_path / "Summary.md").exists()

    def test_separate_audio_dir_renamed_alongside_out_dir(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        config.summarization.enabled = True
        config.output.dir = str(tmp_path / "notes")
        config.output.audio_dir = str(tmp_path / "audio-cache")

        out_dir = tmp_path / "notes" / "2026-01-01_1200"
        out_dir.mkdir(parents=True)
        audio_dir = tmp_path / "audio-cache" / "2026-01-01_1200"
        audio_dir.mkdir(parents=True)
        audio_path = audio_dir / "recording.wav"
        audio_path.write_bytes(b"fake audio data")

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.return_value = "## Summary\nGood meeting."
        mock_summarizer.generate_title.return_value = "Budget Review"

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            _do_transcribe_and_summarize(config, audio_path, out_dir, summarize=True)

        renamed_out_dir = out_dir.parent / "2026-01-01 Thu 12.00 – Budget Review"
        renamed_audio_dir = audio_dir.parent / "2026-01-01 Thu 12.00 – Budget Review"
        assert (renamed_out_dir / "Transcript.md").exists()
        assert (renamed_out_dir / "Summary.md").exists()
        assert (renamed_audio_dir / "recording.wav").exists()
        assert not out_dir.exists()
        assert not audio_dir.exists()

    def test_keep_recording_false_deletes_from_separate_audio_dir(self, tmp_path):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        config.output.keep_recording = False
        config.output.dir = str(tmp_path / "notes")
        config.output.audio_dir = str(tmp_path / "audio-cache")

        out_dir = tmp_path / "notes" / "2026-01-01_1200"
        out_dir.mkdir(parents=True)
        audio_dir = tmp_path / "audio-cache" / "2026-01-01_1200"
        audio_dir.mkdir(parents=True)
        audio_path = audio_dir / "recording.wav"
        audio_path.write_bytes(b"fake audio data")

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        with mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber):
            _do_transcribe_and_summarize(config, audio_path, out_dir, summarize=False)

        assert (out_dir / "Transcript.md").exists()
        assert not audio_path.exists()
        assert not audio_dir.exists()

    def test_colocated_audio_follows_rename_despite_separate_audio_dir(self, tmp_path):
        """Resuming a directory that holds its own recording (made before
        audio_dir was configured) must follow out_dir's rename, not try to
        rename the audio's directory a second time."""
        from ownscribe.pipeline import _do_transcribe_and_summarize

        config = Config()
        config.output.format = "markdown"
        config.output.keep_recording = False
        config.summarization.enabled = True
        config.output.dir = str(tmp_path / "notes")
        config.output.audio_dir = str(tmp_path / "audio-cache")

        out_dir = tmp_path / "notes" / "2026-01-01_1200"
        out_dir.mkdir(parents=True)
        audio_path = out_dir / "recording.wav"
        audio_path.write_bytes(b"fake audio data")

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = self._make_transcript()

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.return_value = "## Summary\nGood meeting."
        mock_summarizer.generate_title.return_value = "Budget Review"

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            _do_transcribe_and_summarize(config, audio_path, out_dir, summarize=True)

        renamed_out_dir = out_dir.parent / "2026-01-01 Thu 12.00 – Budget Review"
        assert (renamed_out_dir / "Transcript.md").exists()
        assert (renamed_out_dir / "Summary.md").exists()
        assert not (renamed_out_dir / "recording.wav").exists()
        assert not out_dir.exists()


class TestRunWarmup:
    def test_run_warmup_calls_prepare_models(self):
        from ownscribe.pipeline import run_warmup

        config = Config()
        config.transcription.language = "en"

        mock_transcriber = mock.MagicMock()

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            run_warmup(config)

        mock_transcriber.prepare_models.assert_called_once_with(language="en")

    def test_run_warmup_enables_prepare_step_in_progress(self):
        from ownscribe.pipeline import run_warmup

        config = Config()
        mock_transcriber = mock.MagicMock()
        fake_progress = mock.MagicMock()

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.pipeline.PipelineProgress") as mock_progress_cls,
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            mock_progress_cls.return_value.__enter__.return_value = fake_progress
            run_warmup(config)

        _, kwargs = mock_progress_cls.call_args
        assert kwargs["include_prepare"] is True
        assert kwargs["transcribe"] is False
        assert kwargs["download_summarizer"] is True

    def test_run_warmup_downloads_summarizer_with_progress(self):
        from ownscribe.pipeline import run_warmup

        config = Config()
        config.summarization.enabled = True
        config.summarization.backend = "local"
        config.summarization.model = "phi-4-mini"

        mock_transcriber = mock.MagicMock()

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model") as mock_ensure,
        ):
            run_warmup(config)

        mock_ensure.assert_called_once()
        _, kwargs = mock_ensure.call_args
        assert kwargs.get("on_progress") is not None

    def test_run_warmup_skips_summarizer_download_when_not_local(self):
        from ownscribe.pipeline import run_warmup

        config = Config()
        config.summarization.enabled = True
        config.summarization.backend = "ollama"

        mock_transcriber = mock.MagicMock()

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model") as mock_ensure,
        ):
            run_warmup(config)

        mock_ensure.assert_not_called()


class TestRunPipelineAudioLocation:
    """Test that run_pipeline records into the configured audio_dir."""

    def _make_recorder_mock(self):
        recorder = mock.MagicMock()
        recorder.is_recording = False  # skip the recording loop immediately
        recorder.is_muted = False
        recorder.silence_timed_out = False
        recorder.silence_warning = False

        def _start(path):
            # Must exceed _WAV_HEADER_SIZE (44 bytes) or run_pipeline treats it as empty.
            path.write_bytes(b"fake audio data, definitely more than 44 bytes")

        recorder.start.side_effect = _start
        return recorder

    def test_audio_recorded_into_separate_audio_dir(self, tmp_path):
        from ownscribe.pipeline import run_pipeline

        config = Config()
        config.output.dir = str(tmp_path / "notes")
        config.output.audio_dir = str(tmp_path / "audio-cache")

        mock_recorder = self._make_recorder_mock()

        with (
            mock.patch("ownscribe.pipeline._create_recorder", return_value=mock_recorder),
            mock.patch("ownscribe.pipeline._do_transcribe_and_summarize") as mock_ts,
        ):
            run_pipeline(config)

        # The recorder was pointed at a file under audio_dir, not dir.
        audio_path = mock_recorder.start.call_args[0][0]
        assert audio_path.is_relative_to(tmp_path / "audio-cache")
        assert not audio_path.is_relative_to(tmp_path / "notes")
        assert audio_path.exists()

        # Downstream processing still receives the audio dir's out_dir counterpart.
        called_audio_path, called_out_dir = mock_ts.call_args[0][1], mock_ts.call_args[0][2]
        assert called_audio_path == audio_path
        assert called_out_dir.is_relative_to(tmp_path / "notes")
        assert called_out_dir.name == audio_path.parent.name

    def test_no_audio_captured_hints_at_no_mic(self, tmp_path, capsys):
        from ownscribe.pipeline import run_pipeline

        config = Config()
        config.output.dir = str(tmp_path / "notes")

        recorder = self._make_recorder_mock()
        recorder.start.side_effect = lambda path: path.write_bytes(b"")

        with (
            mock.patch("ownscribe.pipeline._create_recorder", return_value=recorder),
            contextlib.suppress(SystemExit),
        ):
            run_pipeline(config)

        assert "--no-mic" in capsys.readouterr().err

    def test_no_audio_captured_without_mic_omits_hint(self, tmp_path, capsys):
        from ownscribe.pipeline import run_pipeline

        config = Config()
        config.output.dir = str(tmp_path / "notes")
        config.audio.mic = False

        recorder = self._make_recorder_mock()
        recorder.start.side_effect = lambda path: path.write_bytes(b"")

        with (
            mock.patch("ownscribe.pipeline._create_recorder", return_value=recorder),
            contextlib.suppress(SystemExit),
        ):
            run_pipeline(config)

        assert "--no-mic" not in capsys.readouterr().err

    def test_audio_recorded_into_dir_when_audio_dir_unset(self, tmp_path):
        from ownscribe.pipeline import run_pipeline

        config = Config()
        config.output.dir = str(tmp_path / "notes")
        config.output.audio_dir = ""

        mock_recorder = self._make_recorder_mock()

        with (
            mock.patch("ownscribe.pipeline._create_recorder", return_value=mock_recorder),
            mock.patch("ownscribe.pipeline._do_transcribe_and_summarize"),
        ):
            run_pipeline(config)

        audio_path = mock_recorder.start.call_args[0][0]
        assert audio_path.is_relative_to(tmp_path / "notes")
        # notes/2026/2026-10 October/<recording>/recording.wav
        month = audio_path.parent.parent
        assert month.parent.parent == tmp_path / "notes"
        assert month.name.startswith(month.parent.name + "-")


class TestRunTranscribeColocation:
    """Test that run_transcribe saves output alongside the input file."""

    def test_transcript_saved_next_to_audio(self, tmp_path):
        from ownscribe.pipeline import run_transcribe

        audio_dir = tmp_path / "meetings" / "2026-01-01_1200"
        audio_dir.mkdir(parents=True)
        audio_path = audio_dir / "recording.wav"
        audio_path.touch()

        config = Config()
        config.output.format = "markdown"

        mock_transcriber = mock.MagicMock()
        mock_transcriber.transcribe.return_value = TranscriptResult(
            segments=[Segment(text="Test.", start=0.0, end=1.0)],
            language="en",
            duration=1.0,
        )

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=mock_transcriber),
            mock.patch("ownscribe.pipeline._check_audio_silence"),
        ):
            run_transcribe(config, str(audio_path))

        assert (audio_dir / "Transcript.md").exists()


class TestRunSummarizeTranscriptText:
    """run_summarize must normalise the saved transcript, not paste the file in."""

    @staticmethod
    def _summarize(config, tx_path):
        from ownscribe.pipeline import run_summarize

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.return_value = "## Summary\nGood meeting."
        mock_summarizer.generate_title.return_value = ""

        with (
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            run_summarize(config, str(tx_path))

        return mock_summarizer.summarize.call_args[0][0]

    def test_markdown_timestamps_are_stripped(self, tmp_path):
        from ownscribe.output.markdown import format_transcript

        tx_path = tmp_path / "Transcript.md"
        tx_path.write_text(
            format_transcript(
                TranscriptResult(
                    segments=[
                        Segment(text="Let's start.", start=0.0, end=1.0, speaker="SPEAKER_00"),
                        Segment(text="Agreed.", start=1.0, end=2.0, speaker="SPEAKER_01"),
                    ],
                    language="en",
                    duration=2.0,
                )
            )
        )

        summarized = self._summarize(Config(), tx_path)

        assert summarized == "SPEAKER_00: Let's start.\nSPEAKER_01: Agreed."
        assert "[00:00]" not in summarized
        assert "# Transcript" not in summarized

    def test_json_transcript_is_not_handed_to_the_llm_raw(self, tmp_path):
        from ownscribe.output.json_output import format_transcript_json
        from ownscribe.transcription.models import Word

        tx_path = tmp_path / "Transcript.json"
        tx_path.write_text(
            format_transcript_json(
                TranscriptResult(
                    segments=[
                        Segment(
                            text="Budget is approved.",
                            start=0.0,
                            end=2.0,
                            speaker="SPEAKER_00",
                            words=[Word(text="Budget", start=0.0, end=0.4, score=0.98)],
                        )
                    ],
                    language="en",
                    duration=2.0,
                )
            )
        )

        summarized = self._summarize(Config(), tx_path)

        assert summarized == "SPEAKER_00: Budget is approved."
        assert "score" not in summarized
        assert "segments" not in summarized

    def test_plain_text_file_is_passed_through(self, tmp_path):
        tx_path = tmp_path / "notes.txt"
        tx_path.write_text("Just some notes I typed myself.")

        assert self._summarize(Config(), tx_path) == "Just some notes I typed myself."


class TestRunSummarizeColocation:
    """Test that run_summarize saves output alongside the input file."""

    def test_summary_saved_next_to_transcript(self, tmp_path):
        from ownscribe.pipeline import run_summarize

        tx_dir = tmp_path / "meetings" / "2026-01-01_1200"
        tx_dir.mkdir(parents=True)
        tx_path = tx_dir / "Transcript.md"
        tx_path.write_text("# Transcript\nHello world.")

        config = Config()
        config.summarization.enabled = True
        config.output.dir = str(tmp_path / "meetings")

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.return_value = "## Summary\nGood meeting."
        mock_summarizer.generate_title.return_value = "test-title"

        with (
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            run_summarize(config, str(tx_path))

        renamed_dir = tx_dir.parent / "2026-01-01 Thu 12.00 – test-title"
        assert (renamed_dir / "Summary.md").exists()

    def test_renames_matching_audio_dir_inside_output_tree(self, tmp_path):
        from ownscribe.pipeline import run_summarize

        tx_dir = tmp_path / "notes" / "2026-01-01_1200"
        tx_dir.mkdir(parents=True)
        tx_path = tx_dir / "Transcript.md"
        tx_path.write_text("# Transcript\nHello world.")

        audio_dir = tmp_path / "audio-cache" / "2026-01-01_1200"
        audio_dir.mkdir(parents=True)
        (audio_dir / "recording.wav").write_bytes(b"fake audio data")

        config = Config()
        config.summarization.enabled = True
        config.output.dir = str(tmp_path / "notes")
        config.output.audio_dir = str(tmp_path / "audio-cache")

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.return_value = "## Summary\nGood meeting."
        mock_summarizer.generate_title.return_value = "test-title"

        with (
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            run_summarize(config, str(tx_path))

        renamed_audio_dir = audio_dir.parent / "2026-01-01 Thu 12.00 – test-title"
        assert (renamed_audio_dir / "recording.wav").exists()
        assert not audio_dir.exists()
        assert (tmp_path / "notes" / "2026-01-01 Thu 12.00 – test-title" / "Summary.md").exists()

    def test_leaves_audio_dir_alone_for_transcript_outside_output_tree(self, tmp_path):
        """A same-named directory under audio_dir must not be renamed when the
        summarized transcript does not belong to the output tree."""
        from ownscribe.pipeline import run_summarize

        tx_dir = tmp_path / "elsewhere" / "2026-01-01_1200"
        tx_dir.mkdir(parents=True)
        tx_path = tx_dir / "Transcript.md"
        tx_path.write_text("# Transcript\nHello world.")

        unrelated_audio_dir = tmp_path / "audio-cache" / "2026-01-01_1200"
        unrelated_audio_dir.mkdir(parents=True)

        config = Config()
        config.summarization.enabled = True
        config.output.dir = str(tmp_path / "notes")
        config.output.audio_dir = str(tmp_path / "audio-cache")

        mock_summarizer = mock.MagicMock()
        mock_summarizer.is_available.return_value = True
        mock_summarizer.summarize.return_value = "## Summary\nGood meeting."
        mock_summarizer.generate_title.return_value = "test-title"

        with (
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=mock_summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            run_summarize(config, str(tx_path))

        # Folders outside the output tree are never renamed.
        assert (tx_dir / "Summary.md").exists()
        assert unrelated_audio_dir.exists()
        assert sorted(p.name for p in unrelated_audio_dir.parent.iterdir()) == ["2026-01-01_1200"]


class TestResume:
    """Test run_resume artifact detection and dispatch."""

    def test_nothing_to_resume(self, tmp_path):
        from ownscribe.pipeline import run_resume

        (tmp_path / "Transcript.md").write_text("hello")
        (tmp_path / "Summary.md").write_text("summary")

        config = Config()
        run_resume(config, str(tmp_path))
        # Should exit cleanly without error

    def test_error_no_audio_no_transcript(self, tmp_path):
        from ownscribe.pipeline import run_resume

        config = Config()
        with mock.patch("sys.exit", side_effect=SystemExit(1)), contextlib.suppress(SystemExit):
            run_resume(config, str(tmp_path))

    def test_resumes_summarize_only(self, tmp_path):
        from ownscribe.pipeline import run_resume

        (tmp_path / "Transcript.md").write_text("# Transcript\nHello.")

        config = Config()
        config.summarization.enabled = True

        with mock.patch("ownscribe.pipeline.run_summarize") as mock_sum:
            run_resume(config, str(tmp_path))
            mock_sum.assert_called_once_with(config, str(tmp_path / "Transcript.md"))

    def test_resumes_transcribe_and_summarize(self, tmp_path):
        from ownscribe.pipeline import run_resume

        audio_path = tmp_path / "recording.wav"
        audio_path.touch()

        config = Config()

        with mock.patch("ownscribe.pipeline._do_transcribe_and_summarize") as mock_ts:
            run_resume(config, str(tmp_path))
            mock_ts.assert_called_once_with(config, audio_path, tmp_path)

    def test_finds_non_wav_audio(self, tmp_path):
        from ownscribe.pipeline import run_resume

        audio_path = tmp_path / "meeting.mp3"
        audio_path.touch()

        config = Config()

        with mock.patch("ownscribe.pipeline._do_transcribe_and_summarize") as mock_ts:
            run_resume(config, str(tmp_path))
            mock_ts.assert_called_once_with(config, audio_path, tmp_path)

    def test_finds_audio_in_separate_audio_dir(self, tmp_path):
        from ownscribe.pipeline import run_resume

        text_dir = tmp_path / "notes" / "2026-01-01_1200"
        text_dir.mkdir(parents=True)
        audio_dir = tmp_path / "audio-cache" / "2026-01-01_1200"
        audio_dir.mkdir(parents=True)
        audio_path = audio_dir / "recording.wav"
        audio_path.touch()

        config = Config()
        config.output.dir = str(tmp_path / "notes")
        config.output.audio_dir = str(tmp_path / "audio-cache")

        with mock.patch("ownscribe.pipeline._do_transcribe_and_summarize") as mock_ts:
            run_resume(config, str(text_dir))
            mock_ts.assert_called_once_with(config, audio_path, text_dir)

    def test_finds_json_transcript(self, tmp_path):
        from ownscribe.pipeline import run_resume

        (tmp_path / "Transcript.json").write_text('{"segments": []}')

        config = Config()

        with mock.patch("ownscribe.pipeline.run_summarize") as mock_sum:
            run_resume(config, str(tmp_path))
            mock_sum.assert_called_once_with(config, str(tmp_path / "Transcript.json"))


class TestForkFeaturesEndToEnd:
    """Me-vs-them labels, one folder per recording and the launcher result file."""

    def test_split_tracks_folder_notes_and_result_file(self, tmp_path, monkeypatch):
        import json

        import numpy as np
        import soundfile as sf

        from ownscribe.pipeline import _do_transcribe_and_summarize

        out_dir = tmp_path / "out" / "2026-10-19 1405"
        out_dir.mkdir(parents=True)
        audio_path = out_dir / "recording.wav"
        loud = (0.3 * np.sin(np.arange(24000 * 6) / 24000 * 2 * np.pi * 440)).astype(np.float32)
        for name in ("recording.wav", "recording.me.wav", "recording.them.wav"):
            sf.write(out_dir / name, loud, 24000)

        def fake_transcribe(path):
            if path.name == "recording.me.wav":
                return TranscriptResult(segments=[Segment(text="I'll send the spec.", start=3.0, end=4.0)])
            if path.name == "recording.them.wav":
                return TranscriptResult(segments=[Segment(text="Who sends the spec?", start=1.0, end=2.0)])
            raise AssertionError(f"merged file should not be transcribed: {path}")

        transcriber = mock.MagicMock()
        transcriber.transcribe.side_effect = fake_transcribe
        summarizer = mock.MagicMock()
        summarizer.is_available.return_value = True
        summarizer.summarize.return_value = "## Summary\nSpec handoff."
        summarizer.generate_title.return_value = "Spec handoff"

        config = Config()
        config.output.dir = str(tmp_path / "out")
        config.output.keep_recording = True
        config.speakers.me = "Pierce"
        result_file = tmp_path / "result.json"
        monkeypatch.setenv("OWNSCRIBE_RESULT_FILE", str(result_file))
        monkeypatch.setenv("OWNSCRIBE_SOURCE_APP", "Microsoft Teams")

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=summarizer),
            mock.patch("ownscribe.summarization.llama_cpp_summarizer._ensure_model"),
        ):
            _do_transcribe_and_summarize(config, audio_path, out_dir, summarize=True)

        assert summarizer.summarize.call_args[0][0] == "Them: Who sends the spec?\nPierce: I'll send the spec."

        # Everything for the recording is in one readable folder; nothing else in the output dir.
        final_dir = tmp_path / "out" / "2026-10-19 Mon 14.05 – Spec handoff"
        assert [p.name for p in (tmp_path / "out").iterdir()] == [final_dir.name]
        assert sorted(p.name for p in final_dir.iterdir()) == [
            "Notes.md",
            "Summary.md",
            "Transcript.md",
            "meeting.json",
            "recording.me.wav",
            "recording.them.wav",
            "recording.wav",
        ]

        paths = json.loads(result_file.read_text())
        assert paths["output_dir"] == str(final_dir)
        assert paths["summary"] == str(final_dir / "Summary.md")
        assert paths["transcript"] == str(final_dir / "Transcript.md")
        assert paths["notes"] == str(final_dir / "Notes.md")
        assert "**Pierce** [00:03]" in (final_dir / "Transcript.md").read_text()

        notes = (final_dir / "Notes.md").read_text()
        assert 'source: "Microsoft Teams"' in notes
        assert 'speakers: ["Them", "Pierce"]' in notes
        assert "# Spec handoff" in notes

    def test_optional_copy_of_notes(self, tmp_path, monkeypatch):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        out_dir = tmp_path / "out" / "2026-10-19 1405"
        out_dir.mkdir(parents=True)
        (out_dir / "recording.wav").touch()
        transcriber = mock.MagicMock()
        transcriber.transcribe.return_value = TranscriptResult(segments=[Segment(text="Hi.", start=0, end=1)])
        config = Config()
        config.output.dir = str(tmp_path / "out")
        config.speakers.mode = "none"
        config.summarization.enabled = False
        config.export.copy_to = str(tmp_path / "copies")
        monkeypatch.setenv("OWNSCRIBE_SOURCE_APP", "Zoom")
        with mock.patch("ownscribe.pipeline._create_transcriber", return_value=transcriber):
            _do_transcribe_and_summarize(config, out_dir / "recording.wav", out_dir, summarize=True)
        assert (tmp_path / "out" / "2026-10-19 Mon 14.05 – Zoom call" / "Notes.md").exists()
        assert (tmp_path / "copies" / "2026-10-19 Mon 14.05 – Zoom call.md").exists()

    def test_transcribe_only_leaves_folder_alone(self, tmp_path, monkeypatch):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        monkeypatch.delenv("OWNSCRIBE_RESULT_FILE", raising=False)
        audio_path = tmp_path / "recording.wav"
        audio_path.touch()
        transcriber = mock.MagicMock()
        transcriber.transcribe.return_value = TranscriptResult(segments=[Segment(text="Hi.", start=0, end=1)])
        config = Config()
        config.summarization.enabled = False
        with mock.patch("ownscribe.pipeline._create_transcriber", return_value=transcriber):
            _do_transcribe_and_summarize(config, audio_path, tmp_path, summarize=False)
        assert transcriber.transcribe.call_args[0][0] == audio_path
        assert sorted(p.name for p in tmp_path.iterdir()) == ["Transcript.md", "recording.wav"]

    def test_folders_outside_output_dir_are_not_renamed(self, tmp_path, monkeypatch):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        elsewhere = tmp_path / "Desktop" / "2026-10-19 1405"
        elsewhere.mkdir(parents=True)
        (elsewhere / "recording.wav").touch()
        transcriber = mock.MagicMock()
        transcriber.transcribe.return_value = TranscriptResult(segments=[Segment(text="Hi.", start=0, end=1)])
        config = Config()
        config.output.dir = str(tmp_path / "ownscribe")
        config.speakers.mode = "none"
        config.summarization.enabled = False
        with mock.patch("ownscribe.pipeline._create_transcriber", return_value=transcriber):
            _do_transcribe_and_summarize(config, elsewhere / "recording.wav", elsewhere, summarize=True)
        assert elsewhere.exists()
        assert (elsewhere / "Notes.md").exists()


class TestRuntimeOptions:
    def test_options_file_overrides_config(self, tmp_path, monkeypatch):
        from ownscribe.pipeline import _apply_runtime_options

        options = tmp_path / "options.json"
        options.write_text('{"summarize": true, "keep_recording": true}')
        monkeypatch.setenv("OWNSCRIBE_OPTIONS_FILE", str(options))
        config = Config()
        config.summarization.enabled = False
        config.output.keep_recording = False

        _apply_runtime_options(config)

        assert config.summarization.enabled is True
        assert config.output.keep_recording is True

    def test_missing_or_bad_file_changes_nothing(self, tmp_path, monkeypatch):
        from ownscribe.pipeline import _apply_runtime_options

        config = Config()
        config.summarization.enabled = False
        monkeypatch.setenv("OWNSCRIBE_OPTIONS_FILE", str(tmp_path / "missing.json"))
        _apply_runtime_options(config)
        (tmp_path / "bad.json").write_text('{"summarize": "yes"')
        monkeypatch.setenv("OWNSCRIBE_OPTIONS_FILE", str(tmp_path / "bad.json"))
        _apply_runtime_options(config)
        (tmp_path / "wrong.json").write_text('{"summarize": "yes", "keep_recording": 1}')
        monkeypatch.setenv("OWNSCRIBE_OPTIONS_FILE", str(tmp_path / "wrong.json"))
        _apply_runtime_options(config)
        assert config.summarization.enabled is False
        assert config.output.keep_recording is True

    def test_no_env_var(self, monkeypatch):
        from ownscribe.pipeline import _apply_runtime_options

        monkeypatch.delenv("OWNSCRIBE_OPTIONS_FILE", raising=False)
        config = Config()
        _apply_runtime_options(config)
        assert config.summarization.enabled is True


class TestNotesWithoutSummary:
    def test_titled_after_the_app_and_recording_deleted(self, tmp_path, monkeypatch):
        import json

        from ownscribe.pipeline import _do_transcribe_and_summarize

        out_dir = tmp_path / "2026-10-19 1405"
        out_dir.mkdir()
        audio_path = out_dir / "recording.wav"
        for name in ("recording.wav", "recording.me.wav", "recording.them.wav"):
            (out_dir / name).write_bytes(b"x")
        transcriber = mock.MagicMock()
        transcriber.transcribe.return_value = TranscriptResult(segments=[Segment(text="Hi.", start=0, end=1)])

        config = Config()
        config.output.dir = str(tmp_path)
        config.speakers.mode = "none"
        config.summarization.enabled = False
        config.output.keep_recording = False
        monkeypatch.setenv("OWNSCRIBE_SOURCE_APP", "Zoom")
        monkeypatch.setenv("OWNSCRIBE_RESULT_FILE", str(tmp_path / "result.json"))

        with mock.patch("ownscribe.pipeline._create_transcriber", return_value=transcriber):
            _do_transcribe_and_summarize(config, audio_path, out_dir, summarize=True)

        paths = json.loads((tmp_path / "result.json").read_text())
        final_dir = tmp_path / "2026-10-19 Mon 14.05 – Zoom call"
        assert "summary" not in paths
        assert paths["notes"] == str(final_dir / "Notes.md")
        assert "# Zoom call" in (final_dir / "Notes.md").read_text()
        assert sorted(p.name for p in final_dir.iterdir()) == ["Notes.md", "Transcript.md"]


class TestNoSpeech:
    def test_empty_transcript_skips_summary_and_export(self, tmp_path, monkeypatch, capsys):
        import json

        import numpy as np
        import soundfile as sf

        from ownscribe.pipeline import _do_transcribe_and_summarize

        out_dir = tmp_path / "2026-10-19 1405"
        out_dir.mkdir()
        audio_path = out_dir / "recording.wav"
        noise = (0.001 * np.random.default_rng(0).standard_normal(24000 * 5)).astype(np.float32)
        sf.write(out_dir / "recording.wav", noise, 24000)
        sf.write(out_dir / "recording.me.wav", noise, 24000)
        sf.write(out_dir / "recording.them.wav", np.zeros(24000 * 5, dtype=np.float32), 24000)

        transcriber = mock.MagicMock()
        transcriber.transcribe.return_value = TranscriptResult(segments=[], language="en", duration=5.0)
        summarizer = mock.MagicMock()

        config = Config()
        config.output.dir = str(tmp_path)
        config.output.keep_recording = False
        config.summarization.enabled = True
        monkeypatch.setenv("OWNSCRIBE_RESULT_FILE", str(tmp_path / "result.json"))

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=summarizer),
        ):
            _do_transcribe_and_summarize(config, audio_path, out_dir, summarize=True)

        summarizer.summarize.assert_not_called()
        final_dir = tmp_path / "2026-10-19 Mon 14.05 – Recording"
        assert sorted(p.name for p in final_dir.iterdir()) == ["Transcript.md"]
        paths = json.loads((tmp_path / "result.json").read_text())
        assert paths["speech"] == "none"
        assert paths["system_audio"] == "silent"
        assert "summary" not in paths
        err = capsys.readouterr().err
        assert "no speech was detected" in err
        assert "system-audio track is completely silent" in err


class TestTitleFromTranscript:
    def test_clean_title(self):
        from ownscribe.pipeline import _clean_title

        assert _clean_title('"Payroll cutover plan."') == "Payroll cutover plan"
        assert _clean_title("Title: Vendor renewal\nBecause they discussed...") == "Vendor renewal"
        assert _clean_title("") == ""
        assert _clean_title("x" * 200) == ""

    @pytest.mark.real_titles
    def test_used_when_no_window_title_and_no_summary(self, tmp_path, monkeypatch):
        from ownscribe.pipeline import _do_transcribe_and_summarize

        out_dir = tmp_path / "2026-10-19 1405"
        out_dir.mkdir()
        (out_dir / "recording.wav").write_bytes(b"x")
        transcriber = mock.MagicMock()
        transcriber.transcribe.return_value = TranscriptResult(
            segments=[Segment(text="Let's go over the payroll cutover.", start=0, end=1)]
        )
        summarizer = mock.MagicMock()
        summarizer.generate_title_from_transcript.return_value = '"Payroll cutover."'

        config = Config()
        config.output.dir = str(tmp_path)
        config.speakers.mode = "none"
        config.summarization.enabled = False
        config.summarization.backend = "ollama"  # nothing to download

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=transcriber),
            mock.patch("ownscribe.pipeline.create_summarizer", return_value=summarizer),
        ):
            _do_transcribe_and_summarize(config, out_dir / "recording.wav", out_dir, summarize=True)

        assert (tmp_path / "2026-10-19 Mon 14.05 – Payroll cutover" / "Notes.md").exists()
        summarizer.close.assert_called()

    @pytest.mark.real_titles
    def test_skipped_when_model_not_downloaded_or_turned_off(self):
        from ownscribe.pipeline import _title_from_transcript

        result = TranscriptResult(segments=[Segment(text="Hi.", start=0, end=1)])
        config = Config()
        with (
            mock.patch("ownscribe.summarization.model_is_cached", return_value=False),
            mock.patch("ownscribe.pipeline.create_summarizer") as create,
        ):
            assert _title_from_transcript(config, result) == ""
        create.assert_not_called()

        config.export.titles_from_transcript = False
        with mock.patch("ownscribe.pipeline.create_summarizer") as create:
            assert _title_from_transcript(config, result) == ""
        create.assert_not_called()
