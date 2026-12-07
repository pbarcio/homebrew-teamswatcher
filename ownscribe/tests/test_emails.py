from __future__ import annotations

import json

from ownscribe.actions import read_actions
from ownscribe.commitments import all_commitments
from ownscribe.emails import (
    ADDED,
    COPY,
    DUPLICATE,
    all_emails,
    import_email,
    new_text,
    parse_email,
    thread_subject,
)

EML = """From: Priya Shah <priya@northwind.example>
To: Pierce Barcio <pierce@contoso.example>
Subject: Re: Invoice template for March
Date: Tue, 03 Mar 2026 08:47:00 -0500
Message-ID: <{mid}@northwind.example>
In-Reply-To: <abc@contoso.example>
Content-Type: text/plain; charset=utf-8

Hi Pierce,

Draft attached. I'll send the final version by Friday once Dana has looked at it.

Thanks,
Priya

On Mon, Mar 2, 2026 at 5:00 PM Pierce Barcio wrote:
> Can you send the invoice template?
> I need it for the billing run.
"""


class FakeModel:
    def __init__(self, reply):
        self.reply = reply
        self.prompts = []

    def chat(self, system, prompt, json_mode=False, json_schema=None):
        self.prompts.append(prompt)
        return self.reply


def _write(tmp_path, name, mid="m1", body_extra=""):
    path = tmp_path / name
    path.write_text(EML.format(mid=mid).replace("Thanks,", body_extra + "Thanks,"))
    return path


def test_parse_and_quoted_text_dropped(tmp_path):
    email = parse_email(EML.format(mid="m1").encode())
    assert email.sender == "Priya Shah" and email.sender_address == "priya@northwind.example"
    assert email.to == ["Pierce Barcio"]
    assert email.message_id == "m1@northwind.example"
    assert "final version by Friday" in email.body
    assert "billing run" not in email.body
    assert email.sent.strftime("%Y-%m-%d") == "2026-03-03"


def test_thread_subject():
    assert thread_subject("RE: Fwd: Re: Invoice template") == "Invoice template"


def test_new_text_outlook_header():
    body = "Sounds good.\n\nFrom: Dana\nSent: Monday\nSubject: x\n\nold text"
    assert new_text(body) == "Sounds good."


def test_import_and_duplicates(tmp_path):
    notes = tmp_path / "notes"
    source = tmp_path / "in"
    source.mkdir()
    first = import_email(notes, _write(source, "a.eml"), project="Northwind")
    assert first["status"] == ADDED
    # The same email again (same Message-ID): skipped.
    assert import_email(notes, _write(source, "b.eml"))["status"] == DUPLICATE
    # Same text under another id (e.g. saved twice from different places): a copy.
    copy = import_email(notes, _write(source, "c.eml", mid="m2"))
    assert copy["status"] == COPY and copy["existing"] == first["folder"]
    # A different reply in the thread: added.
    assert import_email(notes, _write(source, "d.eml", mid="m3", body_extra="Also, the PO is approved.\n\n"))[
        "status"] == ADDED
    assert len(all_emails(notes)) == 2
    info = json.loads((all_emails(notes)[-1][0] / "email.json").read_text())
    assert info["project"] in ("Northwind", None)
    # The original stays where it was.
    assert (source / "a.eml").exists()


def test_commitments_from_an_email(tmp_path):
    notes = tmp_path / "notes"
    model = FakeModel(json.dumps({"items": [
        {"task": "Send the final invoice template", "owner": "Priya", "due": "Friday", "due_date": "2026-03-06"},
        {"task": "", "owner": None, "due": None, "due_date": None},
    ]}))
    result = import_email(notes, _write(tmp_path, "a.eml"), project="Northwind", summarizer=model, me="Pierce")
    assert result["items"] == 1
    assert "billing run" not in model.prompts[0]
    items = read_actions(result["folder"])
    assert items[0].owner == "Priya" and items[0].due_date == "2026-03-06"
    rows = all_commitments(notes, "Pierce", projects={})
    assert rows[0]["source"] == "email" and rows[0]["direction"] == "theirs"
    assert rows[0]["project"] == "Northwind" and rows[0]["meeting"] == "Re: Invoice template for March"


def test_cli_import_json(tmp_path, monkeypatch):
    from unittest import mock

    from click.testing import CliRunner

    from ownscribe.cli import cli
    from ownscribe.config import Config

    config = Config()
    config.output.dir = str(tmp_path / "notes")
    config.summarization.enabled = False
    monkeypatch.setattr("ownscribe.cli.Config.load", mock.Mock(return_value=config))
    path = _write(tmp_path, "a.eml")
    other = tmp_path / "note.txt"
    other.write_text("x")
    result = CliRunner().invoke(cli, ["email", "import", str(path), str(path), str(other), "--json"])
    assert result.exit_code == 0, result.output
    statuses = [json.loads(line)["status"] for line in result.output.strip().splitlines()]
    assert statuses == ["added", "duplicate", "unsupported"]
    listed = json.loads(CliRunner().invoke(cli, ["email", "list"]).output)
    assert listed[0]["subject"] == "Re: Invoice template for March"


def test_invite_text_goes_above_the_transcript(tmp_path):
    from ownscribe.meeting_info import update_info
    from ownscribe.pipeline import with_invite

    assert with_invite(tmp_path, "Me: hi") == "Me: hi"
    update_info(tmp_path, invite="Agenda: cutover window, test plan sign-off")
    text = with_invite(tmp_path, "Me: hi")
    assert text.startswith("Calendar invite") and "cutover window" in text and text.endswith("Me: hi")
