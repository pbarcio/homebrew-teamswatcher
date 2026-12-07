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
    mine = my_names("Pierce Barcio")
    assert direction("Pierce", mine) == MINE
    assert direction("pierce barcio", mine) == MINE
    assert direction("You", mine) == MINE
    assert direction("Dana", mine) == THEIRS
    assert direction(None, mine) == NOBODY
    assert direction("  ", mine) == NOBODY


def test_meeting_and_typed_items_together(tmp_path):
    folder = _meeting(tmp_path)
    write_actions(folder, [ActionItem("Send the revised SOW", owner="Pierce"),
                           ActionItem("Sign off the test plan", owner="Dana"),
                           ActionItem("Book the room")])
    add(tmp_path, "Call the billing team", owner="Pierce", project="Contoso", due_date="2026-12-10")
    rows = all_commitments(tmp_path, "Pierce", projects={str(folder): "Northwind"})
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
    write_actions(folder, [ActionItem("Send the SOW", owner="Pierce")])
    item = read_actions(folder)[0]
    assert update(folder, item.id, project="Contoso")
    rows = all_commitments(tmp_path, "Pierce", projects={str(folder): "Northwind"})
    assert rows[0]["project"] == "Contoso"


def test_not_a_commitment_is_hidden_and_survives_rewrite(tmp_path):
    folder = _meeting(tmp_path)
    write_actions(folder, [ActionItem("Say hello to everyone"), ActionItem("Send the SOW")])
    hello = next(i for i in read_actions(folder) if i.text.startswith("Say"))
    update(folder, hello.id, dismissed=True)
    assert [r["text"] for r in all_commitments(tmp_path, "Pierce", projects={})] == ["Send the SOW"]
    # The model lists the same items again later: the choice stays.
    write_actions(folder, [ActionItem("Say hello to everyone"), ActionItem("Send the SOW")])
    assert next(i for i in read_actions(folder) if i.text.startswith("Say")).dismissed


def test_open_only_and_done(tmp_path):
    item = add(tmp_path, "Typed and done")
    update(typed_folder(tmp_path), item.id, done=True)
    assert all_commitments(tmp_path, "Pierce", open_only=True, projects={}) == []
    assert len(all_commitments(tmp_path, "Pierce", projects={})) == 1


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
    rows = all_commitments(tmp_path, "Pierce", projects={})
    assert rows[0]["project"] == "Atlas" and rows[0]["direction"] == THEIRS


def test_cli_add_and_list(tmp_path, monkeypatch):
    from click.testing import CliRunner

    from ownscribe.cli import cli
    from ownscribe.config import Config

    config = Config()
    config.output.dir = str(tmp_path)
    config.speakers.me = "Pierce"
    from unittest import mock

    monkeypatch.setattr("ownscribe.cli.Config.load", mock.Mock(return_value=config))
    runner = CliRunner()
    result = runner.invoke(cli, ["commitments", "add", "Send the deck", "--project", "Northwind"])
    assert result.exit_code == 0, result.output
    result = runner.invoke(cli, ["commitments", "list", "--mine", "--json"])
    assert result.exit_code == 0, result.output
    rows = json.loads(result.output)
    assert rows[0]["text"] == "Send the deck" and rows[0]["owner"] == "Pierce"
    result = runner.invoke(cli, ["commitments", "list", "--waiting", "--json"])
    assert json.loads(result.output) == []
