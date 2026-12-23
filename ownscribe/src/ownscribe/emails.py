"""Emails dragged into TeamsWatcher: a source of commitments, filed under a project or meeting.

Each email is kept as its own folder in ``<notes folder>/.emails/``:

    2026-12-03 Re Invoice template for March · 1a2b3c4d/
        message.eml    <- a copy; the original is never moved or changed
        email.json     <- who, when, subject, project, meeting, ids for spotting duplicates
        actions.json   <- commitments found in it, in the same format as a meeting's

Duplicates: the same Message-ID is skipped with a note; the same sender, subject and text under
a different Message-ID is reported as "looks like a copy" and not added again.

Threads: a later email in a thread already filed (a reply, found by References, In-Reply-To,
Outlook's Thread-Index, or the same subject between the same people) updates that thread's folder:
the newer message replaces message.eml (the earlier one is kept in earlier/), and commitments in
its new text are added to the thread's. An older email of a thread already filed is skipped.
"""

from __future__ import annotations

import hashlib
import json
import logging
import re
import shutil
from dataclasses import dataclass, field
from datetime import UTC, date, datetime
from email import policy
from email.message import EmailMessage
from email.parser import BytesParser
from email.utils import getaddresses, parsedate_to_datetime
from html import unescape
from pathlib import Path

from ownscribe.actions import ActionItem, read_actions, write_actions
from ownscribe.files import write_json
from ownscribe.summarization.replies import json_items

EMAILS_DIR = ".emails"
INFO_FILE = "email.json"
MESSAGE_FILE = "message.eml"

ADDED, DUPLICATE, COPY = "added", "duplicate", "copy"
UPDATED, OLDER = "updated", "older"
EARLIER_DIR = "earlier"

#: In email.json: how many times listing its commitments failed.
MISSED, MISSED_TRIES = "commitments_missed", 4

logger = logging.getLogger(__name__)


def emails_folder(output_dir: Path) -> Path:
    return Path(output_dir) / EMAILS_DIR


@dataclass
class ParsedEmail:
    message_id: str
    subject: str
    sender: str
    sender_address: str
    to: list[str]
    cc: list[str]
    sent: datetime | None
    in_reply_to: str
    body: str  # the new text only, quoted replies cut off
    references: list[str] = field(default_factory=list)
    thread_index: str = ""  # Outlook's Thread-Index; its start is the same for the whole thread
    addresses: list[str] = field(default_factory=list)  # from, to and cc
    to_addresses: list[str] = field(default_factory=list)

    @property
    def thread_ids(self) -> set[str]:
        ids = {i for i in [self.message_id, self.in_reply_to, *self.references] if i}
        if len(self.thread_index) >= 30:
            ids.add("thread-index:" + self.thread_index[:30])
        return ids

    @property
    def content_hash(self) -> str:
        key = "\n".join([self.sender_address.lower(), thread_subject(self.subject).lower(),
                         re.sub(r"\s+", " ", self.body).strip().lower()])
        return hashlib.sha256(key.encode()).hexdigest()[:16]


def thread_subject(subject: str) -> str:
    """The subject without Re:, Fwd:, AW: and the like."""
    return re.sub(r"^(\s*(re|fw|fwd|aw|wg|sv|tr)\s*(\[\d+\])?\s*:\s*)+", "", subject or "", flags=re.I).strip()


def _html_to_text(html: str) -> str:
    html = re.sub(r"(?is)<(script|style).*?</\1>", "", html)
    html = re.sub(r"(?i)<br\s*/?>|</p>|</div>|</li>|</tr>", "\n", html)
    return unescape(re.sub(r"<[^>]+>", "", html))


_QUOTE_STARTS = [
    re.compile(r"^On .+wrote:\s*$"),
    re.compile(r"^-{2,}\s*Original Message\s*-{2,}", re.I),
    re.compile(r"^_{5,}\s*$"),
    re.compile(r"^From:\s.+", re.I),  # Outlook's reply header
    re.compile(r"^Sent from my ", re.I),
]


def new_text(body: str) -> str:
    """The part of a reply that's new: stops at the quoted message, drops "> " lines."""
    lines = []
    for line in body.replace("\r\n", "\n").split("\n"):
        stripped = line.strip()
        if any(p.match(stripped) for p in _QUOTE_STARTS) and lines:
            break
        if stripped.startswith(">"):
            continue
        lines.append(line.rstrip())
    text = "\n".join(lines).strip()
    return re.sub(r"\n{3,}", "\n\n", text)


def _name(pair: tuple[str, str]) -> str:
    name, address = pair
    name = (name or "").strip().strip('"')
    if name:
        return name
    local = (address or "").split("@")[0]
    return " ".join(p.capitalize() for p in re.split(r"[._]", local) if p)


def parse_email(raw: bytes) -> ParsedEmail:
    msg: EmailMessage = BytesParser(policy=policy.default).parsebytes(raw)  # type: ignore[assignment]
    body_part = msg.get_body(preferencelist=("plain", "html"))
    text = ""
    if body_part is not None:
        try:
            text = body_part.get_content()
        except (LookupError, ValueError):
            payload = body_part.get_payload(decode=True) or b""
            text = payload.decode("utf-8", errors="replace")
        if body_part.get_content_type() == "text/html":
            text = _html_to_text(text)
    sender = getaddresses([str(msg.get("From", ""))])
    everyone = getaddresses([str(v) for key in ("From", "To", "Cc") for v in msg.get_all(key, [])])
    sent = None
    if msg.get("Date"):
        try:
            sent = parsedate_to_datetime(str(msg["Date"]))
        except (TypeError, ValueError):
            sent = None
    return ParsedEmail(
        message_id=str(msg.get("Message-ID", "")).strip().strip("<>"),
        subject=str(msg.get("Subject", "")).strip() or "(no subject)",
        sender=_name(sender[0]) if sender else "",
        sender_address=(sender[0][1] if sender else "").lower(),
        to=[_name(p) for p in getaddresses([str(v) for v in msg.get_all("To", [])]) if p[1] or p[0]],
        cc=[_name(p) for p in getaddresses([str(v) for v in msg.get_all("Cc", [])]) if p[1] or p[0]],
        sent=sent,
        in_reply_to=str(msg.get("In-Reply-To", "")).strip().strip("<>"),
        body=new_text(text),
        references=re.findall(r"<([^<>\s]+)>", str(msg.get("References", ""))),
        thread_index=str(msg.get("Thread-Index", "")).strip(),
        addresses=sorted({a.lower() for _, a in everyone if a}),
        to_addresses=[a.lower() for _, a in getaddresses([str(v) for v in msg.get_all("To", [])]) if a],
    )


def read_info(folder: Path) -> dict:
    try:
        data = json.loads((Path(folder) / INFO_FILE).read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def all_emails(output_dir: Path) -> list[tuple[Path, dict]]:
    """Every imported email, newest first."""
    base = emails_folder(output_dir)
    if not base.is_dir():
        return []
    found = [(f, read_info(f)) for f in base.iterdir() if f.is_dir()]
    found = [(f, info) for f, info in found if info]
    found.sort(key=lambda pair: when.timestamp() if (when := sent_at(pair[1])) else 0.0, reverse=True)
    return found


def _aware(when: datetime) -> datetime:
    """Emails that don't say their time zone ("-0000") are in UTC."""
    return when if when.tzinfo else when.replace(tzinfo=UTC)


def sent_at(info: dict) -> datetime | None:
    """When an email was sent (else the day it was added). Senders write the time in their own
    time zone, so these have to be compared as times, not as text."""
    try:
        if info.get("sent"):
            return _aware(datetime.fromisoformat(info["sent"]))
        if info.get("imported"):
            return datetime.fromisoformat(info["imported"]).astimezone()
    except (TypeError, ValueError):
        pass
    return None


def _folder_name(email: ParsedEmail, digest: str) -> str:
    day = (email.sent or datetime.now()).strftime("%Y-%m-%d")
    subject = re.sub(r"[^\w\s-]", "", email.subject)[:60].strip() or "Email"
    return f"{day} {subject} · {digest[:8]}"


def _same_thread(email: ParsedEmail, info: dict) -> bool:
    if email.thread_ids & set(info.get("thread_ids") or []):
        return True
    # No headers in common (some saved emails lose them): the same subject between the same people.
    subject = thread_subject(email.subject).lower()
    if len(subject) < 4 or subject != thread_subject(info.get("subject") or "").lower():
        return False
    shared = set(email.addresses) & set(info.get("addresses") or [])
    return len(shared) >= 2


def _newer(email: ParsedEmail, info: dict) -> bool:
    before = sent_at(info) if info.get("sent") else None
    if not email.sent or before is None:
        return True  # can't tell: the one being added now wins
    return _aware(email.sent).replace(second=0, microsecond=0) >= before


def _update_thread(folder: Path, info: dict, email: ParsedEmail, source: Path, project: str | None,
                   summarizer, me: str, learned=None) -> dict:
    """Puts the newer email of a thread in its folder, keeping the earlier one and its commitments."""
    # The new one is copied in before the old one moves, so a full disk leaves the thread as it was.
    arriving = folder / f".{MESSAGE_FILE}.new"
    shutil.copyfile(source, arriving)
    earlier = folder / EARLIER_DIR
    earlier.mkdir(exist_ok=True)
    stamp = (info.get("sent") or info.get("imported") or "earlier").replace(":", ".")
    old = folder / MESSAGE_FILE
    if old.exists():
        target = earlier / f"{stamp}.eml"
        n = 2
        while target.exists():
            target = earlier / f"{stamp} ({n}).eml"
            n += 1
        old.replace(target)
    arriving.replace(old)
    ids = sorted(set(info.get("thread_ids") or []) | email.thread_ids)
    info.update({
        "message_id": email.message_id,
        "message_ids": sorted({*(info.get("message_ids") or [info.get("message_id")]), email.message_id} - {None, ""}),
        "subject": email.subject,
        "from": email.sender,
        "from_address": email.sender_address,
        "to": email.to,
        "cc": email.cc,
        "sent": email.sent.isoformat(timespec="minutes") if email.sent else info.get("sent"),
        "in_reply_to": email.in_reply_to,
        "content_hash": email.content_hash,
        "thread_ids": ids,
        "addresses": sorted(set(info.get("addresses") or []) | set(email.addresses)),
        "versions": int(info.get("versions") or 1) + 1,
        "updated": date.today().isoformat(),
        "preview": email.body[:400],
    })
    if project and not info.get("project"):
        info["project"] = project.strip()
    write_json(folder / INFO_FILE, info)
    added = 0
    if summarizer is not None and email.body.strip():
        added = _list_commitments(folder, email, summarizer, me, learned)
    return {"status": UPDATED, "folder": str(folder), "existing": str(folder), "subject": email.subject,
            "items": added}


def _list_commitments(folder: Path, email: ParsedEmail, summarizer, me: str, learned=None) -> int:
    """Adds the commitments in *email* to its folder's list. The email is filed already, so when the
    model fails this only leaves a note in email.json, for list_missed. Returns how many were added."""
    try:
        found = extract_from_email(summarizer, email, me, learned)
        existing = read_actions(folder, strict=True)
        known = {re.sub(r"\W+", " ", i.text.lower()).strip() for i in existing}
        fresh = [i for i in found if re.sub(r"\W+", " ", i.text.lower()).strip() not in known]
        write_actions(folder, existing + fresh)
    except Exception as exc:
        logger.warning("Couldn't list the commitments in %r: %s", email.subject, exc)
        info = read_info(folder)
        info[MISSED] = int(info.get(MISSED) or 0) + 1
        write_json(folder / INFO_FILE, info)
        return 0
    info = read_info(folder)
    if info.pop(MISSED, None):
        write_json(folder / INFO_FILE, info)
    return len(fresh)


def list_missed(output_dir: Path, summarizer, me: str = "Me", limit: int = 20) -> int:
    """Tries again for emails whose commitments couldn't be listed when they were filed, up to
    MISSED_TRIES times each. Returns how many commitments that found."""
    missed = [folder for folder, info in all_emails(output_dir) if 0 < int(info.get(MISSED) or 0) < MISSED_TRIES]
    if not missed:
        return 0
    from ownscribe.corrections import load

    learned, added = load(output_dir), 0
    for folder in missed[:limit]:
        try:
            email = parse_email((folder / MESSAGE_FILE).read_bytes())
        except OSError:
            continue
        added += _list_commitments(folder, email, summarizer, me, learned)
    return added


def import_email(output_dir: Path, source: Path, project: str | None = None, meeting: str | None = None,
                 summarizer=None, me: str = "Me", learned=None,
                 filed: list[tuple[Path, dict]] | None = None) -> dict:
    """Files one email. Returns {"status": added|duplicate|copy|updated|older, "folder", "subject",
    "existing", "items"}; with a summarizer, the commitments in it are listed too, helped by what
    you corrected before (*learned*). *filed* is all_emails(), when the caller has it."""
    raw = Path(source).read_bytes()
    email = parse_email(raw)
    digest = email.content_hash
    found = all_emails(output_dir) if filed is None else filed
    for folder, info in found:
        ids = set(info.get("message_ids") or []) | {info.get("message_id")}
        if email.message_id and email.message_id in ids:
            return {"status": DUPLICATE, "folder": str(folder), "existing": str(folder),
                    "subject": email.subject, "items": 0}
        if info.get("content_hash") == digest:
            return {"status": COPY, "folder": str(folder), "existing": str(folder),
                    "subject": email.subject, "items": 0}
    for folder, info in found:
        if _same_thread(email, info):
            if not _newer(email, info):
                return {"status": OLDER, "folder": str(folder), "existing": str(folder),
                        "subject": email.subject, "items": 0}
            return _update_thread(folder, info, email, Path(source), project, summarizer, me, learned)
    folder = emails_folder(output_dir) / _folder_name(email, digest)
    folder.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source, folder / MESSAGE_FILE)
    info = {
        "message_id": email.message_id,
        "subject": email.subject,
        "from": email.sender,
        "from_address": email.sender_address,
        "to": email.to,
        "cc": email.cc,
        "sent": email.sent.isoformat(timespec="minutes") if email.sent else None,
        "in_reply_to": email.in_reply_to,
        "content_hash": digest,
        "message_ids": [email.message_id] if email.message_id else [],
        "thread_ids": sorted(email.thread_ids),
        "addresses": email.addresses,
        "versions": 1,
        "project": (project or "").strip() or None,
        "meeting": meeting or None,
        "imported": date.today().isoformat(),
        "preview": email.body[:400],
    }
    write_json(folder / INFO_FILE, info)
    items = 0
    if summarizer is not None and email.body.strip():
        items = _list_commitments(folder, email, summarizer, me, learned)
    return {"status": ADDED, "folder": str(folder), "existing": None, "subject": email.subject,
            "items": items}


EMAIL_SYSTEM = (
    "You pull commitments out of work emails for {me}. A commitment is a concrete thing someone "
    "promised, agreed or was asked to do. Not opinions, not things already done. \"{me}\" is the "
    "person you work for."
)

EMAIL_PROMPT = """The email was sent on {date} by {sender} to {to}.
Subject: {subject}

List the commitments as JSON: {{"items": [{{"task": ..., "owner": ..., "due": ..., "due_date": ...}}]}}
- task: a short imperative sentence ("Send the invoice template to Dana").
- owner: who will do it, by name; "{me}" for the person you work for; null if unclear. "I" means {sender}.
- due: the deadline as written; null if none.
- due_date: that deadline as YYYY-MM-DD, worked out from the date sent; null if none or unsure.
Only include items you are confident about. An empty list is fine.

Email:
{body}"""


def extract_from_email(summarizer, email: ParsedEmail, me: str, learned=None) -> list[ActionItem]:
    schema = {
        "type": "object",
        "properties": {"items": {"type": "array", "items": {
            "type": "object",
            "properties": {"task": {"type": "string"}, "owner": {"type": ["string", "null"]},
                           "due": {"type": ["string", "null"]}, "due_date": {"type": ["string", "null"]}},
            "required": ["task", "owner", "due", "due_date"]}}},
        "required": ["items"],
    }
    sent = email.sent.strftime("%A %Y-%m-%d") if email.sent else "unknown"
    prompt = EMAIL_PROMPT.format(date=sent, sender=email.sender or "the sender", to=", ".join(email.to) or "you",
                                 subject=email.subject, body=email.body[:12000], me=me)
    system = EMAIL_SYSTEM.format(me=me) + (learned.prompt(email.body) if learned is not None else "")
    reply = summarizer.chat(system, prompt, json_mode=True, json_schema=schema)
    items: list[ActionItem] = []
    for raw in json_items(reply, "items"):
        if not str(raw.get("task") or "").strip():
            continue
        due_date = raw.get("due_date")
        if not (isinstance(due_date, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", due_date)):
            due_date = None
        items.append(ActionItem(text=str(raw["task"]).strip(),
                                owner=(str(raw.get("owner")).strip() or None) if raw.get("owner") else None,
                                due=(str(raw.get("due")).strip() or None) if raw.get("due") else None,
                                due_date=due_date))
    return items


def set_project(folder: Path, project: str | None) -> None:
    info = read_info(folder)
    if not info:  # without the rest, the email would no longer be in any list
        raise OSError(f"Couldn't read {INFO_FILE} in {Path(folder).name}, so it wasn't changed.")
    info["project"] = (project or "").strip() or None
    write_json(Path(folder) / INFO_FILE, info)


def email_actions(output_dir: Path, open_only: bool = False) -> list[dict]:
    """Commitments found in emails, as rows like all_actions' (meeting = the subject)."""
    rows = []
    for folder, info in all_emails(output_dir):
        for item in read_actions(folder):
            if item.dismissed or (open_only and item.done):
                continue
            from dataclasses import asdict

            row = asdict(item)
            row.update(meeting=info.get("subject"), started=info.get("sent") or info.get("imported"),
                       folder=str(folder), notes=None, email_project=info.get("project") or "",
                       sender=info.get("from"))
            rows.append(row)
    return rows


# ---------------------------------------------------------------------------
# Reading an email in TeamsWatcher

_BLOCK_TAGS = re.compile(r"(?is)<(script|style\b[^>]*>\s*@import|iframe|object|embed|applet|form)\b.*?(</\1>|/>)")
_REMOTE_SRC = re.compile(r"""(?i)\b(src|background|srcset)\s*=\s*(["']?)\s*https?:[^"'\s>]*\2""")
_REMOTE_CSS = re.compile(r"(?i)url\(\s*[\"']?https?:[^)]*\)")
_HANDLERS = re.compile(r"""(?i)\s+on\w+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)""")
_HEAD_JUNK = re.compile(r"(?is)<(link|meta|base)\b[^>]*>")

_PAGE = """<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light">
<style>
body {{ font: 13px -apple-system, system-ui, sans-serif; color: #1d1d1f; margin: 16px 20px; word-wrap: break-word; }}
pre.plain {{ font: 13px -apple-system, system-ui, sans-serif; white-space: pre-wrap; margin: 0; }}
img {{ max-width: 100%; height: auto; }}
blockquote {{ border-left: 3px solid #d0d0d5; margin-left: 0; padding-left: 10px; color: #555; }}
a {{ color: #0a66d6; }}
</style></head><body>{body}</body></html>"""


def _html_page(msg: EmailMessage) -> str:
    from base64 import b64encode
    from html import escape

    inline: dict[str, str] = {}
    for part in msg.walk():
        cid = str(part.get("Content-ID", "")).strip().strip("<>")
        if cid and part.get_content_maintype() == "image":
            data = part.get_payload(decode=True) or b""
            inline[cid] = f"data:{part.get_content_type()};base64,{b64encode(data).decode()}"
    html_part = msg.get_body(preferencelist=("html",))
    if html_part is not None:
        try:
            html = html_part.get_content()
        except (LookupError, ValueError):
            html = (html_part.get_payload(decode=True) or b"").decode("utf-8", errors="replace")
        html = re.sub(r"(?is)<script\b.*?</script>", "", html)
        html = _BLOCK_TAGS.sub("", html)
        html = _HEAD_JUNK.sub("", html)
        html = _HANDLERS.sub("", html)
        # Pictures sent with the email are shown; pictures on the internet (and tracking pixels) aren't.
        html = re.sub(r"""(?i)cid:([^"'\s>)]+)""", lambda m: inline.get(m.group(1), "about:blank"), html)
        html = _REMOTE_SRC.sub(r"\1=\2about:blank\2", html)
        html = _REMOTE_CSS.sub("none", html)
        body = re.sub(r"(?is)^.*?<body[^>]*>|</body>.*$", "", html) if re.search(r"(?i)<body", html) else html
        return _PAGE.format(body=body)
    text_part = msg.get_body(preferencelist=("plain",))
    text = ""
    if text_part is not None:
        try:
            text = text_part.get_content()
        except (LookupError, ValueError):
            text = (text_part.get_payload(decode=True) or b"").decode("utf-8", errors="replace")
    linked = re.sub(r"(https?://[^\s<>\"]+)", r'<a href="\1">\1</a>', escape(text))
    return _PAGE.format(body=f'<pre class="plain">{linked}</pre>')


def _attachments(msg: EmailMessage) -> list[dict]:
    found = []
    for part in msg.iter_attachments():
        name = part.get_filename()
        if not name:
            continue
        if str(part.get("Content-ID", "")).strip() and part.get_content_disposition() == "inline":
            continue  # a picture in the text, shown in place
        found.append({"name": name, "size": len(part.get_payload(decode=True) or b""),
                      "type": part.get_content_type()})
    return found


def show_email(folder: Path) -> dict:
    """The email in *folder*, ready to read: headers, a self-contained HTML page (scripts and
    remote pictures removed), attachments, and how many versions of the thread were filed."""
    folder = Path(folder)
    raw = (folder / MESSAGE_FILE).read_bytes()
    msg: EmailMessage = BytesParser(policy=policy.default).parsebytes(raw)  # type: ignore[assignment]
    email = parse_email(raw)
    info = read_info(folder)
    earlier = sorted((folder / EARLIER_DIR).glob("*.eml")) if (folder / EARLIER_DIR).is_dir() else []
    return {
        "subject": email.subject,
        "from": email.sender,
        "from_address": email.sender_address,
        "to": email.to,
        "cc": email.cc,
        "sent": email.sent.isoformat(timespec="minutes") if email.sent else None,
        "html": _html_page(msg),
        "attachments": _attachments(msg),
        "versions": int(info.get("versions") or 1),
        "earlier": [str(p) for p in earlier],
    }


def save_attachment(folder: Path, name: str, dest: Path) -> Path:
    """Writes the attachment called *name* to *dest* (a folder) and returns the file."""
    msg: EmailMessage = BytesParser(policy=policy.default).parsebytes(  # type: ignore[assignment]
        (Path(folder) / MESSAGE_FILE).read_bytes())
    for part in msg.iter_attachments():
        if part.get_filename() == name:
            safe = re.sub(r"[/\\:]+", "_", name).strip() or "attachment"
            target = Path(dest) / safe
            stem, suffix, n = target.stem, target.suffix, 2
            while target.exists():
                target = Path(dest) / f"{stem} ({n}){suffix}"
                n += 1
            target.write_bytes(part.get_payload(decode=True) or b"")
            return target
    raise FileNotFoundError(name)
