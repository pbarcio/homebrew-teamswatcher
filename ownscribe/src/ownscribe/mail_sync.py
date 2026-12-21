"""Keep up with Apple Mail: file new emails under their projects, on this Mac.

Reads the copies Apple Mail keeps (~/Library/Mail, .emlx files: needs Full Disk Access for the
app that runs this) and files the ones that belong to a project, the same way as dragging
them in. An email goes to a project when, in order:

1. it continues a thread already filed (the thread is updated);
2. a project's keywords (or its name) are in the subject, as for meetings;
3. its other company's domain has only ever been filed under one project ("telacanada.com");
4. the people on it have only ever been filed under one project.

Anything else is left alone: nothing is filed without a reason, and the reason is reported.
Automatic replies, no-reply senders and mailing lists are skipped. Nothing is sent anywhere,
and Mail's own files are never changed.
"""

from __future__ import annotations

import json
import os
import re
import tempfile
import time
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path

MAIL_ROOT = Path.home() / "Library" / "Mail"
STATE_FILE = Path.home() / ".config" / "ownscribe" / "mail_sync.json"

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


# -- Syncing -----------------------------------------------------------------------------


def _load_state(path: Path) -> dict:
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _save_state(path: Path, state: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(state, indent=2))


def sync(output_dir: Path, *, summarizer=None, me: str = "Me", days: int = 14, limit: int = 40,
         dry_run: bool = False, root: Path | None = None, state_path: Path | None = None,
         rules: list[tuple[str, list[str]]] | None = None, my_addresses: set[str] | None = None) -> dict:
    """Files new emails from Apple Mail under their projects. Returns what happened:
    {"filed": [...], "skipped": {reason: n}, "unsorted": n, "left": n} or {"error": ...}."""
    from ownscribe.emails import ADDED, UPDATED, all_emails, import_email, parse_email
    from ownscribe.projects import load_rules

    root = root or MAIL_ROOT
    state_path = state_path or STATE_FILE
    state = _load_state(state_path)
    since = float(state.get("last") or (time.time() - days * 86400))
    try:
        pending = new_messages(root, since)
    except PermissionError:
        return {"error": "full_disk_access",
                "message": "TeamsWatcher needs Full Disk Access to read Mail's copies of your emails."}

    rules = load_rules() if rules is None else rules
    # Your own addresses: the senders of what's in your Sent mailboxes (remembered between runs).
    mine = {a.lower() for a in (state.get("me") or [])} | {a.lower() for a in (my_addresses or set())}
    for _, path in pending:
        if any(name.lower().startswith("sent") for name in _mailbox_names(path, root)):
            try:
                sender = parse_email(read_emlx(path)).sender_address.lower()
            except Exception:
                continue
            if sender:
                mine.add(sender)
    my_addresses = mine
    sorter = Sorter(all_emails(output_dir), rules, my_addresses)
    filed: list[dict] = []
    skipped: Counter = Counter()
    unsorted = 0
    last = since
    done = 0
    for mtime, path in pending:
        if done >= limit:
            break
        last = mtime
        try:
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
            continue
        if dry_run:
            filed.append({"subject": email.subject, "project": decision.project, "reason": decision.reason,
                          "status": "would file"})
            continue
        with tempfile.NamedTemporaryFile(suffix=".eml", delete=False) as tmp:
            tmp.write(raw)
        try:
            result = import_email(output_dir, Path(tmp.name), project=decision.project or None,
                                  summarizer=summarizer, me=me)
        finally:
            Path(tmp.name).unlink(missing_ok=True)
        if result["status"] in (ADDED, UPDATED):
            done += 1
            filed.append({"subject": email.subject, "project": decision.project, "reason": decision.reason,
                          "status": result["status"], "folder": result["folder"], "items": result.get("items", 0)})
            sorter = Sorter(all_emails(output_dir), rules, my_addresses)  # learn from it
        else:
            skipped[result["status"]] += 1
    left = sum(1 for mtime, _ in pending if mtime > last)
    if not dry_run:
        state["me"] = sorted(mine)
        state["last"] = last if left else max(last, time.time() - 60)
        _save_state(state_path, state)
    return {"filed": filed, "skipped": dict(skipped), "unsorted": unsorted, "left": left}
