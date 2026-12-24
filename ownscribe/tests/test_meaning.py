"""Search by meaning, and follow-up questions in Ask."""

from __future__ import annotations

import json
import sqlite3

import numpy as np
import pytest
from click.testing import CliRunner

from ownscribe import meaning, passage_cache
from ownscribe.cli import cli
from ownscribe.meeting_qa import (
    Turn,
    ask,
    discover_meetings,
    prepare,
    read_history,
    stand_alone,
)
from tests.test_meeting_qa import TODAY, FakeModel, _config, _meeting

#: What the made-up model knows: words that are about the same thing.
TOPICS = [("budget", "forty", "cost"), ("leaving", "resign", "interviewing"), ("pizza", "lunch")]


class FakeEmbedder:
    def __init__(self):
        self.read = 0

    def _numbers(self, text):
        v = np.full(meaning.DIMENSIONS, 1, dtype="i1")
        for i, topic in enumerate(TOPICS):
            if any(w in text.lower() for w in topic):
                v[i * 100 : i * 100 + 100] = 100
        return v.tobytes()

    def passage(self, title, text):
        self.read += 1
        return self._numbers(text)

    def question(self, text):
        return self._numbers(text)

    def close(self):
        pass


@pytest.fixture
def embedder(monkeypatch):
    fake = FakeEmbedder()
    monkeypatch.setattr(meaning, "Embedder", lambda: fake)
    monkeypatch.setattr(meaning, "model_ready", lambda: True)
    return fake


def _library(tmp_path):
    _meeting(tmp_path, "2026-10-12 0900 - Vendor sync", [
        ("Them", "00:10", "All in you're looking at roughly forty two thousand before travel.")])
    _meeting(tmp_path, "2026-10-13 0900 - Standup", [("Them", "00:03", "Lunch is pizza today.")])
    _meeting(tmp_path, "2026-10-14 0900 - Staffing", [("Them", "00:03", "She has been interviewing elsewhere.")])
    return _config(tmp_path)


def test_finds_what_was_said_in_other_words(tmp_path, embedder):
    config = _library(tmp_path)
    found = prepare(config, "What's the budget?", 5000, today=TODAY).passages
    assert "forty two thousand" in max(found, key=lambda p: p.score).text


def test_without_the_model_or_turned_off_only_words_count(tmp_path, embedder, monkeypatch):
    config = _library(tmp_path)
    config.search.by_meaning = False
    assert prepare(config, "What's the budget?", 5000, today=TODAY).passages == []
    config.search.by_meaning = True
    monkeypatch.setattr(meaning, "model_ready", lambda: False)
    assert prepare(config, "What's the budget?", 5000, today=TODAY).passages == []


def test_a_model_that_fails_leaves_the_word_search(tmp_path, embedder, monkeypatch):
    config = _library(tmp_path)
    monkeypatch.setattr(embedder, "question", lambda text: 1 / 0)
    found = prepare(config, "Who ordered pizza?", 5000, today=TODAY).passages
    assert [p.text for p in found] == ["Them: Lunch is pizza today."]


def test_exact_words_stay_first():
    class P:
        def __init__(self, name):
            self.meeting = type("M", (), {"folder": name, "started": 0})()
            self.start, self.text, self.score = 0, name, 0.0

    both, word, alike = P("both"), P("word"), P("alike")
    assert [p.text for p in meaning.blend([word, both], [both, alike])] == ["both", "word", "alike"]


def test_one_meeting_is_searched_by_meaning_too(tmp_path, embedder):
    config = _library(tmp_path)
    folder = tmp_path / "2026-10-12 0900 - Vendor sync"
    found = prepare(config, "What's the budget?", 5000, folder=str(folder)).passages
    assert {p.meeting.folder for p in found} == {folder}
    assert len(found) == len({(p.start, p.text) for p in found})  # nothing twice


def test_a_named_day_limits_it(tmp_path, embedder):
    config = _library(tmp_path)
    found = prepare(config, "What's the budget?", 5000, since="2026-10-13", today=TODAY).passages
    assert not any("forty" in p.text for p in found)


def test_only_new_passages_are_read_and_gone_ones_dropped(tmp_path, embedder):
    _library(tmp_path)
    assert meaning.update(discover_meetings(tmp_path), embedder) == 3
    assert meaning.update(discover_meetings(tmp_path), embedder) == 0
    _meeting(tmp_path, "2026-10-15 0900 - New", [("Them", "00:03", "Something new.")])
    for file in (tmp_path / "2026-10-13 0900 - Standup").iterdir():
        file.unlink()
    (tmp_path / "2026-10-13 0900 - Standup").rmdir()
    assert meaning.update(discover_meetings(tmp_path), embedder) == 1
    with sqlite3.connect(meaning.cache_path()) as db:
        assert db.execute("SELECT COUNT(*) FROM vectors").fetchone()[0] == 3


def test_a_folder_that_isnt_there_doesnt_empty_the_index(tmp_path, embedder):
    _library(tmp_path)
    meaning.update(discover_meetings(tmp_path), embedder)
    assert meaning.update([], embedder) == 0
    assert meaning.update(discover_meetings(tmp_path), embedder) == 0


def test_a_damaged_index_is_started_again(tmp_path, embedder):
    _library(tmp_path)
    meaning.cache_path().write_bytes(b"not a database" * 100)
    assert meaning.update(discover_meetings(tmp_path), embedder) == 3


def test_an_older_passage_cache_is_replaced(tmp_path):
    _library(tmp_path)
    with sqlite3.connect(passage_cache.cache_path()) as db:
        db.execute("CREATE TABLE passages (id INTEGER PRIMARY KEY, doc INTEGER, start REAL, kind TEXT, text TEXT)")
        db.execute("PRAGMA user_version = 1")
    rows = passage_cache.listing(discover_meetings(tmp_path))
    assert len(rows) == 3
    assert all(len(row.key) == 16 for row in rows)


def test_the_command_says_when_theres_no_model(tmp_path, monkeypatch):
    config = _library(tmp_path)
    monkeypatch.setattr("ownscribe.cli.Config.load", classmethod(lambda cls: config))
    result = CliRunner().invoke(cli, ["meaning", "--json"])
    assert json.loads(result.output) == {"status": "no model", "read": 0}


# -- Follow-ups --------------------------------------------------------------


class Talker(FakeModel):
    """Gives *replies* in turn."""

    def __init__(self, *replies):
        super().__init__("")
        self.replies = list(replies)

    def chat(self, system, prompt, json_mode=False, json_schema=None):
        self.prompts.append((system, prompt))
        return self.replies.pop(0)


def _events(text):
    return [json.loads(line) for line in text.splitlines()]


HISTORY = [Turn("What did we say about lunch?", "Pizza on Tuesday.")]


def test_a_follow_up_is_written_out_and_searched_for(tmp_path, capsys):
    config = _library(tmp_path)
    model = Talker("Who ordered the pizza for lunch?", "Nobody said [1].")
    assert ask(config, "who ordered it?", as_json=True, summarizer=model, history=HISTORY) == 0
    events = _events(capsys.readouterr().out)
    assert {"event": "question", "text": "Who ordered the pizza for lunch?"} in events
    assert events[-1]["sources"][0]["title"] == "Standup"
    assert "Pizza on Tuesday." not in model.prompts[1][1]  # the question has all it needs now


def test_a_new_question_leaves_the_conversation_behind(tmp_path, capsys):
    config = _library(tmp_path)
    model = Talker("She has [1].")
    ask(config, "Who has been interviewing?", as_json=True, summarizer=model, history=HISTORY)
    assert not any(e["event"] == "question" for e in _events(capsys.readouterr().out))
    assert "Pizza on Tuesday." not in model.prompts[0][1]


@pytest.mark.parametrize("reply, expected", [
    ('Question: "Who owns the pizza order?"', "Who owns the pizza order?"),
    ("", "who owns it?"),
    ("Sure!\nHere it is.", "who owns it?"),
    ("word " * 100, "who owns it?"),
])
def test_only_a_plain_question_is_taken(reply, expected):
    assert stand_alone("who owns it?", HISTORY, FakeModel(reply)) == expected


def test_a_model_that_fails_leaves_the_question():
    class Broken:
        def chat(self, *args, **kwargs):
            raise RuntimeError("no")

    assert stand_alone("who owns it?", HISTORY, Broken()) == "who owns it?"


def test_history_is_cleaned_and_cut():
    rows = [{"question": f"q{i}", "answer": "Yes [1][2, 3]. " + "x" * 3000} for i in range(9)]
    turns = read_history([*rows, {"question": "unanswered", "answer": ""}, "nonsense"])
    assert [t.question for t in turns] == ["q5", "q6", "q7", "q8"]
    assert turns[0].answer.startswith("Yes. ")
    assert len(turns[0].answer) < 1300
    assert read_history({"not": "a list"}) == []


def test_history_comes_from_standard_input(tmp_path, monkeypatch):
    config = _library(tmp_path)
    seen = {}
    monkeypatch.setattr("ownscribe.cli.Config.load", classmethod(lambda cls: config))
    monkeypatch.setattr("ownscribe.meeting_qa.ask", lambda config, question, **kw: seen.update(kw) or 0)
    result = CliRunner().invoke(cli, ["ask", "--json", "--history", "-", "who?"],
                                input='[{"question": "a", "answer": "b"}]')
    assert result.exit_code == 0, result.output
    assert seen["history"] == [Turn("a", "b")]
    assert CliRunner().invoke(cli, ["ask", "--history", "-", "who?"], input="{").exit_code == 2


@pytest.mark.parametrize("question", [
    "What do I owe the client this week?", "What did Lee say about the printers yesterday?",
    "What happened in this month's budget reviews?"])
def test_a_whole_question_isnt_rewritten(question):
    model = FakeModel("Something else?")
    assert stand_alone(question, HISTORY, model) == question
    assert not model.prompts


def test_my_question_stays_mine():
    assert stand_alone("what do I owe them?", HISTORY, FakeModel("What does Dana Fox owe?")) == "what do I owe them?"
    assert stand_alone("what do I owe them?", HISTORY, FakeModel("What do I owe Dana?")) == "What do I owe Dana?"


def test_shorter_please_answers_the_last_question_again(tmp_path, capsys):
    config = _library(tmp_path)
    model = Talker("Pizza [1].")
    assert ask(config, "shorter please", as_json=True, summarizer=model, history=HISTORY) == 0
    assert "What did we say about lunch?" in model.prompts[0][1]
    assert "now asks: shorter please" in model.prompts[0][1]
    assert _events(capsys.readouterr().out)[-1]["sources"][0]["title"] == "Standup"
