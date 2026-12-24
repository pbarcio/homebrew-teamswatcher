"""Tests for telling speakers apart, remembering voices and naming speakers after a call."""

from __future__ import annotations

import json
import stat
from pathlib import Path
from unittest import mock

import numpy as np
import pytest

from ownscribe.speakers.assign import assign_voices, read_record, unnamed_count, write_record
from ownscribe.speakers.diarize import Voice
from ownscribe.speakers.library import VoiceLibrary
from ownscribe.speakers.rename import clean_name, rename_speakers
from ownscribe.transcription.models import Segment, TranscriptResult


def _unit(seed: int, dim: int = 16) -> np.ndarray:
    v = np.random.default_rng(seed).normal(size=dim).astype(np.float32)
    return v / np.linalg.norm(v)


def _near(v: np.ndarray, seed: int, noise: float = 0.2) -> np.ndarray:
    w = v + noise * _unit(seed + 1000, len(v))
    return w / np.linalg.norm(w)


def _call() -> TranscriptResult:
    return TranscriptResult(
        segments=[
            Segment(text="Morning everyone, let's start with the cutover.", start=0, end=4, speaker="Them"),
            Segment(text="Sure, I have the plan here.", start=4.5, end=7, speaker="Robin"),
            Segment(text="Thanks Robin. Mike, can you cover payroll?", start=8, end=11, speaker="Them"),
            Segment(text="Yes, payroll is ready to go on Friday.", start=11.5, end=14, speaker="Them"),
            Segment(text="Great, and the vendor contract is signed.", start=15, end=18, speaker="Them"),
        ],
        duration=18,
    )


def _voices() -> list[Voice]:
    return [
        Voice(index=0, turns=[(0, 4), (8, 11), (15, 18)], embedding=_unit(1)),
        Voice(index=1, turns=[(11.4, 14.2)], embedding=_unit(2)),
    ]


class TestAssign:
    def test_numbers_voices_in_order(self):
        result = _call()
        infos = assign_voices(result, _voices(), "Them")
        assert [s.speaker for s in result.segments] == ["Speaker 1", "Robin", "Speaker 1", "Speaker 2", "Speaker 1"]
        assert [i.label for i in infos] == ["Speaker 1", "Speaker 2"]
        assert infos[0].seconds == 10 and infos[1].seconds == 2.5
        assert infos[1].samples == [{"start": 11.5, "end": 14, "text": "Yes, payroll is ready to go on Friday."}]
        assert unnamed_count(infos) == 2
        assert infos[0].embedding is None  # not kept unless voices are remembered

    def test_lone_voice_keeps_them_label(self):
        result = _call()
        infos = assign_voices(result, [Voice(index=0, turns=[(0, 18)], embedding=_unit(1))], "Them")
        assert {s.speaker for s in result.segments} == {"Them", "Robin"}
        assert [i.label for i in infos] == ["Them"]

    def test_segment_between_turns_goes_to_nearest_voice(self):
        result = TranscriptResult(segments=[Segment(text="Hm.", start=20, end=21, speaker="Them")])
        voices = [Voice(index=0, turns=[(0, 5)]), Voice(index=1, turns=[(22, 30)])]
        assign_voices(result, voices, "Them")
        assert result.segments[0].speaker == "Them"  # only one voice used: keeps the plain label
        assert assign_voices(_call(), [], "Them") == []

    def test_remembered_voice_is_named(self):
        library = VoiceLibrary(path=Path("/nonexistent/voices.json"))
        library.add("Mike", _near(_unit(2), 5, 0.1))
        library.add("Sarah", _near(_unit(1), 6, 0.1))
        result = _call()
        infos = assign_voices(result, _voices(), "Them", library=library, keep_embeddings=True)
        assert [s.speaker for s in result.segments] == ["Sarah", "Robin", "Sarah", "Mike", "Sarah"]
        assert all(i.named and i.recognized for i in infos)
        assert len(infos[0].embedding) == 16

    def test_weak_match_is_only_a_suggestion(self):
        # A remembered print with similarity exactly 0.42 to voice 2: suggest, don't label.
        u2 = _unit(2)
        other = _unit(99)
        other = other - np.dot(other, u2) * u2
        other /= np.linalg.norm(other)
        library = VoiceLibrary(path=Path("/nonexistent/voices.json"))
        library.add("Mike", 0.42 * u2 + np.sqrt(1 - 0.42**2) * other)
        result = _call()
        infos = assign_voices(result, _voices(), "Them", library=library)
        mike = infos[1]
        assert mike.label == "Speaker 2" and not mike.named
        assert (mike.suggestion, mike.suggestion_source) == ("Mike", "voice")
        assert 0.41 < mike.score < 0.43

    def test_record_round_trip(self, tmp_path):
        infos = assign_voices(_call(), _voices(), "Them")
        write_record(tmp_path, infos, "Robin", "Them")
        record = read_record(tmp_path)
        assert record["me"] == "Robin"
        assert [s["label"] for s in record["speakers"]] == ["Speaker 1", "Speaker 2"]
        assert "embedding" not in record["speakers"][0]


class TestLibrary:
    def test_match_add_forget_and_save(self, tmp_path):
        path = tmp_path / "voices.json"
        library = VoiceLibrary(path)
        assert library.match(_unit(1)) is None
        library.add("Sarah", _unit(1))
        library.add("Mike", _unit(2))
        match = library.match(_near(_unit(1), 3, 0.1))
        assert match.name == "Sarah" and match.confident
        library.save()
        assert stat.S_IMODE(path.stat().st_mode) == 0o600

        again = VoiceLibrary(path)
        assert again.names == ["Mike", "Sarah"]
        assert again.forget("Mike") and not again.forget("Nobody")
        again.save()
        assert VoiceLibrary(path).names == ["Sarah"]

    def test_keeps_a_few_prints_per_person(self, tmp_path):
        library = VoiceLibrary(tmp_path / "v.json")
        for seed in range(20):
            library.add("Sarah", _unit(seed))
        assert len(library.prints("Sarah")) == 12

    def test_unreadable_file_is_empty(self, tmp_path):
        path = tmp_path / "v.json"
        path.write_text("not json")
        assert VoiceLibrary(path).names == []


def _recording(folder: Path, remember: bool = False) -> Path:
    folder.mkdir(parents=True)
    result = _call()
    infos = assign_voices(result, _voices(), "Them", keep_embeddings=remember)
    for info in infos:
        info.seconds *= 10  # a real call's worth of speech, enough to remember a voice
    write_record(folder, infos, "Robin", "Them")
    (folder / "Transcript.md").write_text(
        "# Transcript\n\n\n**Speaker 1** [00:00]\nMorning everyone.\n\n**Robin** [00:04]\nSure.\n\n"
        "**Speaker 2** [00:11]\nYes.\n\n**Speaker 10** [00:30]\nUnrelated.\n"
    )
    (folder / "Summary.md").write_text("# Meeting Summary\n\n- Speaker 2 will run payroll; Speaker 1 chairs.\n")
    (folder / "Notes.md").write_text(
        '---\ntitle: "Cutover"\nspeakers: ["Speaker 1", "Robin", "Speaker 2"]\n---\n\n# Cutover\n\n'
        "- Speaker 2 will run payroll.\n\n## Transcript\n\n**Speaker 1** [00:00]\nMorning everyone.\n"
    )
    return folder


class TestRename:
    def test_renames_everywhere(self, tmp_path):
        folder = _recording(tmp_path / "rec")
        copy = tmp_path / "OneDrive" / "rec.md"
        copy.parent.mkdir()
        copy.write_text((folder / "Notes.md").read_text())

        result = rename_speakers(folder, {"Speaker 1": "Sarah", "Speaker 2": "Mike"}, extra_notes=[copy])
        assert not result.problems
        transcript = (folder / "Transcript.md").read_text()
        assert "**Sarah** [00:00]" in transcript and "**Mike** [00:11]" in transcript
        assert "**Speaker 10** [00:30]" in transcript
        assert "Mike will run payroll; Sarah chairs." in (folder / "Summary.md").read_text()
        for notes in (folder / "Notes.md", copy):
            text = notes.read_text()
            assert 'speakers: ["Sarah", "Robin", "Mike"]' in text
            assert "**Sarah** [00:00]" in text
        record = read_record(folder)
        assert [(s["label"], s["named"]) for s in record["speakers"]] == [("Sarah", True), ("Mike", True)]

    def test_same_name_merges_speakers(self, tmp_path):
        folder = _recording(tmp_path / "rec")
        rename_speakers(folder, {"Speaker 1": "Sarah", "Speaker 2": "Sarah"})
        record = read_record(folder)
        assert [s["label"] for s in record["speakers"]] == ["Sarah"]
        assert record["speakers"][0]["seconds"] == 125
        assert 'speakers: ["Sarah", "Robin"]' in (folder / "Notes.md").read_text()

    def test_remember_saves_voices(self, tmp_path):
        folder = _recording(tmp_path / "rec", remember=True)
        library = VoiceLibrary(tmp_path / "voices.json")
        result = rename_speakers(folder, {"Speaker 1": "Sarah"}, remember=True, library=library)
        assert result.remembered == ["Sarah"]
        assert VoiceLibrary(tmp_path / "voices.json").names == ["Sarah"]

    def test_your_own_label_and_blank_names_are_ignored(self, tmp_path):
        folder = _recording(tmp_path / "rec")
        before = (folder / "Transcript.md").read_text()
        result = rename_speakers(folder, {"Robin": "Someone", "Speaker 1": "  ", "Speaker 2": "Speaker 2"})
        assert result.changed_files == []
        assert (folder / "Transcript.md").read_text() == before

    def test_them_is_only_renamed_as_a_label(self, tmp_path):
        folder = tmp_path / "rec"
        folder.mkdir()
        write_record(folder, [], "Robin", "Them")
        (folder / "Transcript.md").write_text("**Them** [00:00]\nAsk them about the theme.\n")
        (folder / "Summary.md").write_text("Them: we agreed. Send Them the plan.\n")
        rename_speakers(folder, {"Them": "Priya"})
        assert (folder / "Transcript.md").read_text() == "**Priya** [00:00]\nAsk them about the theme.\n"
        assert (folder / "Summary.md").read_text() == "Priya: we agreed. Send Them the plan.\n"

    def test_clean_name(self):
        assert clean_name("  **Sarah**\n [Ops] ") == "Sarah Ops"


class TestSuggestNames:
    def _summarizer(self, reply: str):
        from ownscribe.config import SummarizationConfig
        from ownscribe.summarization.ollama_summarizer import OllamaSummarizer

        summarizer = OllamaSummarizer.__new__(OllamaSummarizer)
        summarizer._config = SummarizationConfig(context_size=8192)
        summarizer._templates = {}
        summarizer.chat = mock.MagicMock(return_value=reply)
        return summarizer

    def test_parses_names_and_drops_nulls(self):
        s = self._summarizer('Sure: {"Speaker 1": "Sarah", "Speaker 2": null, "Speaker 3": "unknown"}')
        assert s.suggest_speaker_names("text", ["Speaker 1", "Speaker 2", "Speaker 3"]) == {"Speaker 1": "Sarah"}

    def test_bad_reply(self):
        assert self._summarizer("I can't tell.").suggest_speaker_names("t", ["Speaker 1"]) == {}
        assert self._summarizer("{oops}").suggest_speaker_names("t", ["Speaker 1"]) == {}


@pytest.mark.real_voices
class TestPipelineSplit:
    def test_split_voices_relabels_and_writes_record(self, tmp_path):
        from ownscribe.config import Config
        from ownscribe.pipeline import _do_transcribe_and_summarize

        out_dir = tmp_path / "2026-10-19 1405"
        out_dir.mkdir()
        for name in ("recording.wav", "recording.me.wav", "recording.them.wav"):
            (out_dir / name).write_bytes(b"x")
        transcriber = mock.MagicMock()
        transcriber.transcribe.side_effect = lambda path: (
            TranscriptResult(segments=[s for s in _call().segments if s.speaker == "Them"], duration=18)
            if path.name.endswith("them.wav")
            else TranscriptResult(segments=[s for s in _call().segments if s.speaker == "Robin"], duration=18)
        )
        config = Config()
        config.output.dir = str(tmp_path)
        config.speakers.me = "Robin"
        config.summarization.enabled = False
        config.export.titles_from_transcript = False

        with (
            mock.patch("ownscribe.pipeline._create_transcriber", return_value=transcriber),
            mock.patch("ownscribe.transcription.channels.drop_quiet_segments", side_effect=lambda segs, path: segs),
            mock.patch("ownscribe.speakers.models.ensure_models", return_value=mock.sentinel.models),
            mock.patch("ownscribe.speakers.diarize.find_voices", return_value=_voices()),
            mock.patch.dict("os.environ", {"OWNSCRIBE_RESULT_FILE": str(tmp_path / "result.json")}),
        ):
            _do_transcribe_and_summarize(config, out_dir / "recording.wav", out_dir, summarize=True)

        final = tmp_path / "2026-10-19 Mon 14.05 – Recording"
        transcript = (final / "Transcript.md").read_text()
        assert "**Speaker 1** [00:00]" in transcript and "**Speaker 2** [00:11]" in transcript
        assert [s["label"] for s in read_record(final)["speakers"]] == ["Speaker 1", "Speaker 2"]
        paths = json.loads((tmp_path / "result.json").read_text())
        assert paths["speakers"] == str(final / "speakers.json")
        assert paths["unnamed_speakers"] == "2"

    def test_failure_leaves_them_label(self):
        from ownscribe.config import Config
        from ownscribe.pipeline import _split_voices

        config = Config()
        result = _call()
        with (
            mock.patch("ownscribe.transcription.channels.split_track_paths") as paths,
            mock.patch("ownscribe.speakers.models.ensure_models", side_effect=OSError("offline")),
        ):
            them = mock.MagicMock()
            them.exists.return_value = True
            paths.return_value = (mock.MagicMock(), them)
            assert _split_voices(config, result, Path("recording.wav")) == []
        assert {s.speaker for s in result.segments} == {"Them", "Robin"}


class TestCli:
    def test_name_and_forget(self, tmp_path, monkeypatch):
        from click.testing import CliRunner

        from ownscribe.cli import cli
        from ownscribe.config import Config

        monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path / "data"))
        folder = _recording(tmp_path / "rec", remember=True)
        config = Config()
        runner = CliRunner()
        with mock.patch("ownscribe.cli.Config.load", return_value=config):
            out = runner.invoke(cli, ["speakers", "name", str(folder), "Speaker 1=Sarah", "--remember", "--json"])
            assert out.exit_code == 0, out.output
            assert json.loads(out.output)["remembered"] == ["Sarah"]
            assert runner.invoke(cli, ["voices", "list"]).output.strip() == "Sarah"
            assert runner.invoke(cli, ["speakers", "name", str(folder), "nonsense"]).exit_code == 2
            assert "Forgot Sarah." in runner.invoke(cli, ["voices", "forget", "Sarah"]).output
            assert "No voices" in runner.invoke(cli, ["voices", "list"]).output


def test_ignore_voice_drops_suggestions_and_undo(tmp_path):
    from ownscribe.speakers.assign import set_ignored
    from ownscribe.speakers.clues import folder_clues

    record = {"version": 1, "me": "Me", "them": "Them", "speakers": [
        {"label": "Speaker 7", "seconds": 30, "samples": [], "named": False,
         "suggestion": "Wendy", "suggestion_source": "conversation", "clues": [{"at": 1}], "clue_count": 1},
        {"label": "Sarah", "seconds": 10, "samples": [], "named": True},
    ]}
    (tmp_path / "speakers.json").write_text(json.dumps(record))
    assert set_ignored(tmp_path, ["Speaker 7", "Sarah"]) == ["Speaker 7"]
    s7 = read_record(tmp_path)["speakers"][0]
    assert s7["ignored"] is True and "suggestion" not in s7 and "clues" not in s7
    (tmp_path / "transcript.md").write_text("**Sarah** [0:01]: hi Wendy\n\n**Speaker 7** [0:03]: hello\n")
    _, verdicts = folder_clues(tmp_path)
    assert verdicts == []
    assert set_ignored(tmp_path, ["Speaker 7"]) == []
    assert set_ignored(tmp_path, ["Speaker 7"], ignored=False) == ["Speaker 7"]
    assert "ignored" not in read_record(tmp_path)["speakers"][0]


def test_naming_an_ignored_voice_clears_it(tmp_path):
    from ownscribe.speakers.assign import set_ignored
    from ownscribe.speakers.rename import rename_speakers

    record = {"version": 1, "me": "Me", "them": "Them",
              "speakers": [{"label": "Speaker 2", "seconds": 5, "samples": [], "named": False}]}
    (tmp_path / "speakers.json").write_text(json.dumps(record))
    set_ignored(tmp_path, ["Speaker 2"])
    rename_speakers(tmp_path, {"Speaker 2": "Wendy"}, remember=False)
    s = read_record(tmp_path)["speakers"][0]
    assert s["label"] == "Wendy" and s["named"] and "ignored" not in s



def _at(similarity: float, target: np.ndarray, seed: int) -> np.ndarray:
    other = _unit(seed)
    other = other - np.dot(other, target) * target
    other /= np.linalg.norm(other)
    return (similarity * target + np.sqrt(1 - similarity**2) * other).astype(np.float32)


def test_invited_people_need_less(tmp_path):
    voice = _unit(2)
    library = VoiceLibrary(tmp_path / "v.json")
    library.add("Mike Ross", _at(0.45, voice, 50))
    assert not library.match(voice).confident  # 0.45 < 0.5: only a suggestion
    invited = library.invited(["Ross, Mike", "dana@example.com"])
    assert invited == {"Mike Ross"}
    assert library.match(voice, invited=invited).confident


def test_invitee_names_in_other_forms(tmp_path):
    library = VoiceLibrary(tmp_path / "v.json")
    for name in ("Robin Hale", "Dana", "Wendy Walters"):
        library.add(name, _unit(len(name)))
    assert library.invited(["robin.hale@acme.test", "Dana Lee", "Walters, Wendy (Tela)"]) == {
        "Robin Hale", "Dana", "Wendy Walters"}


def test_clear_lead_wins_over_a_close_second(tmp_path):
    voice = _unit(3)
    library = VoiceLibrary(tmp_path / "v.json")
    library.add("Sarah", _at(0.66, voice, 60))
    library.add("Sam", _at(0.63, voice, 61))
    assert library.match(voice).name == "Sarah" and library.match(voice).confident


def test_report_suggests_a_threshold(tmp_path):
    library = VoiceLibrary(tmp_path / "v.json")
    for person in range(3):
        base = _unit(100 + person)
        for k in range(3):
            library.add(f"P{person}", _near(base, 200 + 10 * person + k, 0.5))
    report = library.report()
    assert report["same"]["median"] > report["other"]["median"]
    assert 0.3 <= report["suggested_threshold"] <= 0.6


def test_short_voices_are_not_remembered(tmp_path):
    from ownscribe.speakers.rename import rename_speakers

    record = {"version": 1, "me": "Me", "them": "Them", "speakers": [
        {"label": "Speaker 1", "seconds": 6, "samples": [], "named": False, "embedding": _unit(1).tolist()},
        {"label": "Speaker 2", "seconds": 60, "samples": [], "named": False, "embedding": _unit(2).tolist()},
    ]}
    (tmp_path / "speakers.json").write_text(json.dumps(record))
    library = VoiceLibrary(tmp_path / "v.json")
    rename_speakers(tmp_path, {"Speaker 1": "Ann", "Speaker 2": "Bob"}, remember=True, library=library)
    assert library.names == ["Bob"]


def test_rematch_suggests_in_earlier_recordings(tmp_path):
    from ownscribe.speakers.assign import rematch_folders

    voice = _unit(7)
    folder = tmp_path / "m1"
    folder.mkdir()
    (folder / "speakers.json").write_text(json.dumps({"version": 1, "me": "Me", "them": "Them", "speakers": [
        {"label": "Speaker 1", "seconds": 40, "samples": [], "named": False, "embedding": voice.tolist()},
        {"label": "Speaker 2", "seconds": 40, "samples": [], "named": False, "ignored": True,
         "embedding": voice.tolist()},
    ]}))
    library = VoiceLibrary(tmp_path / "v.json")
    library.add("Wendy", _at(0.6, voice, 70))
    found = rematch_folders([folder], library)
    assert [(f["speaker"], f["name"]) for f in found] == [("Speaker 1", "Wendy")]
    s1 = read_record(folder)["speakers"][0]
    assert s1["suggestion"] == "Wendy" and s1["suggestion_source"] == "voice" and not s1["named"]
    assert rematch_folders([folder], library) == []  # already suggested


def _random_prints(count, seed=3):
    rng = np.random.default_rng(seed)
    out = []
    for _ in range(count):
        v = rng.normal(size=64).astype(np.float32)
        out.append(v / np.linalg.norm(v))
    return out


def _named(folder, **speakers):
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text("# Transcript\n\n**Speaker 1** [00:01]\nHi.\n")
    (folder / "speakers.json").write_text(json.dumps({"version": 1, "me": "Me", "them": "Them", "speakers": [
        {"label": label.replace("_", " "), "seconds": 60, "embedding": v.tolist(), **extra}
        for label, (v, extra) in speakers.items()]}))
    return folder


def test_correcting_a_name_takes_the_voice_with_it(tmp_path):
    (a, b) = _random_prints(2)
    folder = _named(tmp_path / "m", Speaker_1=(a, {}), Speaker_2=(b, {}))
    library = VoiceLibrary(tmp_path / "v.json")
    rename_speakers(folder, {"Speaker 1": "Sam", "Speaker 2": "Dana"}, remember=True, library=library)
    rename_speakers(folder, {"Sam": "Sam Fox"}, remember=True, library=library)
    assert library.names == ["Dana", "Sam Fox"]
    assert [len(library.prints(n)) for n in library.names] == [1, 1]  # not saved twice


def test_a_guess_is_not_learned_from_until_confirmed(tmp_path):
    (a, b) = _random_prints(2)
    folder = _named(tmp_path / "m", Speaker_1=(a, {}), Dana=(b, {"named": True, "recognized": True}))
    library = VoiceLibrary(tmp_path / "v.json")
    rename_speakers(folder, {"Speaker 1": "Sam"}, remember=True, library=library)
    assert library.names == ["Sam"]


def test_earlier_corrections_put_the_library_right(tmp_path):
    (a, b, c) = _random_prints(3)
    one = _named(tmp_path / "one", Sam_Fox=(a, {"named": True}), Dana=(b, {"named": True}))
    library = VoiceLibrary(tmp_path / "v.json")
    prints = {"Sam": [a, c], "Sam Fox": [a], "Dana": [b, b], "Old": [b]}
    library._people = {n: {"name": n, "prints": [[round(float(x), 6) for x in v] for v in vs]}
                       for n, vs in prints.items()}
    assert library.follow_names([one]) > 0
    # c comes from a recording that's gone: it stays where it was.
    assert {n: len(library.prints(n)) for n in library.names} == {"Sam": 1, "Sam Fox": 1, "Dana": 1}
    assert np.dot(library.prints("Sam")[0], c) > 0.999
    assert library.follow_names([one]) == 0


def test_one_person_under_two_names_is_still_recognized(tmp_path):
    (a, other) = _random_prints(2)
    library = VoiceLibrary(tmp_path / "v.json")
    near = a + 0.02 * other
    library._people = {"Sam": {"name": "Sam", "prints": [a.tolist()]},
                       "Sam Fox": {"name": "Sam Fox", "prints": [(near / np.linalg.norm(near)).tolist()]}}
    apart = other - np.dot(other, a) * a
    heard = 0.56 * a + (1 - 0.56**2) ** 0.5 * apart / np.linalg.norm(apart)
    assert library.match(heard).confident


def test_a_line_named_during_the_call_names_that_voice(tmp_path):
    from ownscribe.speakers.assign import named_voices

    a, b = _random_prints(2)
    voices = [Voice(0, [(0.0, 5.0), (20.0, 40.0)], a), Voice(1, [(5.0, 20.0)], b)]
    named = named_voices(voices, [{"from": 7.0, "to": 12.0, "name": "Dana"}, {"from": 90, "to": 95, "name": "Nobody"},
                                  {"bad": 1}])
    assert named == {1: "Dana"}
    result = TranscriptResult(segments=[Segment("Hello there.", 1.0, 4.0, speaker="Them"),
                                        Segment("Good morning.", 7.0, 12.0, speaker="Them")])
    library = VoiceLibrary(tmp_path / "v.json")
    library.add("Robin", b)  # a remembered match that's wrong
    library.add("Dana", a)
    infos = assign_voices(result, voices, "Them", library=library, named=named)
    assert [s.speaker for s in result.segments] == ["Speaker 1", "Dana"]
    assert infos[1].named and not infos[1].recognized
