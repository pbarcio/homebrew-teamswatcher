"""Keep up with Apple Mail: file new emails under their projects, on this Mac.

Reads the copies Apple Mail keeps (~/Library/Mail, .emlx files: needs Full Disk Access for the
app that runs this) and files the ones that belong to a project, the same way as dragging
them in. An email goes to a project when, in order:

1. it continues a thread already filed (the thread is updated);
2. a project's keywords (or its name) are in the subject, as for meetings;
3. its other company's domain has only ever been filed under one project ("telacanada.com");
4. the people on it have only ever been filed under one project.

Only emails sent in the last *days* days are looked at, whenever Mail saved them: adding an
account to Mail downloads years of them at once. Anything else sent to you is listed in
``.emails/unsorted.json`` for the Inbox: file it there in one click, and similar ones go the same
way next time. It drops off by itself after two weeks.
Nothing is filed without a reason, and the reason is reported.
Automatic replies, no-reply senders and mailing lists are skipped. Nothing is sent anywhere,
and Mail's own files are never changed.
"""

from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import logging
import os
import re
import tempfile
import time
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta
from email import policy
from email.message import Message
from email.parser import BytesHeaderParser
from email.utils import getaddresses, parsedate_to_datetime
from pathlib import Path

from ownscribe.files import write_json

MAIL_ROOT = Path.home() / "Library" / "Mail"
STATE_FILE = Path.home() / ".config" / "ownscribe" / "mail_sync.json"
#: An email that can't be filed is tried again on this many runs.
FILE_TRIES = 3
#: A run stops here even with more to do, and the next one carries on: TeamsWatcher stops one after an hour.
RUN_SECONDS = 40 * 60
#: How many of your newest sent emails are read for your own addresses.
SENT_READ = 300

logger = logging.getLogger(__name__)

#: Mailboxes never read.
_SKIP_MAILBOXES = re.compile(
    r"^(junk|junk e-?mail|spam|bulk mail|deleted items|deleted messages|trash|bin|drafts|outbox|"
    r"rss|notes|conversation history|sync issues.*|calendar|contacts|tasks|journal)$",
    re.I,
)
_NO_REPLY = re.compile(r"(no-?reply|do-?not-?reply|mailer-daemon|postmaster|notifications?@)", re.I)
_AUTO_SUBJECT = re.compile(r"^(automatic reply|auto(matic)?[- ]?reply|out of (the )?office|accepted:|declined:|"
                           r"tentative:|canceled:|cancelled:|updated invitation|invitation:)", re.I)
#: Webmail and consumer domains say nothing about a project.
_PUBLIC_DOMAINS = {"gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "live.com", "icloud.com",
                   "me.com", "mac.com", "yahoo.com", "aol.com", "proton.me", "protonmail.com", "msn.com"}


@dataclass
class Decision:
    project: str
    reason: str  # "thread", "keyword", "domain", "people"


# -- Reading Mail's store ----------------------------------------------------------------


def read_emlx(path: Path) -> bytes:
    """The raw message in an .emlx file: a byte count on the first line, then the message."""
    data = Path(path).read_bytes()
    newline = data.find(b"\n")
    if newline <= 0:
        return data
    try:
        length = int(data[:newline].strip())
    except ValueError:
        return data
    return data[newline + 1 : newline + 1 + length]


def read_headers(path: Path) -> Message:
    """An .emlx file's headers, without reading the rest: most emails are looked at only this far."""
    with open(path, "rb") as f:
        head = f.read(16 * 1024)
        if not re.search(rb"\r?\n\r?\n", head):  # unusually long headers
            head += f.read(256 * 1024)
    first = head.find(b"\n")
    end = re.search(rb"\r?\n\r?\n", head)
    return BytesHeaderParser(policy=policy.compat32).parsebytes(head[first + 1 : end.end() if end else len(head)])


def _sent(headers: Message) -> datetime | None:
    try:
        when = parsedate_to_datetime(str(headers["Date"]))
    except (TypeError, ValueError):
        return None
    return when if when.tzinfo else when.astimezone()


def _too_old(sent: datetime | None, cutoff: float) -> bool:
    """Sent before *cutoff*. One without a readable date isn't: better one too many than one missed."""
    if not cutoff or sent is None:
        return False
    try:
        return sent.timestamp() < cutoff
    except (OverflowError, OSError, ValueError):  # a date from the year 1, say
        return True


def _mailbox_names(path: Path, root: Path) -> list[str]:
    return [p[: -len(".mbox")] for p in path.relative_to(root).parts if p.endswith(".mbox")]


def new_messages(root: Path, since: float) -> list[tuple[float, Path]]:
    """(modified time, path) of .emlx files changed after *since*, oldest first, outside junk,
    trash, drafts and the like. Raises PermissionError without access to Mail's folder."""
    if not root.exists():
        return []
    os.listdir(root)  # PermissionError here: no Full Disk Access
    found: list[tuple[float, Path]] = []
    for version in sorted(root.glob("V[0-9]*")):
        for dirpath, dirnames, filenames in os.walk(version):
            here = Path(dirpath)
            dirnames[:] = [d for d in dirnames
                           if not (d.endswith(".mbox") and _SKIP_MAILBOXES.match(d[: -len(".mbox")]))]
            if here.name != "Messages":
                continue
            for name in filenames:
                if not name.endswith(".emlx"):
                    continue
                path = here / name
                try:
                    mtime = path.stat().st_mtime
                except OSError:
                    continue
                if mtime > since:
                    found.append((mtime, path))
    found.sort()
    return found


# -- Deciding the project ------------------------------------------------------------------


def _domain(address: str) -> str:
    return address.rsplit("@", 1)[-1].lower() if "@" in address else ""


class Sorter:
    """What filed emails say about which addresses and domains go with which project."""

    def __init__(self, filed: list[tuple[Path, dict]], rules: list[tuple[str, list[str]]],
                 my_addresses: set[str] | None = None) -> None:
        self.filed = filed
        self.rules = rules
        by_domain: dict[str, Counter] = defaultdict(Counter)
        by_address: dict[str, Counter] = defaultdict(Counter)
        for _, info in filed:
            project = (info.get("project") or "").strip()
            if not project:
                continue
            for address in info.get("addresses") or []:
                address = address.lower()
                by_address[address][project] += 1
                if _domain(address):
                    by_domain[_domain(address)][project] += 1
        # Your own company's domain is on emails of many projects: it says nothing.
        mine = {d for d, c in by_domain.items() if len(c) >= 3}
        mine |= {_domain(a) for a in (my_addresses or set())}
        self.own_domains = mine | _PUBLIC_DOMAINS
        self.my_addresses = {a.lower() for a in (my_addresses or set())}
        self.by_domain = {d: c for d, c in by_domain.items() if d not in self.own_domains}
        self.by_address = {a: c for a, c in by_address.items() if a not in self.my_addresses}

    @staticmethod
    def _only(counter: Counter, at_least: int = 2) -> str:
        """The project, when (nearly) all of *counter* is one project, seen at least twice."""
        if not counter:
            return ""
        project, n = counter.most_common(1)[0]
        return project if n >= at_least and n >= 0.85 * sum(counter.values()) else ""

    def decide(self, email) -> Decision | None:
        from ownscribe.emails import _same_thread
        from ownscribe.projects import match_rules

        for _, info in self.filed:
            if _same_thread(email, info):
                return Decision(info.get("project") or "", "thread")
        project = match_rules(email.subject, self.rules)
        if project:
            return Decision(project, "keyword")
        others = [a.lower() for a in email.addresses if a.lower() not in self.my_addresses]
        domains = Counter()
        for d in {_domain(a) for a in others}:
            project = self._only(self.by_domain.get(d, Counter()))
            if project:
                domains[project] += 1
        if len(domains) == 1:
            return Decision(next(iter(domains)), "domain")
        people = Counter()
        for address in others:
            project = self._only(self.by_address.get(address, Counter()))
            if project:
                people[project] += 1
        if people:
            (project, n), *rest = people.most_common()
            if n >= 2 and (not rest or rest[0][1] * 2 <= n):
                return Decision(project, "people")
        return None


def skip_reason(raw: bytes, email) -> str:
    """Why an email isn't worth filing ("" when it is): automatic replies, lists, no-reply senders."""
    head = raw[:20000].decode("utf-8", "replace").lower()
    if re.search(r"^auto-submitted:\s*auto-", head, re.M) or re.search(r"^precedence:\s*(bulk|list|junk)", head, re.M):
        return "automatic"
    if re.search(r"^list-(id|unsubscribe):", head, re.M):
        return "list"
    if _NO_REPLY.search(email.sender_address or ""):
        return "no-reply"
    if _AUTO_SUBJECT.match(email.subject or ""):
        return "automatic"
    return ""


# -- Emails with no project yet: the Inbox -------------------------------------------------

UNSORTED_FILE = "unsorted.json"
UNSORTED_DAYS, UNSORTED_MAX = 14, 60


def _unsorted_path(output_dir: Path) -> Path:
    from ownscribe.emails import emails_folder

    return emails_folder(output_dir) / UNSORTED_FILE


def read_unsorted(output_dir: Path) -> dict:
    """{"emails": [...newest first], "ignored": [addresses never listed]}."""
    data = _load_state(_unsorted_path(output_dir))
    return {"emails": [e for e in data.get("emails") or [] if isinstance(e, dict)],
            "ignored": [str(a) for a in data.get("ignored") or []]}


def _write_unsorted(output_dir: Path, data: dict) -> None:
    path = _unsorted_path(output_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    write_json(path, data)


def _entry(path: Path, email) -> dict:
    key = email.message_id or str(path)
    return {
        "id": hashlib.sha256(key.encode()).hexdigest()[:12], "path": str(path), "subject": email.subject,
        "from": email.sender, "from_address": email.sender_address, "to": email.to[:8],
        "sent": email.sent.astimezone().isoformat(timespec="minutes") if email.sent else None,
        "preview": " ".join(email.body.split())[:240], "addresses": email.addresses,
        "thread_ids": sorted(email.thread_ids),
    }


@dataclass
class _Known:
    """An unsorted entry, as much of an email as Sorter.decide needs."""

    subject: str
    addresses: list[str]
    thread_ids: set[str]


def _merge_unsorted(output_dir: Path, new: list[dict], drop: set[str]) -> int:
    """Adds *new*, one per thread (the latest), without *drop* and old ones. Returns how many are left."""
    data = read_unsorted(output_dir)
    ignored = set(data["ignored"])
    cutoff = (datetime.now().astimezone() - timedelta(days=UNSORTED_DAYS)).isoformat()
    rows = sorted([*data["emails"], *new], key=lambda e: e.get("sent") or "", reverse=True)
    kept: list[dict] = []
    threads: set[str] = set()
    for row in rows:
        ids = set(row.get("thread_ids") or [])
        if row.get("id") in drop or (row.get("sent") or "") < cutoff or row.get("from_address") in ignored \
                or ids & threads or not os.path.exists(row.get("path") or ""):
            continue
        threads |= ids
        kept.append(row)
    kept = kept[:UNSORTED_MAX]
    if kept != data["emails"]:
        _write_unsorted(output_dir, {"emails": kept, "ignored": data["ignored"]})
    return len(kept)


def file_unsorted(output_dir: Path, ids: list[str], project: str, summarizer=None, me: str = "Me") -> list[dict]:
    """Files unsorted emails under *project*, as if dragged in."""
    from ownscribe.corrections import load

    rows = {e.get("id"): e for e in read_unsorted(output_dir)["emails"]}
    learned = load(output_dir) if summarizer is not None else None
    out, handled = [], set()
    for i in ids:
        row = rows.get(i)
        if row is None:
            continue
        try:
            out.append(_import(output_dir, read_emlx(Path(row["path"])), project, summarizer, me, learned))
            handled.add(i)
        except OSError as exc:  # moved or deleted in Mail since
            out.append({"status": "failed", "subject": row.get("subject"), "error": str(exc), "items": 0})
    _merge_unsorted(output_dir, [], handled)
    return out


def skip_unsorted(output_dir: Path, ids: list[str], sender: bool = False) -> int:
    """Takes emails off the list; with *sender*, never lists that address again."""
    data = read_unsorted(output_dir)
    gone = [e for e in data["emails"] if e.get("id") in ids]
    ignored = set(data["ignored"])
    if sender:
        ignored |= {e["from_address"] for e in gone if e.get("from_address")}
    left = [e for e in data["emails"] if e.get("id") not in ids and e.get("from_address") not in ignored]
    _write_unsorted(output_dir, {"emails": left, "ignored": sorted(ignored)})
    return len(data["emails"]) - len(left)


# -- Syncing -----------------------------------------------------------------------------


def _load_state(path: Path) -> dict:
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _save_state(path: Path, state: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    write_json(path, state)


def _import(output_dir: Path, raw: bytes, project: str | None, summarizer, me: str, learned, filed=None) -> dict:
    from ownscribe.emails import import_email

    with tempfile.NamedTemporaryFile(suffix=".eml", delete=False) as tmp:
        tmp.write(raw)
    try:
        return import_email(output_dir, Path(tmp.name), project=project or None, summarizer=summarizer, me=me,
                            learned=learned, filed=filed)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


@contextlib.contextmanager
def _only_one(state_path: Path):
    """Yields False when another sync is running (TeamsWatcher was restarted during one)."""
    state_path.parent.mkdir(parents=True, exist_ok=True)
    with open(state_path.with_suffix(".lock"), "a") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            yield False
            return
        except OSError:  # no locks on this disk
            pass
        yield True


def sync(output_dir: Path, *, state_path: Path | None = None, **options) -> dict:
    """Files new emails from Apple Mail under their projects (see _sync), one run at a time."""
    state_path = state_path or STATE_FILE
    with _only_one(state_path) as mine:
        if not mine:
            return {"filed": [], "skipped": {}, "unsorted": 0, "left": 0,
                    "waiting": len(read_unsorted(output_dir)["emails"]), "busy": True}
        return _sync(output_dir, state_path=state_path, **options)


def _since(state: dict, days: int, now: float) -> float:
    """Files saved after this are looked at: since the last run, and never from before *days* ago (what
    was saved then was sent earlier still). With more days than last time, back to the new limit."""
    first = now - days * 86400 if days else 0.0
    try:
        last = float(state.get("last") or 0)
    except (TypeError, ValueError):
        last = 0.0
    before = state.get("days")
    if last <= 0 or (isinstance(before, int) and before and (not days or days > before)):
        return first
    return max(min(last, now), first)


def _sync(output_dir: Path, *, state_path: Path, summarizer=None, me: str = "Me", days: int = 30, limit: int = 40,
          dry_run: bool = False, root: Path | None = None,
          rules: list[tuple[str, list[str]]] | None = None, my_addresses: set[str] | None = None) -> dict:
    """Files emails sent in the last *days* days (0: all of them), *limit* at a time.

    Returns what happened: {"filed": [...], "skipped": {reason: n}, "unsorted": n, "left": n}
    or {"error": ...}. An email that can't be filed (a full disk, say) is tried again next time."""
    from ownscribe.corrections import load as load_corrections
    from ownscribe.emails import ADDED, UPDATED, all_emails, list_missed, parse_email, read_info
    from ownscribe.projects import load_rules

    root = root or MAIL_ROOT
    state = _load_state(state_path)
    began = time.time()
    days = max(0, days)
    since = _since(state, days, began)
    cutoff = began - days * 86400 if days else 0.0
    try:
        pending = new_messages(root, since)
    except PermissionError:
        return {"error": "full_disk_access",
                "message": "TeamsWatcher needs Full Disk Access to read Mail's copies of your emails."}

    rules = load_rules() if rules is None else rules
    # Your own addresses: the senders of what's in your Sent mailboxes (remembered between runs).
    mine = {a.lower() for a in (state.get("me") or [])} | {a.lower() for a in (my_addresses or set())}
    listed = read_unsorted(output_dir)
    sent = [path for _, path in reversed(pending)
            if any(name.lower().startswith("sent") for name in _mailbox_names(path, root))]
    for path in sent[:SENT_READ]:
        try:
            mine |= {a.lower() for _, a in getaddresses([str(read_headers(path)["From"] or "")]) if a}
        except Exception:
            continue
    my_addresses = mine
    if summarizer is not None and not dry_run:
        list_missed(output_dir, summarizer, me)
    known = all_emails(output_dir)
    sorter = Sorter(known, rules, my_addresses)
    learned = load_corrections(output_dir) if summarizer is not None and pending else None
    # Couldn't be filed the last few times; each one tried again comes off.
    retry = {p: n for p, n in dict(state.get("retry") or {}).items() if n < FILE_TRIES and os.path.exists(p)}
    # Emails left unsorted before may have a home now: a new project, or ones like it filed since.
    again = [Path(e["path"]) for e in listed["emails"] if e.get("path") and sorter.decide(
        _Known(e.get("subject") or "", e.get("addresses") or [], set(e.get("thread_ids") or [])))]
    new_paths = {path for _, path in pending}
    again += [Path(p) for p in retry if Path(p) not in again]
    pending = [(since, path) for path in again if path.exists() and path not in new_paths] + pending
    unplaced: list[dict] = []
    placed: set[str] = set()
    filed: list[dict] = []
    skipped: Counter = Counter()
    unsorted = 0
    last = since
    done = 0

    def save(upto: float) -> int:
        state.update(me=sorted(mine), last=upto, retry=retry, days=days)
        waiting = _merge_unsorted(output_dir, unplaced, placed)
        _save_state(state_path, state)
        return waiting

    finished = since  # everything saved up to then is dealt with
    for mtime, path in pending:
        if mtime > last:
            if done >= limit or time.time() - began > RUN_SECONDS:  # ones saved at the same moment go
                break                                               # together: the next run starts after it
            finished = last
        last = max(last, mtime)
        tries = retry.pop(str(path), 0)
        try:
            if _too_old(_sent(read_headers(path)), cutoff):
                skipped["old"] += 1
                continue
            raw = read_emlx(path)
            email = parse_email(raw)
        except Exception:
            skipped["unreadable"] += 1
            continue
        reason = skip_reason(raw, email)
        if reason:
            skipped[reason] += 1
            continue
        decision = sorter.decide(email)
        if decision is None:
            unsorted += 1
            # The Inbox lists what was sent to you, not what you sent or were copied on.
            sent_to = {a.lower() for a in email.to_addresses}
            if (email.sender_address or "").lower() not in mine and (not mine or sent_to & mine):
                unplaced.append(_entry(path, email))
            continue
        if dry_run:
            filed.append({"subject": email.subject, "project": decision.project, "reason": decision.reason,
                          "status": "would file"})
            continue
        try:
            result = _import(output_dir, raw, decision.project, summarizer, me, learned, known)
        except Exception as exc:  # one that fails doesn't stop the rest
            logger.warning("Couldn't file %r: %s", email.subject, exc)
            retry[str(path)] = tries + 1
            skipped["failed"] += 1
            continue
        placed.add(_entry(path, email)["id"])
        if result["status"] in (ADDED, UPDATED):
            done += 1
            filed.append({"subject": email.subject, "project": decision.project, "reason": decision.reason,
                          "status": result["status"], "folder": result["folder"], "items": result.get("items", 0)})
            # Learn from it, reading only the one that changed.
            folder = Path(result["folder"])
            known = [(folder, read_info(folder)), *(pair for pair in known if pair[0] != folder)]
            sorter = Sorter(known, rules, my_addresses)
            save(finished)  # so a run that's stopped part-way isn't done over
        else:
            skipped[result["status"]] += 1
    left = sum(1 for mtime, _ in pending if mtime > last)
    waiting = len(listed["emails"])
    if not dry_run:
        # From when this run looked, not when it ended: finding commitments can take minutes, and
        # what arrived meanwhile is for the next run.
        waiting = save(last if left else max(last, began - 60))
    return {"filed": filed, "skipped": dict(skipped), "unsorted": unsorted, "left": left,
            "waiting": waiting}
