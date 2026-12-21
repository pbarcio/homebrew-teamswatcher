"""Tidy summaries, corrections, scoring, Ask across everything, call prep and the search cache."""

import json
from datetime import date, datetime

from click.testing import CliRunner

from ownscribe import evaluate, passage_cache
from ownscribe.actions import ActionItem, read_actions, write_actions
from ownscribe.commitments import update
from ownscribe.config import Config
from ownscribe.corrections import load
from ownscribe.meeting_qa import ask, discover_meetings, prepare, rank_passages, search_docs
from ownscribe.meetings_index import build_index
from ownscribe.prep import prep, prep_markdown
from ownscribe.summarization.tidy import tidy_summary


def _meeting(root, name, items=(), transcript="**Dana** [00:05]\nHello there.\n", summary=None):
    folder = root / "2026" / "2026-12 December" / name
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text("# Transcript\n\n" + transcript)
    if summary:
        (folder / "Summary.md").write_text("# Meeting Summary\n\n" + summary)
    if items:
        write_actions(folder, list(items))
    return folder


def _email(root, key, sender, text, project=None, items=(), sent="2026-12-10T09:00"):
    folder = root / ".emails" / key
    folder.mkdir(parents=True)
    address = sender.lower().replace(" ", ".") + "@client.com"
    (folder / "message.eml").write_text(
        f"From: {sender} <{address}>\nTo: Robin <p@us.com>\nSubject: {key}\nMessage-ID: <{key}@x>\n"
        f"Date: Thu, 10 Dec 2026 09:00:00 +0000\n\n{text}\n")
    (folder / "email.json").write_text(json.dumps(
        {"subject": key, "from": sender, "from_address": address, "to": ["Robin"], "sent": sent,
         "project": project, "preview": text}))
    if items:
        write_actions(folder, list(items))
    return folder


def _config(root):
    config = Config()
    config.output.dir = str(root)
    config.speakers.me = "Robin"
    return config


class FakeModel:
    context_size = 32768

    def __init__(self, reply):
        self.reply, self.calls = reply, []

    def _input_budget(self, system, template):
        return 20000

    def count_tokens(self, text):
        return len(text) // 4

    def chat(self, system, prompt, **kwargs):
        self.calls.append((system, prompt))
        return self.reply

    def is_available(self):
        return True

    def close(self):
        pass


# -- Summaries ------------------------------------------------------------------------------


def test_tidy_drops_a_stray_none_and_attendance():
    text = ("## Decisions\n- Go live on the 14th.\n- Dana and Mike were also invited to the call.\n\n"
            "## Open Questions\n- Who signs the contract?\n- None.\n- Who signs the contract?\n\n## Blockers\nNone.\n")
    out = tidy_summary(text)
    assert "invited" not in out
    assert out.count("Who signs the contract?") == 1
    assert out.count("None.") == 1 and out.rstrip().endswith("## Blockers\nNone.")


def test_tidy_keeps_real_points():
    text = ("## Decisions\n- Priya is invited to lead the vendor track.\n- No decision yet on the vendor.\n"
            "- None of the labels need reprinting.\n\n## Key Points\n- Dana was invited to the call.\n")
    assert tidy_summary(text) == text


def test_only_attendance_leaves_none():
    assert tidy_summary("## Decisions\n- Attendees: Dana, Mike\n\n## Next\n- Go\n") == (
        "## Decisions\nNone.\n\n## Next\n- Go\n")


def test_naming_a_speaker_updates_the_chapters(tmp_path):
    from ownscribe.speakers.rename import rename_speakers

    (tmp_path / "Transcript.md").write_text("# Transcript\n\n**Speaker 2** [00:01]\nHello\n")
    (tmp_path / "chapters.json").write_text('{"chapters": [{"start": 1, "title": "Routing", '
                                            '"gist": "Speaker 2 explained it; Speaker 21 agreed."}]}')
    rename_speakers(tmp_path, {"Speaker 2": "Dana"})
    assert json.loads((tmp_path / "chapters.json").read_text())["chapters"][0]["gist"] == (
        "Dana explained it; Speaker 21 agreed.")


# -- Corrections ----------------------------------------------------------------------------


def test_listing_again_keeps_what_was_set_by_hand(tmp_path):
    write_actions(tmp_path, [ActionItem("Send the updated runbook to the vendor", owner="Mike", id="a"),
                             ActionItem("Talk about lunch", id="b"), ActionItem("Never touched", id="c")])
    assert update(tmp_path, "a", owner="Dana", due_date="2026-12-20")
    assert update(tmp_path, "b", dismissed=True)
    # The model words one differently, and doesn't list the other two this time.
    write_actions(tmp_path, [ActionItem("Send updated runbook to vendor", owner="Mike"), ActionItem("Book a room")])
    items = {i.id: i for i in read_actions(tmp_path)}
    assert items["a"].owner == "Dana" and items["a"].owner_was == "Mike" and items["a"].due_date == "2026-12-20"
    assert items["b"].dismissed
    assert "c" not in items and len(items) == 3


def test_corrections_reach_the_prompt(tmp_path):
    from ownscribe.actions import extract_actions
    from ownscribe.output.markdown import parse_transcript

    a = _meeting(tmp_path, "2026-12-01 Tue 10.00 – Sync", [
        ActionItem("Say hello to the team", id="1"), ActionItem("Send the deck", owner="Mike", id="2"),
        ActionItem("Order labels", owner="Robin", id="3", added=True),
        ActionItem("Fix it", owner="Speaker 2", id="4")])
    update(a, "1", dismissed=True)
    update(a, "2", owner="Dana")
    update(a, "4", owner="Tom")  # naming a voice isn't a mistake to learn from
    learned = load(tmp_path)
    assert learned.not_items == ["Say hello to the team"]
    assert learned.owners == [("Send the deck", "Mike", "Dana")]
    assert learned.missed == [("Order labels", "Robin")]
    model = FakeModel('{"items": []}')
    extract_actions(model, parse_transcript("# Transcript\n\n**Dana** [00:05]\nHi.\n"), "Robin", learned=learned)
    system = model.calls[0][0]
    for text in ("Say hello to the team", '"Send the deck": Dana, not Mike', "Order labels"):
        assert text in system
    assert load(tmp_path, exclude=a).count == 0


# -- Scoring --------------------------------------------------------------------------------


def test_score_compares_with_checked_meetings(tmp_path):
    folder = _meeting(tmp_path, "2026-12-01 Tue 10.00 – Sync", [
        ActionItem("Send the runbook to the vendor", owner="Robin", id="1"),
        ActionItem("Order the new labels", owner="Dana", id="2"), ActionItem("Small talk", id="3")])
    update(folder, "3", dismissed=True)
    assert evaluate.check(tmp_path, folder) == 2
    before = (folder / "actions.json").read_text()
    model = FakeModel(json.dumps({"items": [
        {"task": "Send runbook to vendor", "owner": "Mike"}, {"task": "Paint the office", "owner": None}]}))
    report = evaluate.score(tmp_path, model, "Robin")
    total = report["total"]
    assert (total["right"], total["matched"], total["missed"], total["extra"], total["wrong_owner"]) == (2, 1, 1, 1, 1)
    assert report["previous"] is None and (folder / "actions.json").read_text() == before
    assert "Small talk" not in model.calls[0][0]  # its own corrections aren't given away
    assert evaluate.score(tmp_path, model, "Robin")["previous"]["missed"] == 1
    # Renaming the meeting keeps it checked.
    folder.rename(folder.parent / "2026-12-01 Tue 10.00 – Vendor sync")
    assert len(evaluate.checked(tmp_path)) == 1


# -- Ask ------------------------------------------------------------------------------------


def test_ask_covers_emails_and_commitments(tmp_path, capsys):
    _meeting(tmp_path, "2026-12-01 Tue 10.00 – Sync", [
        ActionItem("Send Dana the routing file", owner="Robin", id="1", at=65),
        ActionItem("Send the invoice", owner="Dana", id="2"),
        ActionItem("Send Dana the old file", owner="Robin", id="3", done=True)])
    _email(tmp_path, "Label printers", "Dana Cole", "The Zebra printers arrive on Friday.")
    config = _config(tmp_path)
    kinds = [p.kind for p in prepare(config, "when do the zebra printers arrive?", 9000, everything=True).passages]
    assert kinds == ["email"]
    owe = prepare(config, "what do I owe Dana?", 9000, everything=True).passages
    assert [p.item_id for p in owe if p.kind == "commitment"] == ["1"]
    waiting = prepare(config, "what am I waiting on from Dana?", 9000, everything=True).passages
    assert [p.item_id for p in waiting if p.kind == "commitment"] == ["2"]
    assert all(p.kind != "email" for p in prepare(config, "zebra printers", 9000).passages)  # MCP: meetings only

    number = next(i for i, p in enumerate(owe, 1) if p.item_id == "1")
    assert ask(config, "what do I owe Dana?", as_json=True, summarizer=FakeModel(f"The routing file [{number}].")) == 0
    events = [json.loads(line) for line in capsys.readouterr().out.splitlines()]
    source = next(e for e in events if e["event"] == "sources")["sources"][0]
    assert source["kind"] == "commitment" and source["item"] == "1" and source["start"] == 65


def test_search_cache_ranks_like_reading_the_files(tmp_path):
    for i in range(6):
        _meeting(tmp_path, f"2026-12-0{i + 1} Tue 10.00 – Sync {i}",
                 transcript=f"**Dana** [00:05]\nThe cutover plan {'needs labels ' * i}and budget {i}.\n")
    docs = discover_meetings(tmp_path)
    from ownscribe.meeting_qa import build_passages

    direct = rank_passages("cutover labels budget", [p for d in docs for p in build_passages(d)])
    for _ in range(2):  # built, then from the cache
        cached = search_docs("cutover labels budget", docs)
        assert [(p.text, round(p.score, 6)) for p in cached] == [(p.text, round(p.score, 6)) for p in direct]
    path = docs[0].transcript
    path.write_text("# Transcript\n\n**Dana** [00:05]\nZebra printers.\n")
    assert [p.meeting.folder for p in search_docs("zebra", docs)] == [docs[0].folder]


def test_search_works_without_the_cache(tmp_path, monkeypatch):
    _meeting(tmp_path, "2026-12-01 Tue 10.00 – Sync", transcript="**Dana** [00:05]\nZebra printers.\n")
    blocked = tmp_path / "file"
    blocked.write_text("")
    monkeypatch.setattr(passage_cache, "cache_path", lambda: blocked / "passages.db")
    assert len(search_docs("zebra", discover_meetings(tmp_path))) == 1


# -- Before a call --------------------------------------------------------------------------


def _prep(root, title, attendees, **kw):
    entries = build_index(root, me="Robin", cache=root / "index.json")
    return prep(entries, root, "Robin", title, attendees, today=date(2026, 12, 21), **kw)


def test_prep_gathers_both_sides(tmp_path):
    _meeting(tmp_path, "2026-12-08 Tue 10.00 – Vendor sync", [
        ActionItem("Send the runbook", owner="Robin", id="1"), ActionItem("Book the van", owner="Dana", id="2"),
        ActionItem("Paid", owner="Robin", id="3", done=True)],
        summary="## Decisions\n- Go live on the 14th.\n\n## Open Questions\n- Who signs?\n- None.\n")
    _meeting(tmp_path, "2026-12-09 Wed 10.00 – Other", [
        ActionItem("Send Dana the labels", owner="Robin", id="4"), ActionItem("Unrelated", owner="Robin", id="5"),
        ActionItem("Fix the van", owner="Tom", id="6")])
    _email(tmp_path, "Label printers", "Dana Cole", "They arrive on Friday.")
    _email(tmp_path, "Before", "Dana Cole", "Old news.", sent="2026-12-01T09:00")
    p = _prep(tmp_path, "Vendor sync", ["Cole, Dana"], before="2026-12-21T10:00")
    assert [i["id"] for i in p["you_owe"]] == ["4", "1"]
    assert [i["id"] for i in p["they_owe"]] == ["2"]
    assert [e["subject"] for e in p["emails"]] == ["Label printers"]
    assert [q["text"] for q in p["questions"]] == ["Who signs?"]
    assert "Go live on the 14th." in prep_markdown(p)
    # Someone you've never had this meeting with still shows what's between you.
    new = _prep(tmp_path, "Coffee", ["Dana Cole"])
    assert new["last"] is None and [i["id"] for i in new["they_owe"]] == ["2"]
    assert _prep(tmp_path, "Coffee", ["Zoe Lin"]) is None
    assert _prep(tmp_path, "Coffee", ["Dana Cole"], fresh_start="2026-12-20")["they_owe"] == []


def test_cli_prep_score_and_tidy(tmp_path):
    from unittest import mock

    from ownscribe.cli import cli

    folder = _meeting(tmp_path, "2026-12-08 Tue 10.00 – Vendor sync", [ActionItem("Book it", owner="Dana", id="2")],
                      summary="## Open Questions\n- Who signs?\n- None.\n")
    run = CliRunner().invoke
    with mock.patch("ownscribe.cli.Config.load", return_value=_config(tmp_path)), \
            mock.patch("ownscribe.meetings_index._cache_path", return_value=tmp_path / "index.json"):
        out = run(cli, ["prep", "--title", "Vendor sync", "--attendee", "Dana", "--json"])
        assert json.loads(out.output)["they_owe"][0]["text"] == "Book it"
        assert run(cli, ["score"]).exit_code != 0  # nothing checked
        assert json.loads(run(cli, ["score", "--check", str(folder), "--json"]).output)["checked"] == [str(folder)]
        assert json.loads(run(cli, ["score", "--list", "--json"]).output)["summaries"]["stray_none"] == 1
        assert "None." in (folder / "Summary.md").read_text()
        assert "1 summary fixed" in run(cli, ["tidy-summaries", "--apply"]).output
        assert "None." not in (folder / "Summary.md").read_text()
        assert json.loads(run(cli, ["score", "--uncheck", str(folder), "--json"]).output)["checked"] == []


def test_started_is_a_datetime(tmp_path):
    _email(tmp_path, "Zone", "Dana Cole", "Text.", sent="2026-12-10T09:00+00:00")
    from ownscribe.meeting_qa import discover_emails

    assert isinstance(discover_emails(tmp_path)[0].started, datetime)
    assert discover_emails(tmp_path)[0].started.tzinfo is None
