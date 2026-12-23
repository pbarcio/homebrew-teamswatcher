from __future__ import annotations

import json
from pathlib import Path

import pytest

from ownscribe.actions import read_actions
from ownscribe.commitments import all_commitments
from ownscribe.emails import (
    ADDED,
    COPY,
    DUPLICATE,
    OLDER,
    UPDATED,
    all_emails,
    import_email,
    new_text,
    parse_email,
    thread_subject,
)

EML = """From: Priya Shah <priya@northwind.example>
To: Robin Hale <robin@contoso.example>
Subject: Re: Invoice template for March
Date: Tue, 03 Mar 2026 08:47:00 -0500
Message-ID: <{mid}@northwind.example>
In-Reply-To: <abc@contoso.example>
Content-Type: text/plain; charset=utf-8

Hi Robin,

Draft attached. I'll send the final version by Friday once Dana has looked at it.

Thanks,
Priya

On Mon, Mar 2, 2026 at 5:00 PM Robin Hale wrote:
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
    assert email.to == ["Robin Hale"]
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
    # A newer email in the same thread (same In-Reply-To): updates the thread's folder.
    newer = import_email(notes, _write(source, "d.eml", mid="m3", body_extra="Also, the PO is approved.\n\n"))
    assert newer["status"] == UPDATED and newer["folder"] == first["folder"]
    assert len(all_emails(notes)) == 1
    folder = all_emails(notes)[0][0]
    info = json.loads((folder / "email.json").read_text())
    assert info["project"] == "Northwind" and info["versions"] == 2 and info["message_id"] == "m3@northwind.example"
    assert "PO is approved" in (folder / "message.eml").read_text()
    assert len(list((folder / "earlier").glob("*.eml"))) == 1
    # Either message of the thread again: skipped as the same email.
    assert import_email(notes, _write(source, "e.eml"))["status"] == DUPLICATE
    # The original stays where it was.
    assert (source / "a.eml").exists()


def test_commitments_from_an_email(tmp_path):
    notes = tmp_path / "notes"
    model = FakeModel(json.dumps({"items": [
        {"task": "Send the final invoice template", "owner": "Priya", "due": "Friday", "due_date": "2026-03-06"},
        {"task": "", "owner": None, "due": None, "due_date": None},
    ]}))
    result = import_email(notes, _write(tmp_path, "a.eml"), project="Northwind", summarizer=model, me="Robin")
    assert result["items"] == 1
    assert "billing run" not in model.prompts[0]
    items = read_actions(result["folder"])
    assert items[0].owner == "Priya" and items[0].due_date == "2026-03-06"
    rows = all_commitments(notes, "Robin", projects={})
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


def test_older_email_of_a_thread_is_skipped(tmp_path):
    notes = tmp_path / "notes"
    later = tmp_path / "later.eml"
    later.write_text(EML.format(mid="m9").replace("Tue, 03 Mar 2026", "Thu, 05 Mar 2026")
                     .replace("Draft attached.", "Final version attached."))
    assert import_email(notes, later)["status"] == ADDED
    assert import_email(notes, _write(tmp_path, "a.eml"))["status"] == OLDER


def test_thread_found_by_subject_and_people(tmp_path):
    notes = tmp_path / "notes"
    one = EML.format(mid="x1").replace("In-Reply-To: <abc@contoso.example>\n", "")
    two = (EML.format(mid="x2").replace("In-Reply-To: <abc@contoso.example>\n", "")
           .replace("Draft attached.", "Here is the final.").replace("Tue, 03 Mar", "Wed, 04 Mar"))
    (tmp_path / "1.eml").write_text(one)
    (tmp_path / "2.eml").write_text(two)
    assert import_email(notes, tmp_path / "1.eml")["status"] == ADDED
    assert import_email(notes, tmp_path / "2.eml")["status"] == UPDATED


def test_commitments_kept_when_a_thread_updates(tmp_path):
    notes = tmp_path / "notes"
    first = FakeModel(json.dumps({"items": [{"task": "Send the template", "owner": "Priya", "due": None,
                                             "due_date": None}]}))
    folder = import_email(notes, _write(tmp_path, "a.eml"), summarizer=first, me="Robin")["folder"]
    from ownscribe.commitments import update

    update(folder, read_actions(folder)[0].id, done=True)
    second = FakeModel(json.dumps({"items": [{"task": "Approve the PO", "owner": "Robin", "due": None,
                                              "due_date": None}]}))
    result = import_email(notes, _write(tmp_path, "b.eml", mid="m2", body_extra="Please approve the PO.\n\n"),
                          summarizer=second, me="Robin")
    assert result["status"] == UPDATED and result["items"] == 1
    items = {i.text: i for i in read_actions(folder)}
    assert items["Send the template"].done and "Approve the PO" in items


def test_show_email_is_safe_to_display(tmp_path):
    from ownscribe.emails import save_attachment, show_email

    eml = tmp_path / "h.eml"
    eml.write_bytes(b"""From: Dana <dana@x.example>
To: Robin <p@c.example>
Subject: Plan
Date: Tue, 03 Mar 2026 08:47:00 -0500
Message-ID: <h1@x.example>
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="B"

--B
Content-Type: text/html; charset=utf-8

<html><body onload="evil()"><p>Hello <b>Robin</b></p><script>alert(1)</script>
<img src="https://tracker.example/p.gif"><a href="https://example.com/doc">doc</a></body></html>
--B
Content-Type: text/plain; name="notes.txt"
Content-Disposition: attachment; filename="notes.txt"

cutover notes
--B--
""")
    folder = import_email(tmp_path / "notes", eml)["folder"]
    shown = show_email(folder)
    html = shown["html"]
    assert "<b>Robin</b>" in html and "alert(1)" not in html and "onload" not in html
    assert "tracker.example" not in html and 'href="https://example.com/doc"' in html
    assert shown["attachments"] == [{"name": "notes.txt", "size": 13, "type": "text/plain"}]
    saved = save_attachment(folder, "notes.txt", tmp_path)
    assert saved.read_text() == "cutover notes"


# -- When things go wrong --------------------------------------------------------------------


class BrokenModel(FakeModel):
    def chat(self, *args, **kwargs):
        raise RuntimeError("out of memory")


def test_commitments_missed_are_listed_later(tmp_path):
    from ownscribe.emails import MISSED_TRIES, list_missed, read_info

    notes = tmp_path / "notes"
    result = import_email(notes, _write(tmp_path, "a.eml"), project="Northwind", summarizer=BrokenModel(""), me="Me")
    folder = result["folder"]
    assert result["status"] == ADDED and result["items"] == 0  # filed all the same
    assert read_info(folder)["commitments_missed"] == 1 and read_info(folder)["project"] == "Northwind"
    good = FakeModel(json.dumps({"items": [{"task": "Send the template", "owner": "Priya"}]}))
    assert list_missed(notes, good) == 1
    assert [i.text for i in read_actions(folder)] == ["Send the template"]
    assert "commitments_missed" not in read_info(folder) and list_missed(notes, good) == 0
    # One the model never manages isn't tried for ever.
    other = import_email(tmp_path / "more", _write(tmp_path, "z.eml"), summarizer=BrokenModel(""), me="Me")["folder"]
    for _ in range(MISSED_TRIES + 2):
        list_missed(tmp_path / "more", BrokenModel(""))
    assert read_info(other)["commitments_missed"] == MISSED_TRIES


def test_times_are_compared_across_time_zones(tmp_path):
    notes, late = tmp_path / "notes", "Mon, 21 Dec 2026 09:00:00 -0800"  # 17:00 UTC
    early = "Mon, 21 Dec 2026 15:00:00 +0000"
    raw = EML.format(mid="m1")
    old_date = next(line for line in raw.splitlines() if line.startswith("Date:"))
    (tmp_path / "a.eml").write_text(raw.replace(old_date, f"Date: {early}"))
    folder = import_email(notes, tmp_path / "a.eml")["folder"]
    (tmp_path / "b.eml").write_text(EML.format(mid="m2").replace(old_date, f"Date: {late}")
                                    .replace("Thanks,", "One more thing.\n\nThanks,"))
    result = import_email(notes, tmp_path / "b.eml")
    assert result["status"] == UPDATED and result["folder"] == folder
    # As text, "09:00-08:00" sorts before "15:00+00:00".
    assert "09:00" in json.loads((Path(folder) / "email.json").read_text())["sent"]


def test_a_full_disk_leaves_the_thread_as_it_was(tmp_path, monkeypatch):
    notes = tmp_path / "notes"
    folder = Path(import_email(notes, _write(tmp_path, "a.eml"))["folder"])
    before = (folder / "message.eml").read_bytes()

    def full(*args, **kwargs):
        raise OSError("No space left on device")

    monkeypatch.setattr("ownscribe.emails.shutil.copyfile", full)
    with pytest.raises(OSError):
        import_email(notes, _write(tmp_path, "b.eml", mid="m2", body_extra="More.\n\n"))
    assert (folder / "message.eml").read_bytes() == before
