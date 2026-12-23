from __future__ import annotations

import contextlib
import os
import time
from email.utils import formatdate

from ownscribe.emails import all_emails
from ownscribe.mail_sync import file_unsorted, read_emlx, read_unsorted, skip_unsorted, sync

SENT = formatdate(time.time() - 2 * 86400)


def _eml(mid, subject, sender, to, body="Can you send the plan?", extra="", sent=SENT):
    return (f"Message-ID: <{mid}>\nSubject: {subject}\nFrom: {sender}\nTo: {to}\n"
            f"Date: {sent}\n{extra}Content-Type: text/plain\n\n{body}\n").encode()


def _put(root, mailbox, n, raw):
    folder = root / "V10" / "ACCOUNT" / f"{mailbox}.mbox" / "UUID" / "Data" / "Messages"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"{n}.emlx"
    path.write_bytes(str(len(raw)).encode() + b"\n" + raw + b"<?xml version='1.0'?><plist></plist>")
    return path


def test_read_emlx(tmp_path):
    raw = _eml("a@x", "Hi", "a@x.com", "b@y.com")
    assert read_emlx(_put(tmp_path, "Inbox", 1, raw)) == raw


def test_sync_files_by_keyword_thread_and_domain(tmp_path):
    mail, out = tmp_path / "Mail", tmp_path / "notes"
    rules = [("Tela", ["tela"]), ("Kelo", [])]
    _put(mail, "Inbox", 1, _eml("1@t", "Tela cutover plan", "Anton <anton@telacanada.com>", "me@acme.test"))
    _put(mail, "Inbox", 2, _eml("2@t", "RE: Tela cutover plan", "Ali <ali@acme.test>", "me@acme.test",
                                extra="In-Reply-To: <1@t>\nReferences: <1@t>\n"))
    _put(mail, "Inbox", 3, _eml("3@t", "Firewall rules", "Anton <anton@telacanada.com>",
                                "me@acme.test, Corey <corey@telacanada.com>"))
    _put(mail, "Inbox", 4, _eml("4@t", "Lunch?", "Friend <pal@gmail.com>", "me@acme.test"))
    _put(mail, "Inbox", 5, _eml("5@t", "Automatic reply: Tela", "Linda <l@acme.test>", "me@acme.test"))
    _put(mail, "Junk", 6, _eml("6@t", "Tela prize", "x@spam.com", "me@acme.test"))
    _put(mail, "Sent Items", 7, _eml("7@t", "Kelo sync", "Me <me@acme.test>", "dev@kelo.example"))
    state = tmp_path / "state.json"
    result = sync(out, days=30, root=mail, state_path=state, rules=rules)
    by_subject = {r["subject"]: (r["project"], r["reason"], r["status"]) for r in result["filed"]}
    assert by_subject["Tela cutover plan"] == ("Tela", "keyword", "added")
    assert by_subject["RE: Tela cutover plan"] == ("Tela", "thread", "updated")
    assert by_subject["Kelo sync"] == ("Kelo", "keyword", "added")
    assert "Tela prize" not in by_subject and "Lunch?" not in by_subject
    assert result["skipped"].get("automatic") == 1
    assert result["unsorted"] >= 1
    # Firewall rules: telacanada.com was filed under Tela once only; not yet enough to go by.
    assert "Firewall rules" not in by_subject

    # A second Tela email from that domain makes the domain telling; new mail is picked up.
    _put(mail, "Inbox", 8, _eml("8@t", "Tela go-live", "Corey <corey@telacanada.com>", "me@acme.test"))
    later = _put(mail, "Inbox", 9, _eml("9@t", "Labels", "Anton <anton@telacanada.com>", "me@acme.test"))
    future = time.time() + 5
    for p in later.parent.glob("*.emlx"):
        if p.name in ("8.emlx", "9.emlx"):
            os.utime(p, (future, future))
    result = sync(out, root=mail, state_path=state, rules=rules)
    by_subject = {r["subject"]: (r["project"], r["reason"]) for r in result["filed"]}
    assert by_subject == {"Tela go-live": ("Tela", "keyword"), "Labels": ("Tela", "domain")}
    assert len(all_emails(out)) == 4  # the Tela thread, Kelo, Tela go-live and Labels


def test_no_access_is_reported(tmp_path, monkeypatch):
    mail = tmp_path / "Mail"
    mail.mkdir()

    def refuse(_):
        raise PermissionError

    monkeypatch.setattr("ownscribe.mail_sync.os.listdir", refuse)
    assert sync(tmp_path / "notes", root=mail, state_path=tmp_path / "s.json", rules=[])["error"] == "full_disk_access"


def test_dry_run_files_nothing(tmp_path):
    mail = tmp_path / "Mail"
    _put(mail, "Inbox", 1, _eml("1@t", "Tela plan", "s@telacanada.com", "me@acme.test"))
    result = sync(tmp_path / "notes", root=mail, state_path=tmp_path / "s.json", rules=[("Tela", [])],
                  dry_run=True, days=30)
    assert result["filed"][0]["status"] == "would file"
    assert all_emails(tmp_path / "notes") == []

def _now_eml(mid, subject, sender, to, body="Can you send the plan?", extra=""):
    return _eml(mid, subject, sender, to, body, extra, sent=formatdate())


def test_unsorted_emails_wait_in_the_inbox_and_teach_the_next(tmp_path):
    mail, out, state = tmp_path / "Mail", tmp_path / "notes", tmp_path / "state.json"
    to = "me@acme.test"
    _put(mail, "Sent Items", 1, _now_eml("0@t", "Hi", "Me <me@acme.test>", "someone@else.com"))
    for i, (subject, sender, whom) in enumerate([
        ("Firewall rules", "Anton <anton@tela.example>", to), ("RE: Firewall rules", "Ali <ali@tela.example>", to),
        ("Rack layout", "Anton <anton@tela.example>", to), ("Copied in", "Bob <bob@other.com>", "x@y.com"),
        ("Offers", "Shop <sales@shop.com>", to), ("Cable plan", "Anton <anton@tela.example>", to)], 1):
        extra = "References: <1@t>\n" if subject.startswith("RE") else ""
        _put(mail, "Inbox", i + 1, _now_eml(f"{i}@t", subject, sender, whom, extra=extra))
    result = sync(out, root=mail, state_path=state, rules=[])
    rows = read_unsorted(out)["emails"]
    subjects = {r["subject"] for r in rows}
    # One per thread; not what you sent or were only copied on.
    assert {"Rack layout", "Offers", "Cable plan"} < subjects and len(rows) == 4 and "Copied in" not in subjects
    assert result["waiting"] == 4 and result["filed"] == []

    offers = next(r["id"] for r in rows if r["subject"] == "Offers")
    assert skip_unsorted(out, [offers], sender=True) == 1
    ids = [r["id"] for r in read_unsorted(out)["emails"] if r["subject"] != "Cable plan"]
    assert [r["status"] for r in file_unsorted(out, ids, "Tela")] == ["added", "added"]
    # The one left goes the same way by itself.
    result = sync(out, root=mail, state_path=state, rules=[])
    assert [(r["subject"], r["project"], r["reason"]) for r in result["filed"]
            if r["subject"] == "Cable plan"] == [("Cable plan", "Tela", "domain")]
    assert "Offers" not in {r["subject"] for r in read_unsorted(out)["emails"]}


def test_mail_arriving_during_a_sync_is_not_skipped(tmp_path, monkeypatch):
    mail, out, state = tmp_path / "Mail", tmp_path / "notes", tmp_path / "state.json"
    rules = [("Tela", ["tela"])]
    first = _put(mail, "Inbox", 1, _eml("1@t", "Tela plan", "S <s@tela.example>", "me@acme.test"))
    start = time.time()
    os.utime(first, (start - 500, start - 500))
    clock = [start]
    monkeypatch.setattr("ownscribe.mail_sync.time.time", lambda: clock[0])

    def slow(*args, **kwargs):  # finding commitments takes five minutes; one more arrives meanwhile
        clock[0] = start + 300
        late = _put(mail, "Inbox", 2, _eml("2@t", "Tela labels", "S <s@tela.example>", "me@acme.test"))
        os.utime(late, (start + 100, start + 100))
        return {"status": "added", "folder": str(tmp_path), "items": 0}

    with monkeypatch.context() as m:
        m.setattr("ownscribe.mail_sync._import", slow)
        sync(out, root=mail, state_path=state, rules=rules)
    assert "Tela labels" in {r["subject"] for r in sync(out, root=mail, state_path=state, rules=rules)["filed"]}


def test_one_email_that_fails_does_not_stop_the_rest(tmp_path, monkeypatch):
    from ownscribe import mail_sync

    mail, out, state = tmp_path / "Mail", tmp_path / "notes", tmp_path / "state.json"
    rules = [("Tela", ["tela"])]
    for n, subject in enumerate(("Tela plan", "Tela labels", "Tela go-live"), 1):
        _put(mail, "Inbox", n, _eml(f"{n}@t", subject, "S <s@tela.example>", "me@acme.test"))
    real, broken = mail_sync._import, [True]

    def flaky(output_dir, raw, *args):
        if broken[0] and b"Tela labels" in raw:
            raise OSError("No space left on device")
        return real(output_dir, raw, *args)

    monkeypatch.setattr(mail_sync, "_import", flaky)
    result = sync(out, days=30, root=mail, state_path=state, rules=rules)
    assert {r["subject"] for r in result["filed"]} == {"Tela plan", "Tela go-live"} and result["skipped"]["failed"] == 1
    broken[0] = False
    assert [r["subject"] for r in sync(out, root=mail, state_path=state, rules=rules)["filed"]] == ["Tela labels"]
    assert sync(out, root=mail, state_path=state, rules=rules)["filed"] == []


def test_emails_saved_in_the_same_moment_all_get_filed(tmp_path):
    mail, out, state = tmp_path / "Mail", tmp_path / "notes", tmp_path / "state.json"
    when = time.time() - 100
    for n in range(1, 6):
        path = _put(mail, "Inbox", n, _eml(f"{n}@t", f"Tela item {n}", "S <s@tela.example>", "me@acme.test"))
        os.utime(path, (when, when))
    filed = 0
    for _ in range(3):
        filed += len(sync(out, root=mail, state_path=state, rules=[("Tela", ["tela"])], limit=2)["filed"])
    assert filed == 5


def test_only_one_sync_at_a_time_and_odd_state_is_survived(tmp_path):
    from ownscribe.mail_sync import _only_one

    mail, out, state = tmp_path / "Mail", tmp_path / "notes", tmp_path / "state.json"
    _put(mail, "Inbox", 1, _eml("1@t", "Tela plan", "S <s@tela.example>", "me@acme.test"))
    with _only_one(state) as mine:
        assert mine
        assert sync(out, root=mail, state_path=state, rules=[("Tela", ["tela"])])["busy"]
    for odd in ('{"last": "soon"}', '{"last": 99999999999}'):
        state.write_text(odd)
        sync(out, root=mail, state_path=state, rules=[("Tela", ["tela"])])
    assert len(all_emails(out)) == 1


def _ago(days):
    return formatdate(time.time() - days * 86400)


def test_only_emails_sent_in_the_last_days_however_new_the_files_are(tmp_path):
    mail, out, state = tmp_path / "Mail", tmp_path / "notes", tmp_path / "state.json"
    rules = [("Tela", ["tela"])]
    for n, days in enumerate([1, 6, 20, 100, 2000]):  # Mail just downloaded them all
        _put(mail, "Inbox", n, _eml(f"{n}@t", f"Tela {days}", "s@tela.example", "me@acme.test", sent=_ago(days)))
    _put(mail, "Inbox", 9, _eml("9@t", "Tela undated", "s@tela.example", "me@acme.test", sent="sometime"))
    result = sync(out, days=7, root=mail, state_path=state, rules=rules)
    assert {r["subject"] for r in result["filed"]} == {"Tela 1", "Tela 6", "Tela undated"}
    assert result["skipped"]["old"] == 3 and result["left"] == 0
    assert sync(out, days=7, root=mail, state_path=state, rules=rules)["filed"] == []

    # A longer limit goes back for the ones it now covers, a shorter one files nothing; 0 is no limit.
    for path in mail.rglob("*.emlx"):
        os.utime(path, (time.time() - 600, time.time() - 600))
    assert [r["subject"] for r in sync(out, days=30, root=mail, state_path=state, rules=rules)["filed"]] == ["Tela 20"]
    assert sync(out, days=2, root=mail, state_path=state, rules=rules)["filed"] == []
    result = sync(out, days=0, root=mail, state_path=state, rules=rules)
    assert {r["subject"] for r in result["filed"]} == {"Tela 100", "Tela 2000"}


def test_old_emails_are_passed_over_without_using_up_the_run(tmp_path):
    mail, out = tmp_path / "Mail", tmp_path / "notes"
    now = time.time()
    for n in range(60):
        path = _put(mail, "Inbox", n, _eml(f"{n}@t", f"Tela old {n}", "s@tela.example", "me@acme.test", sent=_ago(400)))
        os.utime(path, (now - 1000 + n, now - 1000 + n))
    path = _put(mail, "Inbox", 99, _eml("99@t", "Tela new", "s@tela.example", "me@acme.test"))
    os.utime(path, (now - 5, now - 5))
    result = sync(out, days=30, limit=2, root=mail, state_path=tmp_path / "s.json", rules=[("Tela", [])])
    assert [r["subject"] for r in result["filed"]] == ["Tela new"]


def test_a_run_that_is_stopped_carries_on_where_it_was(tmp_path, monkeypatch):
    from ownscribe import mail_sync

    mail, out, state = tmp_path / "Mail", tmp_path / "notes", tmp_path / "state.json"
    now = time.time()
    for n in range(4):
        path = _put(mail, "Inbox", n, _eml(f"{n}@t", f"Tela {n}", "s@tela.example", "me@acme.test"))
        os.utime(path, (now - 100 + n, now - 100 + n))
    real, seen = mail_sync._import, []

    def stopped(out_dir, raw, *args):
        seen.append(raw)
        if len(seen) == 3:
            raise KeyboardInterrupt
        return real(out_dir, raw, *args)

    monkeypatch.setattr(mail_sync, "_import", stopped)
    with contextlib.suppress(KeyboardInterrupt):
        sync(out, root=mail, state_path=state, rules=[("Tela", [])])
    monkeypatch.setattr(mail_sync, "_import", real)
    result = sync(out, root=mail, state_path=state, rules=[("Tela", [])])
    assert [r["subject"] for r in result["filed"]] == ["Tela 2", "Tela 3"]
    assert result["skipped"] == {"duplicate": 1}  # only the last one filed is looked at again


def test_headers_longer_than_the_first_read(tmp_path):
    from ownscribe.mail_sync import read_headers

    extra = "".join(f"X-Filler-{n}: {'x' * 70}\n" for n in range(400))
    raw = extra.encode() + _eml("a@x", "Hi", "a@x.com", "b@y.com")
    assert read_headers(_put(tmp_path, "Inbox", 1, raw))["Date"] == SENT
