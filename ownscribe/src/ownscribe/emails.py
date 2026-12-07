"""Emails dragged into TeamsWatcher: a source of commitments, filed under a project or meeting.

Each email is kept as its own folder in ``<notes folder>/.emails/``:

    2026-12-03 Re Invoice template for March · 1a2b3c4d/
        message.eml    <- a copy; the original is never moved or changed
        email.json     <- who, when, subject, project, meeting, ids for spotting duplicates
        actions.json   <- commitments found in it, in the same format as a meeting's

Duplicates: the same Message-ID is skipped with a note; the same sender, subject and text under
a different Message-ID is reported as "looks like a copy" and not added again. A reply in a
thread is a new email, and the quoted text below it isn't read again.
"""

from __future__ import annotations

import hashlib
import json
import re
import shutil
from dataclasses import dataclass
from datetime import date, datetime
from email import policy
from email.message import EmailMessage
from email.parser import BytesParser
from email.utils import getaddresses, parsedate_to_datetime
from html import unescape
from pathlib import Path

from ownscribe.actions import ActionItem, read_actions, write_actions

EMAILS_DIR = ".emails"
INFO_FILE = "email.json"
MESSAGE_FILE = "message.eml"

ADDED, DUPLICATE, COPY = "added", "duplicate", "copy"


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
    found.sort(key=lambda pair: pair[1].get("sent") or "", reverse=True)
    return found


def _folder_name(email: ParsedEmail, digest: str) -> str:
    day = (email.sent or datetime.now()).strftime("%Y-%m-%d")
    subject = re.sub(r"[^\w\s-]", "", email.subject)[:60].strip() or "Email"
    return f"{day} {subject} · {digest[:8]}"


def import_email(output_dir: Path, source: Path, project: str | None = None, meeting: str | None = None,
                 summarizer=None, me: str = "Me") -> dict:
    """Files one email. Returns {"status": added|duplicate|copy, "folder", "subject", "existing",
    "items"}; with a summarizer, the commitments in it are listed too."""
    raw = Path(source).read_bytes()
    email = parse_email(raw)
    digest = email.content_hash
    for folder, info in all_emails(output_dir):
        if email.message_id and info.get("message_id") == email.message_id:
            return {"status": DUPLICATE, "folder": str(folder), "existing": str(folder),
                    "subject": email.subject, "items": 0}
        if info.get("content_hash") == digest:
            return {"status": COPY, "folder": str(folder), "existing": str(folder),
                    "subject": email.subject, "items": 0}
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
        "project": (project or "").strip() or None,
        "meeting": meeting or None,
        "imported": date.today().isoformat(),
        "preview": email.body[:400],
    }
    (folder / INFO_FILE).write_text(json.dumps(info, indent=2, ensure_ascii=False))
    items: list[ActionItem] = []
    if summarizer is not None and email.body.strip():
        items = extract_from_email(summarizer, email, me)
        write_actions(folder, items)
    return {"status": ADDED, "folder": str(folder), "existing": None, "subject": email.subject,
            "items": len(items)}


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


def extract_from_email(summarizer, email: ParsedEmail, me: str) -> list[ActionItem]:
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
    reply = summarizer.chat(EMAIL_SYSTEM.format(me=me), prompt, json_mode=True, json_schema=schema)
    start, end = reply.find("{"), reply.rfind("}")
    if start < 0 or end <= start:
        return []
    try:
        data = json.loads(reply[start : end + 1])
    except ValueError:
        return []
    items: list[ActionItem] = []
    for raw in data.get("items", []) if isinstance(data, dict) else []:
        if not isinstance(raw, dict) or not str(raw.get("task") or "").strip():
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
    info["project"] = (project or "").strip() or None
    (Path(folder) / INFO_FILE).write_text(json.dumps(info, indent=2, ensure_ascii=False))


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
