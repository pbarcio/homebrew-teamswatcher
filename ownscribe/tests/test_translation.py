from __future__ import annotations

import json

import pytest

from ownscribe.config import Config
from ownscribe.output.markdown import format_transcript, parse_transcript
from ownscribe.summarization.base import Summarizer
from ownscribe.transcription.models import Segment, TranscriptResult


def _result() -> TranscriptResult:
    return TranscriptResult(
        segments=[
            Segment(text="Good morning.", start=0.0, end=2.0, speaker="Pierce", language="en"),
            Segment(text="Hola, ¿qué tal?", start=2.0, end=4.0, speaker="Speaker 1", language="es"),
            Segment(text="Vamos a mover la fecha.", start=4.0, end=6.0, speaker="Speaker 1", language="es"),
        ],
        language="en",
        duration=6.0,
    )


class FakeTranslator(Summarizer):
    def __init__(self, reply=None):
        self.reply = reply
        self.prompts = []
        self.closed = False

    def chat(self, system_prompt, user_prompt, json_mode=False, json_schema=None):
        self.prompts.append(user_prompt)
        if self.reply is not None:
            return self.reply
        count = json_schema["properties"]["translations"]["maxItems"]
        return json.dumps({"translations": [f"EN {i}" for i in range(count)]})

    def is_available(self):
        return True

    def _complete(self, system_prompt, user_prompt):
        return ""

    def generate_title(self, summary):
        return ""

    def close(self):
        self.closed = True


def test_markdown_shows_and_reads_back_translations():
    result = _result()
    result.segments[1].translation = "Hi, how are you?"
    text = format_transcript(result)
    assert "Hola, ¿qué tal?\n> ↳ Hi, how are you?" in text
    back = parse_transcript(text)
    assert back.segments[1].translation == "Hi, how are you?"
    assert back.segments[2].translation is None
    assert "Hi, how are you?" in back.speaker_text and "Hola" not in back.speaker_text


def test_translate_lines_handles_bad_replies():
    good = FakeTranslator()
    assert good.translate_lines(["uno", "dos"], "English") == ["EN 0", "EN 1"]
    wrong_count = FakeTranslator(reply=json.dumps({"translations": ["only one"]}))
    assert wrong_count.translate_lines(["uno", "dos"]) == [None, None]
    garbage = FakeTranslator(reply="no json here")
    assert garbage.translate_lines(["uno"]) == [None]


@pytest.mark.real_translation
def test_pipeline_translates_only_other_languages(monkeypatch):
    from ownscribe import pipeline

    fake = FakeTranslator()
    monkeypatch.setattr(pipeline, "create_summarizer", lambda config: fake)
    monkeypatch.setattr("ownscribe.summarization.model_is_cached", lambda model: True)
    result = _result()
    assert pipeline._translate_segments(Config(), result) == 2
    assert [s.translation for s in result.segments] == [None, "EN 0", "EN 1"]
    assert fake.closed


@pytest.mark.real_translation
def test_pipeline_skips_translation_when_off_or_model_missing(monkeypatch):
    from ownscribe import pipeline

    monkeypatch.setattr(pipeline, "create_summarizer", lambda config: FakeTranslator())
    off = Config()
    off.transcription.translate_to = ""
    assert pipeline._translate_segments(off, _result()) == 0
    monkeypatch.setattr("ownscribe.summarization.model_is_cached", lambda model: False)
    assert pipeline._translate_segments(Config(), _result()) == 0


def test_guess_language_from_words():
    from ownscribe.transcription.textlang import guess_language

    assert guess_language("La fecha de arranque se mueve al 9 de noviembre porque las pruebas no están listas.") == "es"
    assert guess_language("Can you send me the updated runbook by Thursday?") == "en"
    assert guess_language("Sí, claro. Te lo mando el jueves por la mañana.") == "es"
    assert guess_language("Okay.") is None
    assert guess_language("Monterrey, Guadalajara, Querétaro") is None
    assert guess_language("When a lo mejor los padres querían tener una cita o algo así.") == "es"


@pytest.mark.real_translation
def test_spanish_lines_tagged_english_still_get_translated(monkeypatch):
    from ownscribe import pipeline

    fake = FakeTranslator()
    monkeypatch.setattr(pipeline, "create_summarizer", lambda config: fake)
    monkeypatch.setattr("ownscribe.summarization.model_is_cached", lambda model: True)
    result = TranscriptResult(segments=[
        Segment(text="Thanks everyone for joining the call today.", start=0, end=2, language="en"),
        Segment(text="Seguí trabajando en una guardería de Montessori con los niños.", start=2, end=4),
    ])
    assert pipeline._translate_segments(Config(), result) == 1
    assert result.segments[1].language == "es" and result.segments[1].translation == "EN 0"
