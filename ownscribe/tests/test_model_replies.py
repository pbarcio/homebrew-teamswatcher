"""What's read out of the local model's answers, and what counts as no answer."""
from __future__ import annotations

import json
from datetime import date

import pytest

from ownscribe.actions import extract_actions
from ownscribe.chapters import extract_chapters
from ownscribe.summarization.replies import json_items
from ownscribe.transcription.models import Segment, TranscriptResult


def test_json_items():
    assert json_items('Here: {"items": [{"a": 1}, "x"]} ok', "items") == [{"a": 1}]
    assert json_items('{"items": []}', "items") == []
    # Cut off when the model ran out of room: what's complete counts.
    assert json_items('{"items": [{"a": "x, y]"}, {"a": 2}, {"a": "hal', "items") == [{"a": "x, y]"}, {"a": 2}]
    for bad in ("", "  ", "nonsense", '{"items": [{"a": "hal', '{"other": 1}'):
        with pytest.raises(RuntimeError):
            json_items(bad, "items")


class LongCallModel:
    """Has room for only part of a long call, and finds in each part what's said there."""

    def __init__(self, key):
        self.key, self.prompts = key, []

    def _input_budget(self, system, prompt):
        return 400

    def count_tokens(self, text):
        return len(text.split())

    def chat(self, system, prompt, json_mode=False, json_schema=None):
        self.prompts.append(prompt)
        found = []
        for n in range(12):
            if f"promise {n} " in prompt:
                found.append({"task": f"Do promise {n}", "owner": "Me", "start": f"{n * 10}:00", "title": f"Topic {n}",
                              "gist": ""})
        found.append({"task": "Send the weekly status report", "start": "0:00", "title": "Topic 0", "gist": ""})
        return json.dumps({self.key: found})


def _long_call():
    return TranscriptResult(language="en", duration=7200.0, segments=[
        Segment(text=f"I will do promise {n} for you " + "and so on " * 30, start=n * 600.0, end=n * 600.0 + 500,
                speaker="Me") for n in range(12)])


def test_the_end_of_a_long_call_counts():
    model = LongCallModel("items")
    items = extract_actions(model, _long_call(), "Me", date(2026, 12, 4))
    assert len(model.prompts) > 1
    tasks = [i.text for i in items]
    assert tasks.count("Send the weekly status report") == 1
    assert {f"Do promise {n}" for n in range(12)} <= set(tasks)
    model = LongCallModel("chapters")
    chapters = extract_chapters(model, _long_call())
    assert len(model.prompts) > 1 and chapters[-1].title == "Topic 11"
