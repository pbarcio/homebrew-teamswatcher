from __future__ import annotations

import json

import click
from click.testing import CliRunner

from ownscribe.cli import cli
from ownscribe.reference import READS, collect, page


def _all(group, prefix=""):
    for name, command in group.commands.items():
        if isinstance(command, click.Group):
            yield from _all(command, f"{prefix}{name} ")
        elif not command.hidden:
            yield prefix + name


def test_every_command_and_tool_is_there():
    data = collect(cli)
    names = {c["name"] for c in data["commands"]}
    assert names == {""} | set(_all(cli))
    assert names >= READS
    assert all(c["summary"] for c in data["commands"])
    assert "search_meetings" in {t["name"] for t in data["tools"]}
    json.dumps(data)


def test_commands_that_write_are_marked():
    reads = {c["name"]: c["reads"] for c in collect(cli)["commands"]}
    assert not any(reads[n] for n in ("", "restore", "cut", "cleanup", "voices forget", "settings set"))
    assert reads["commitments list"]


def test_page_cant_be_broken_out_of():
    html = page({"commands": [], "prompts": [], "tools": [{"name": "</script><b>"}]})
    assert html.count("</script>") == 1
    assert "http" not in html.replace("http-equiv", "")


def test_command_line(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    run = CliRunner().invoke
    assert run(cli, ["reference"]).output.startswith("<!DOCTYPE html>")
    assert json.loads(run(cli, ["mcp", "--call", "list_meetings"]).output)["count"] == 0
    wrong = [("nope", "{}"), ("get_meeting", '{"id": "../.."}'), ("list_meetings", "[]"), ("list_meetings", "{")]
    for tool, given in wrong:
        assert run(cli, ["mcp", "--call", tool, "--args", given]).exit_code == 1
