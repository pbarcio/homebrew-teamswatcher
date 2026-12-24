"""`ownscribe reference`: every command and every MCP tool, read from the code itself, as a page or as JSON.

TeamsWatcher shows the page (Settings, About, AI Apps and Commands), where the MCP tools can also be tried out:
they only read. Commands can't be run from it, since many of them change files.
"""

from __future__ import annotations

import json
import re
import shlex
import sys
from pathlib import Path

import click

# Commands that change nothing. Anything not listed is marked as making changes.
READS = {
    "ask", "devices", "templates", "recall", "vocabulary", "index", "brief", "prep", "reference", "apps", "mcp",
    "settings show", "actions list", "commitments list", "commitments suggest", "email show", "email list",
    "voices list", "voices check",
}


def _param(p: click.Parameter) -> dict:
    option = isinstance(p, click.Option)
    kind = p.type.name
    if isinstance(p.type, click.Choice):
        kind = " | ".join(str(c) for c in p.type.choices)
    elif option and p.is_flag:
        kind = "on/off"
    default = p.default if isinstance(p.default, str | int | float) and not isinstance(p.default, bool) else None
    names = [*p.opts, *p.secondary_opts] if option else [p.make_metavar(click.Context(click.Command("x")))]
    return {
        "name": ", ".join(names),
        "type": kind,
        "required": bool(p.required),
        "repeat": bool(getattr(p, "multiple", False)) or p.nargs == -1,
        "default": default if default != "" else None,
        "help": (getattr(p, "help", None) or "").strip(),
    }


def _text(command: click.Command) -> str:
    text = (command.help or "").split("\f")[0].replace("\b\n", "")
    return "\n\n".join(re.sub(r"\s+", " ", part).strip() for part in text.split("\n\n") if part.strip())


def _commands(group: click.Group, prefix: str = "") -> list[dict]:
    rows = []
    for name, command in sorted(group.commands.items()):
        if command.hidden:
            continue
        full = f"{prefix}{name}"
        if isinstance(command, click.Group):
            rows += _commands(command, f"{full} ")
            continue
        text = _text(command)
        params = [_param(p) for p in command.params if not getattr(p, "hidden", False)]
        needed = [p["name"] if p["name"].isupper() else p["name"].split(",")[0] + " …" for p in params if p["required"]]
        rows.append({
            "name": full,
            "reads": full in READS,
            "summary": text.split("\n\n")[0],
            "text": "\n\n".join(text.split("\n\n")[1:]),
            "params": params,
            "example": " ".join(["ownscribe", full, *needed]),
        })
    return rows


def collect(cli: click.Group) -> dict:
    from ownscribe.mcp_server import PROMPTS, TOOLS

    record = {
        "name": "", "reads": False, "summary": "Record until stopped, then transcribe and summarize.", "text": "",
        "params": [_param(p) for p in cli.params if not getattr(p, "hidden", False)], "example": "ownscribe",
    }
    program = Path(sys.prefix) / "bin" / "ownscribe"
    inside_app = ".app/Contents/" in str(program) and program.is_file()
    return {"program": shlex.quote(str(program)) if inside_app else None, "commands": [record, *_commands(cli)],
            "tools": TOOLS, "prompts": PROMPTS}


def page(data: dict) -> str:
    # "</" would end the script early.
    html = Path(__file__).with_name("reference.html").read_text(encoding="utf-8")
    return html.replace("__DATA__", json.dumps(data, ensure_ascii=False).replace("</", "<\\/"))
