# ruff: noqa: E501
"""A made-up library for the README pictures: Robin Hale's calls, emails and projects. Nobody in it is real.

    ownscribe/.venv/bin/python tools/screenshots/library.py HOME

HOME is a new, empty folder that stands in for a home folder. Dates are counted back from today.
"""

import json
import os
import re
import sys
from datetime import datetime, timedelta
from pathlib import Path

HOME = Path(sys.argv[1]).resolve()
if HOME.exists() and any(HOME.iterdir()):
    sys.exit(f"{HOME} isn't empty.")
os.environ["HOME"] = str(HOME)
ROOT = HOME / "ownscribe"
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "ownscribe" / "src"))

from ownscribe.actions import ActionItem, write_actions  # noqa: E402
from ownscribe.emails import import_email  # noqa: E402

ME, DANA, DEV, PRIYA, MARCO, SARAH = "Robin Hale", "Dana Cole", "Dev Patel", "Priya Nair", "Marco Ruiz", "Sarah Lind"
NOW = datetime.now().replace(second=0, microsecond=0)


def day(back: int) -> datetime:
    """That many working days ago (negative: ahead)."""
    d, step = NOW, -1 if back > 0 else 1
    for _ in range(abs(back)):
        d += timedelta(days=step)
        while d.weekday() > 4:
            d += timedelta(days=step)
    return d


def iso(back: int) -> str:
    return day(back).strftime("%Y-%m-%d")


def next_friday() -> str:
    d = NOW + timedelta(days=3)
    while d.weekday() != 4:
        d += timedelta(days=1)
    return d.strftime("%Y-%m-%d")


def clock(s: float) -> str:
    return f"{int(s) // 60:02d}:{int(s) % 60:02d}"


def meeting(back, at, title, minutes, lines, summary, points, decisions, questions, actions, chapters, unnamed=(),
            kind="client", project=None, followup=None):
    when = day(back).replace(hour=int(at[:2]), minute=int(at[3:]))
    folder = ROOT / f"{when:%Y}" / f"{when:%Y-%m %B}" / f"{when:%Y-%m-%d %a %H.%M} – {title}"
    folder.mkdir(parents=True)
    lines = [*lines, (next(li[0] for li in reversed(lines) if li[0] != "★"), minutes * 60, "Good. Thanks, everyone, talk soon.")]
    out = ["# Transcript", "", "**Language:** en  ", f"**Duration:** {clock(minutes * 60)}  ", ""]
    for line in lines:
        if line[0] == "★":
            out += [f"> ★ Bookmark [{clock(line[1])}] — {line[2]}", ""]
        else:
            out += [f"**{line[0]}** [{clock(line[1])}]", line[2], ""]
    (folder / "Transcript.md").write_text("\n".join(out))

    def bullets(items):
        return "\n".join(f"- {i}" for i in items) or "None."

    items = [ActionItem(text, owner=owner, due_date=due, at=second, done=done, id=f"{back}{n}{at[:2]}")
             for n, (text, owner, due, second, done) in enumerate(actions)]
    write_actions(folder, items)
    (folder / "Summary.md").write_text(
        f"# Meeting Summary\n\n## Summary\n{summary}\n\n## Key Points\n{bullets(points)}\n\n## Action Items\n"
        + bullets(f"{i.owner}: {i.text}" for i in items)
        + f"\n\n## Decisions\n{bullets(decisions)}\n\n## Open Questions\n{bullets(questions)}\n")
    (folder / "chapters.json").write_text(json.dumps(
        {"chapters": [{"start": float(s), "title": t, "gist": g} for s, t, g in chapters]}))
    info = {"version": 1, "template": kind}
    if project is not None:
        info["project"] = project
    (folder / "meeting.json").write_text(json.dumps(info))
    names = list(dict.fromkeys(line[0] for line in lines if line[0] not in ("★", ME)))
    (folder / "speakers.json").write_text(json.dumps({
        "version": 1, "me": ME, "them": "Them",
        "speakers": [{"label": n, "seconds": round(minutes * 60 / (len(names) + 1), 1), "named": n not in unnamed,
                      "recognized": False, "samples": [{"start": li[1], "end": li[1] + 6, "text": li[2]}
                                                       for li in lines if li[0] == n][:3]} for n in names]}))
    if followup:
        (folder / "Follow-up.md").write_text(followup)
    return folder


cutover = [
    (DANA, 4, "Morning, everyone. I'd like to leave today with one cutover plan we all believe in."),
    (ME, 11, "Agreed. The short version: the test migration ran in just under four hours, so a Friday night window works."),
    (DEV, 21, "Four hours was with the smaller file set. The full one adds about ninety minutes, so let's plan for six."),
    (DANA, 33, "Six hours is fine if we start at eight. Who tells the warehouse team?"),
    (ME, 41, "I'll write to them today, and I'll send you the runbook by tomorrow so you can check the order of steps."),
    ("★", 52, "Dana wants the runbook before she signs off"),
    (DANA, 54, "Good. I'm not signing off until I've read the runbook."),
    (DEV, 372, "On the invoices: the old template still prints the previous address. Someone has to send the new one."),
    (ME, 381, "That's with me. I'll send the invoice template over."),
    (DANA, 392, "Can we keep the old system readable for a while? Finance will want to look things up."),
    (DEV, 401, "Read-only for thirty days costs us nothing. After that there's a fee."),
    (DANA, 410, "Then thirty days, read-only. Let's call that decided."),
    (PRIYA, 760, "Training is the part I'm worried about. Two sessions in the same week as the cutover is a lot."),
    (ME, 769, "We could move the second one to the week after and record the first."),
    (PRIYA, 778, "That helps. I'll move it and send new invites on Monday."),
    (DEV, 1210, "Last thing, if something goes wrong at two in the morning, who decides whether we roll back?"),
    (DANA, 1219, "That's a fair question. I'd rather not answer it on the spot. Let me check with our IT lead."),
    (ME, 1229, "I'll put it down as open, and we'll settle it before Friday."),
]
meeting(0, "10:00", "Northwind · Cutover plan", 24, cutover,
        "Northwind agreed to move to the new system on Friday night, in a six-hour window from 8 PM. The old system stays "
        "readable for thirty days. Dana signs off once she has read the runbook, and it's still open who decides on a rollback.",
        ["The test migration took just under four hours; the full one should take about six",
         "The old invoice template still prints the previous address",
         "Two training sessions in the cutover week is too much, so the second one moves"],
        ["Cut over on Friday from 8 PM, with a six-hour window", "Keep the old system read-only for thirty days",
         "Record the first training session and hold the second a week later"],
        ["Who decides on a rollback during the night?", "Does the warehouse need someone on site?"],
        [("Send Dana the cutover runbook", ME, iso(-1), 41, False), ("Tell the warehouse team about the Friday window", ME, iso(0), 41, False),
         ("Send the new invoice template", ME, iso(-2), 381, False), ("Move the second training session and send new invites", PRIYA, iso(-2), 778, False),
         ("Check with IT who decides on a rollback", DANA, iso(-1), 1219, False)],
        [(4, "Cutover window", "Friday from 8 PM, planned for six hours instead of four."),
         (372, "Invoices and the old system", "A new invoice template, and thirty days of read-only access."),
         (760, "Training", "The second session moves to the week after."),
         (1210, "Rollback", "Nobody is named yet to decide on a rollback at night.")],
        followup="""Subject: Northwind cutover: what we agreed

Hi Dana, Dev and Priya,

Thanks for the call this morning. Here's where we landed.

**Decided**
- We cut over on Friday from 8 PM, with a six-hour window.
- The old system stays readable for thirty days.
- The first training session is recorded, and the second moves to the week after.

**Next steps**
- Robin: send the cutover runbook to Dana by tomorrow, and tell the warehouse team today.
- Robin: send the new invoice template.
- Priya: move the second training session and send new invites.
- Dana: check with IT who decides on a rollback.

**Still open**
- Who decides on a rollback during the night?
- Does the warehouse need someone on site?

Did I miss anything? Just reply here.

Best,
Robin
""")
meeting(0, "14:30", "1:1 with Sarah", 28, [
    (SARAH, 5, "How is the Northwind week looking? You sounded stretched on Monday."),
    (ME, 12, "Busy, but fine. The cutover plan is agreed, so the rest is mostly writing things down."),
    (SARAH, 24, "Then let's not add to it. Can you hand the onboarding checklist to Marco?"),
    (ME, 33, "Yes, I'll walk him through it this week.")],
    "Robin's week is full with the Northwind cutover, so the onboarding checklist goes to Marco.",
    ["The cutover plan is agreed", "Quarterly goals are due next month"], ["Marco takes over the onboarding checklist"], [],
    [("Walk Marco through the onboarding checklist", ME, iso(-3), 33, False)],
    [(5, "This week", "What Robin can hand over."), (700, "Goals", "A first look at next quarter.")], kind="one_on_one")
meeting(1, "09:15", "Daily stand-up", 14, [
    (DEV, 3, "The import runs clean now. I'm on the address check today."),
    (MARCO, 14, "I finished the label printer setup. The second one arrives tomorrow."),
    ("Speaker 3", 26, "I can help with testing in the afternoon."),
    (ME, 33, "Great, take the invoice cases please.")],
    "The import runs clean and the label printer is set up. Testing of the invoice cases starts this afternoon.",
    ["The import has no errors left", "The second label printer arrives tomorrow"], [], [],
    [("Test the invoice cases", "Speaker 3", iso(0), 33, False)], [(3, "Updates", "Import, printers and testing.")],
    unnamed=("Speaker 3",), kind="standup", project="Internal tools")
meeting(2, "11:00", "Fabrikam · Weekly check-in", 41, [
    (MARCO, 4, "User testing starts on Tuesday, if the accounts are ready by then."),
    (ME, 12, "I'll confirm the test accounts today. What does it cost if we slip a week?"),
    (MARCO, 22, "It'll cost about forty thousand, mostly for the booked testers."),
    (PRIYA, 34, "Then let's not slip. I'll send the test scripts by Friday.")],
    "Fabrikam's user testing starts on Tuesday, provided the test accounts are ready. Slipping a week would cost about "
    "forty thousand.",
    ["A one-week delay costs about forty thousand", "The testers are booked and can't be moved"],
    ["User testing starts on Tuesday"], ["Who signs off the test results?"],
    [("Confirm the Fabrikam test accounts", ME, iso(1), 12, False), ("Send the test scripts", PRIYA, iso(-1), 34, False),
     ("Send the list of testers", MARCO, iso(1), 22, True)],
    [(4, "Testing", "What has to be ready by Tuesday."), (900, "Cost of a delay", "About forty thousand a week.")])
meeting(3, "16:00", "Northwind · Data migration", 47, [
    (DEV, 6, "The test migration starts tonight. I'll share the numbers tomorrow."),
    (DANA, 15, "Please check the addresses twice. They were wrong last time."),
    (ME, 24, "I'll add an address check to the runbook.")],
    "The test migration runs tonight. Addresses get a second check, because they were wrong last time.",
    ["Addresses need a second check"], ["Run a full test migration before the cutover"], ["How long does the full file set take?"],
    [("Add an address check to the runbook", ME, None, 24, True), ("Share the test migration numbers", DEV, iso(2), 6, True)],
    [(6, "Test migration", "Tonight, with numbers tomorrow."), (1100, "Addresses", "A second check for every record.")])
meeting(5, "13:00", "Vendor sync", 33, [
    (MARCO, 5, "The new contract has a sixty-day notice period. We asked for thirty."),
    (ME, 14, "Then we send it back. I'll ask for thirty days again.")],
    "The contract came back with a sixty-day notice period instead of thirty, so it goes back to the vendor.",
    ["The notice period is sixty days instead of thirty"], ["Send the contract back"], ["Is there a discount for two years?"],
    [("Ask the vendor for a thirty-day notice period", ME, iso(2), 14, False), ("Send the two-year price", MARCO, iso(3), 5, False)],
    [(5, "Contract", "The notice period is too long.")], project="Internal tools")
meeting(8, "10:00", "Northwind · Cutover plan", 38, [
    (DANA, 5, "I'd still prefer a weekend. What speaks against Friday night?"),
    (DEV, 14, "Nothing, if the test migration is quick enough.")],
    "A first look at the cutover: Friday night is possible if the test migration is quick enough.",
    ["Dana prefers a weekend"], ["Decide after the test migration"], ["How long will the migration take?"],
    [("Draft the cutover runbook", ME, iso(4), 14, True)], [(5, "Options", "Friday night or the weekend.")])
meeting(9, "15:00", "Fabrikam · Weekly check-in", 36, [
    (MARCO, 5, "Design is signed off, so we can plan the testing."), (PRIYA, 13, "I'll draft the scripts next week.")],
    "The design is signed off, and testing can be planned.", ["The design is signed off"], ["Plan two weeks of testing"], [],
    [("Book the testers", MARCO, iso(6), 5, True)], [(5, "Design", "Signed off.")])
meeting(12, "11:30", "Northwind · Kickoff", 58, [
    (DANA, 5, "We want to be off the old system before the end of the quarter."), (ME, 15, "Then let's work back from there.")],
    "Northwind wants to leave the old system before the end of the quarter.", ["The old system has to go this quarter"],
    ["One call a week until the cutover"], [], [("Share the project plan", ME, iso(10), 15, True)],
    [(5, "Goals", "Off the old system this quarter.")])

write_actions(ROOT / ".commitments", [
    ActionItem("Book the room for the training", owner=ME, due_date=iso(-4), id="typed1", project="Northwind", created=iso(1)),
    ActionItem("Send the signed order", owner=DANA, id="typed2", project="Northwind", created=iso(7)),
]) if (ROOT / ".commitments").mkdir() is None else None

mail = HOME / "mail"
mail.mkdir()
for n, (back, at, sender, to, subject, project, body) in enumerate([
    (0, "15:40", ME, DANA, "Invoice template", "Northwind",
     "Hi Dana,\n\nI've attached the new invoice template, with the right address.\n\nBest,\nRobin"),
    (1, "10:05", DANA, ME, "Re: Friday window", "Northwind",
     "Hi Robin,\n\nFriday from 8 PM works for us. I'll read the runbook as soon as it's here.\n\nDana"),
    (2, "16:20", PRIYA, ME, "Test scripts, first draft", "Fabrikam",
     "Hi Robin,\n\nHere's a first look at the scripts for logging in and ordering. The rest follows on Friday.\n\nPriya"),
]):
    def address(name):
        return f"{name} <{name.split()[0].lower()}@example.com>"
    sent = day(back).replace(hour=int(at[:2]), minute=int(at[3:])).astimezone()
    file = mail / f"{n}.eml"
    file.write_text(f"From: {address(sender)}\nTo: {address(to)}\nSubject: {subject}\nDate: {sent:%a, %d %b %Y %H:%M:%S %z}\n"
                    f"Message-ID: <{n}@example.com>\nContent-Type: text/plain; charset=utf-8\n\n{body}\n")
    import_email(ROOT, file, project=project)

(ROOT / ".projects").mkdir()
(ROOT / ".projects" / "plans.json").write_text(json.dumps({"projects": {
    "Northwind": {
        "milestones": [{"id": "m1", "title": "Test migration", "date": iso(2), "done": True},
                       {"id": "m2", "title": "Cutover", "date": next_friday(), "done": False},
                       {"id": "m3", "title": "Old system switched off", "date": iso(-24), "done": False}],
        "risks": [{"id": "r1", "text": "Nobody is named to decide on a rollback", "kind": "risk", "severity": "high",
                   "status": "open", "source": "Cutover plan"}],
        "people": [{"name": DANA, "role": "Approver"}, {"name": DEV, "role": "Contributor"}, {"name": PRIYA, "role": "Contributor"}],
        "scope_changes": [], "links": [{"title": "Status board", "url": "https://example.com/board"}], "snippets": [],
        "note": "Dana signs off. Avoid Mondays."},
    "Fabrikam": {
        "milestones": [{"id": "f1", "title": "User testing", "date": iso(-4), "done": False}], "risks": [],
        "people": [{"name": MARCO, "role": "Contributor"}], "scope_changes": [], "links": [], "snippets": [], "note": ""}}}))
(ROOT / ".people").mkdir()
(ROOT / ".people" / "people.json").write_text(json.dumps({"people": {
    DANA: {"company": "Northwind", "project": "Northwind"}, DEV: {"company": "", "project": "Northwind"},
    MARCO: {"company": "Fabrikam", "project": "Fabrikam"}, PRIYA: {"company": "", "project": "Fabrikam"}}}))

settings = HOME / ".config" / "ownscribe"
settings.mkdir(parents=True)
(settings / "project_status.json").write_text(json.dumps({"projects": {
    "Northwind": {"status": "at_risk", "set_on": iso(1)}, "Fabrikam": {"status": "on_track", "set_on": iso(2)}}}))
projects = [{"name": "Northwind", "keywords": ["northwind"]}, {"name": "Fabrikam", "keywords": ["fabrikam"]},
            {"name": "Internal tools", "keywords": []}]
(settings / "projects.json").write_text(json.dumps({"projects": projects}))
template = Path(__file__).resolve().parents[2] / "ownscribe-config.toml"
config = template.read_text().replace('me = "" ', f'me = "{ME}" ', 1)
if os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") < 32 * 1024**3:  # what teamswatcher-setup picks for a small Mac
    small = "hf:bartowski/Meta-Llama-3.1-8B-Instruct-GGUF/Meta-Llama-3.1-8B-Instruct-Q4_K_M.gguf"
    config = re.sub(r'(?m)^model = "hf:.*"$', f'model = "{small}"', config, count=1)
    config = re.sub(r"(?m)^context_size = .*$", "context_size = 16384", config, count=1)
(settings / "config.toml").write_text(config)
(settings / ".teamswatcher-defaults.toml").write_text("")  # setup keeps an edited config only when it has written one before
(HOME / ".config" / "teamswatcher").mkdir()
(HOME / ".config" / "teamswatcher" / "config.json").write_text(json.dumps(
    {"transcriptsDir": str(ROOT), "hideFromSharing": False, "useCalendar": False, "appearance": "light"}))
print(f"Made {HOME}")
