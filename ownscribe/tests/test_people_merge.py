from __future__ import annotations

import json

from ownscribe.actions import ActionItem, read_actions, write_actions
from ownscribe.commitments import add, typed_folder
from ownscribe.speakers.merge import merge_people


class FakeLibrary:
    def __init__(self):
        self.people = {"Arthur": [[1.0, 0.0]]}
        self.saved = False

    @property
    def names(self):
        return list(self.people)

    def prints(self, name):
        return self.people.get(name, [])

    def add(self, name, vector):
        self.people.setdefault(name, []).append(list(vector))

    def forget(self, name):
        return self.people.pop(name, None) is not None

    def save(self):
        self.saved = True


def _meeting(root, name, speaker):
    folder = root / "2026" / "2026-11 November" / name
    folder.mkdir(parents=True)
    (folder / "Transcript.md").write_text(
        f"# Transcript\n\n**Robin** [00:00]\nHi.\n\n**{speaker}** [00:04]\nThe routing is wrong, Arthur here.\n")
    (folder / "Summary.md").write_text("## Summary\nArthur explained the routing.\n")
    return folder


def test_merge_everywhere(tmp_path):
    notes = tmp_path / "notes"
    one = _meeting(notes, "2026-11-20 Fri 10.00 – Teams NRC", "Arthur")
    two = _meeting(notes, "2026-11-17 Tue 10.00 – Teams NRC", "Arthur Nettleton")
    other = _meeting(notes, "2026-11-10 Tue 10.00 – Other", "Dana")
    write_actions(one, [ActionItem("Fix the routing", owner="Arthur")])
    add(notes, "Send the spec", owner="arthur")
    library = FakeLibrary()
    before = (other / "Transcript.md").read_text()
    (notes / ".people").mkdir()
    (notes / ".people" / "people.json").write_text(json.dumps({"people": {
        "Arthur": {"company": "Tela", "project": "NRC"}, "Arthur Nettleton": {"company": "", "project": "ACWM"}}}))

    result = merge_people(notes, "Arthur", "Arthur Nettleton", me="Robin", library=library,
                          index_cache=tmp_path / "cache.json")

    assert result.meetings == [str(one)] and not result.problems
    assert "**Arthur Nettleton** [00:04]" in (one / "Transcript.md").read_text()
    assert "Arthur here" in (one / "Transcript.md").read_text()  # prose left alone
    assert read_actions(one)[0].owner == "Arthur Nettleton"
    assert read_actions(typed_folder(notes))[0].owner == "Arthur Nettleton"
    assert (other / "Transcript.md").read_text() == before
    assert result.voice_moved and "Arthur" not in library.people and library.saved
    assert "Arthur Nettleton" in library.people
    assert (two / "Transcript.md").exists()
    people = json.loads((notes / ".people" / "people.json").read_text())["people"]
    assert people == {"Arthur Nettleton": {"company": "Tela", "project": "ACWM"}}


def test_same_name_refused(tmp_path):
    result = merge_people(tmp_path, "Dana", "Dana", library=FakeLibrary(), index_cache=tmp_path / "c.json")
    assert result.problems and not result.meetings


def test_cli(tmp_path, monkeypatch):
    from unittest import mock

    from click.testing import CliRunner

    from ownscribe.cli import cli
    from ownscribe.config import Config

    config = Config()
    config.output.dir = str(tmp_path / "notes")
    config.speakers.me = "Robin"
    monkeypatch.setattr("ownscribe.cli.Config.load", mock.Mock(return_value=config))
    monkeypatch.setattr("ownscribe.meetings_index._cache_path", lambda: tmp_path / "cache.json")
    monkeypatch.setattr("ownscribe.speakers.library.library_path", lambda: tmp_path / "voices.json")
    _meeting(tmp_path / "notes", "2026-11-20 Fri 10.00 – Teams NRC", "Anton")
    result = CliRunner().invoke(cli, ["people", "merge", "Anton", "Anton Vessios", "--json"])
    assert result.exit_code == 0, result.output
    assert len(json.loads(result.output)["meetings"]) == 1


def test_a_corrected_name_changes_in_the_summary_but_not_in_what_was_said(tmp_path):
    notes = tmp_path / "notes"
    folder = _meeting(notes, "2026-11-20 Fri 10.00 – Vendor sync", "Arther")
    (folder / "Summary.md").write_text("## Summary\nArther's plan: Arther sends it. Artherton is a town.\n")
    (folder / "Transcript.md").write_text("# Transcript\n\n**Arther** [00:04]\nArther here.\n")
    (folder / "Notes.md").write_text("---\ntitle: \"Vendor sync\"\n---\n\nArther agreed.\n\n## Transcript\n\n"
                                     "**Arther** [00:04]\nArther here.\n")
    (folder / "chapters.json").write_text(json.dumps({"chapters": [{"title": "Plan", "summary": "Arther explains"}]}))
    write_actions(folder, [ActionItem("Send it to Arther", owner="Arther")])

    merge_people(notes, "Arther", "Arthur", me="Robin", library=FakeLibrary(), index_cache=tmp_path / "c.json")

    assert "Arthur's plan: Arthur sends it. Artherton is a town." in (folder / "Summary.md").read_text()
    assert "**Arthur** [00:04]\nArther here." in (folder / "Transcript.md").read_text()
    said = (folder / "Notes.md").read_text()
    assert "Arthur agreed." in said and "**Arthur** [00:04]\nArther here." in said
    assert "Arthur explains" in (folder / "chapters.json").read_text()
    item = read_actions(folder)[0]
    assert item.text == "Send it to Arthur" and item.owner == "Arthur"


def test_a_name_someone_else_shares_stays_in_the_summary(tmp_path):
    from ownscribe.speakers.rename import _prose_names

    assert _prose_names({"Sam": "Samir Rao"}, ["Sam", "Sam Fox"]) == {}
    assert _prose_names({"Arthur": "Arthur Nettleton"}, ["Arthur"]) == {}
    assert _prose_names({"Speaker 2": "Dana"}, ["Speaker 2"]) == {}
    assert _prose_names({"Dana Fox": "Dana Reed"}, ["Dana Fox", "Robin"]) == {"Dana Fox": "Dana Reed"}
