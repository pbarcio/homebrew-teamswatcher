from __future__ import annotations

import json

from ownscribe.actions import ActionItem, all_actions, read_actions, write_actions
from ownscribe.commitments import (
    MINE,
    NOBODY,
    THEIRS,
    add,
    all_commitments,
    direction,
    my_names,
    typed_folder,
    update,
)


def _meeting(root, name="2026-12-04 Fri 09.00 – Northwind standup"):
    folder = root / "2026" / "2026-12 December" / name
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text("# Transcript\n")
    return folder


def test_direction_from_owner():
    mine = my_names("Robin Hale")
    assert direction("Robin", mine) == MINE
    assert direction("robin hale", mine) == MINE
    assert direction("You", mine) == MINE
    assert direction("Dana", mine) == THEIRS
    assert direction(None, mine) == NOBODY
    assert direction("  ", mine) == NOBODY


def test_meeting_and_typed_items_together(tmp_path):
    folder = _meeting(tmp_path)
    write_actions(folder, [ActionItem("Send the revised SOW", owner="Robin"),
                           ActionItem("Sign off the test plan", owner="Dana"),
                           ActionItem("Book the room")])
    add(tmp_path, "Call the billing team", owner="Robin", project="Contoso", due_date="2026-12-10")
    rows = all_commitments(tmp_path, "Robin", projects={str(folder): "Northwind"})
    by_text = {r["text"]: r for r in rows}
    assert by_text["Send the revised SOW"]["direction"] == MINE
    assert by_text["Send the revised SOW"]["project"] == "Northwind"
    assert by_text["Send the revised SOW"]["source"] == "meeting"
    assert by_text["Sign off the test plan"]["direction"] == THEIRS
    assert by_text["Book the room"]["direction"] == NOBODY
    typed = by_text["Call the billing team"]
    assert typed["source"] == "typed" and typed["project"] == "Contoso" and typed["due_date"] == "2026-12-10"
    assert typed["folder"] == str(typed_folder(tmp_path))
    assert typed["created"]


def test_typed_folder_is_not_a_meeting(tmp_path):
    add(tmp_path, "Something typed")
    assert all_actions(tmp_path) == []  # only meetings
    assert (tmp_path / ".commitments" / "actions.json").exists()


def test_project_set_by_hand_wins(tmp_path):
    folder = _meeting(tmp_path)
    write_actions(folder, [ActionItem("Send the SOW", owner="Robin")])
    item = read_actions(folder)[0]
    assert update(folder, item.id, project="Contoso")
    rows = all_commitments(tmp_path, "Robin", projects={str(folder): "Northwind"})
    assert rows[0]["project"] == "Contoso"


def test_not_a_commitment_is_hidden_and_survives_rewrite(tmp_path):
    folder = _meeting(tmp_path)
    write_actions(folder, [ActionItem("Say hello to everyone"), ActionItem("Send the SOW")])
    hello = next(i for i in read_actions(folder) if i.text.startswith("Say"))
    update(folder, hello.id, dismissed=True)
    assert [r["text"] for r in all_commitments(tmp_path, "Robin", projects={})] == ["Send the SOW"]
    # The model lists the same items again later: the choice stays.
    write_actions(folder, [ActionItem("Say hello to everyone"), ActionItem("Send the SOW")])
    assert next(i for i in read_actions(folder) if i.text.startswith("Say")).dismissed


def test_open_only_and_done(tmp_path):
    item = add(tmp_path, "Typed and done")
    update(typed_folder(tmp_path), item.id, done=True)
    assert all_commitments(tmp_path, "Robin", open_only=True, projects={}) == []
    assert len(all_commitments(tmp_path, "Robin", projects={})) == 1


def test_update_refuses_unknown_fields(tmp_path):
    item = add(tmp_path, "x")
    try:
        update(typed_folder(tmp_path), item.id, meeting="nope")
    except ValueError:
        pass
    else:
        raise AssertionError("expected ValueError")


def test_extra_fields_written_by_the_app_are_read(tmp_path):
    folder = typed_folder(tmp_path)
    folder.mkdir()
    (folder / "actions.json").write_text(json.dumps({"version": 1, "items": [
        {"id": "a1", "text": "From the app", "owner": "Dana", "project": "Atlas", "done": False,
         "created": "2026-12-07"}]}))
    rows = all_commitments(tmp_path, "Robin", projects={})
    assert rows[0]["project"] == "Atlas" and rows[0]["direction"] == THEIRS


def test_cli_add_and_list(tmp_path, monkeypatch):
    from click.testing import CliRunner

    from ownscribe.cli import cli
    from ownscribe.config import Config

    config = Config()
    config.output.dir = str(tmp_path)
    config.speakers.me = "Robin"
    from unittest import mock

    monkeypatch.setattr("ownscribe.cli.Config.load", mock.Mock(return_value=config))
    runner = CliRunner()
    result = runner.invoke(cli, ["commitments", "add", "Send the deck", "--project", "Northwind"])
    assert result.exit_code == 0, result.output
    result = runner.invoke(cli, ["commitments", "list", "--mine", "--json"])
    assert result.exit_code == 0, result.output
    rows = json.loads(result.output)
    assert rows[0]["text"] == "Send the deck" and rows[0]["owner"] == "Robin"
    result = runner.invoke(cli, ["commitments", "list", "--waiting", "--json"])
    assert json.loads(result.output) == []


def test_suggest_from_a_later_email_and_reject(tmp_path):
    from datetime import datetime

    from ownscribe.commitments import reject, suggest
    from ownscribe.emails import import_email

    folder = tmp_path / "2026" / "2026-03 March" / "2026-03-02 Mon 10.00 – Northwind standup"
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text("# Transcript\n")
    write_actions(folder, [ActionItem("Send the invoice template", owner="Priya"),
                           ActionItem("Book the rehearsal room", owner="Robin")])
    eml = tmp_path / "a.eml"
    eml.write_text("From: Priya Shah <priya@n.example>\nTo: Robin <p@c.example>\nSubject: Template\n"
                   "Date: Tue, 03 Mar 2026 08:47:00 -0500\nMessage-ID: <x1@n.example>\n\n"
                   "Hi, I've attached the invoice template you asked for.\n")
    import_email(tmp_path, eml)
    rows = suggest(tmp_path, "Robin", today=datetime(2026, 3, 10))
    assert [r["text"] for r in rows] == ["Send the invoice template"]
    assert "attached the invoice template" in rows[0]["evidence"] and rows[0]["source_kind"] == "email"
    reject(tmp_path, rows[0]["folder"], rows[0]["id"], rows[0]["source_ref"])
    assert suggest(tmp_path, "Robin", today=datetime(2026, 3, 10)) == []


def test_suggest_needs_a_done_word(tmp_path):
    from datetime import datetime

    from ownscribe.commitments import suggest

    folder = _meeting(tmp_path, "2026-03-02 Mon 10.00 – Standup")
    write_actions(folder, [ActionItem("Send the invoice template", owner="Priya")])
    later = tmp_path / "2026" / "2026-03 March" / "2026-03-04 Wed 10.00 – Standup"
    later.mkdir(parents=True)
    (later / "Transcript.md").write_text("# Transcript\n")
    (later / "Summary.md").write_text("## Summary\nWe still need the invoice template from Priya.\n")
    assert suggest(tmp_path, "Robin", today=datetime(2026, 3, 10)) == []
    (later / "Summary.md").write_text("## Summary\nPriya shared the invoice template with the team.\n")
    assert len(suggest(tmp_path, "Robin", today=datetime(2026, 3, 10))) == 1


def test_done_note_and_date_kept_across_rewrites(tmp_path):
    from datetime import date

    from ownscribe.export_markdown import _commitment_line

    folder = _meeting(tmp_path)
    write_actions(folder, [ActionItem("Send the SOW", owner="Robin")])
    item = read_actions(folder)[0]
    update(folder, item.id, done=True, done_note="Sent it to Dana with the pricing tab")
    item = read_actions(folder)[0]
    assert item.done_note == "Sent it to Dana with the pricing tab"
    assert item.done_at == date.today().isoformat()
    # Extracting again keeps what you typed.
    write_actions(folder, [ActionItem("Send the SOW", owner="Robin")])
    assert read_actions(folder)[0].done_note == "Sent it to Dana with the pricing tab"
    row = all_commitments(tmp_path, "Robin", projects={})[0]
    assert "Sent it to Dana with the pricing tab" in _commitment_line(row)
    # Reopening clears the date, keeps the note.
    update(folder, item.id, done=False)
    item = read_actions(folder)[0]
    assert item.done_at is None and item.done_note


def test_snooze_and_kept_survive_a_rewrite(tmp_path):
    from ownscribe.actions import ActionItem, read_actions, write_actions

    write_actions(tmp_path, [ActionItem(text="Send the runbook", owner="Robin")])
    import json

    path = tmp_path / "actions.json"
    data = json.loads(path.read_text())
    data["items"][0].update(snoozed_until="2027-01-04", touched="2026-12-21", kept=True)  # as the app writes it
    path.write_text(json.dumps(data))
    write_actions(tmp_path, [ActionItem(text="Send the runbook", owner="Robin")])  # summary written again
    again = read_actions(tmp_path)[0]
    assert (again.snoozed_until, again.touched, again.kept) == ("2027-01-04", "2026-12-21", True)
