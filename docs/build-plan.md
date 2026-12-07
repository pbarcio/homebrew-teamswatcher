# TeamsWatcher build plan: from 0.9 to the central brain

Goal: one place for calls, email and to-dos across all projects, so it is always clear what I owe on each project and what others owe me.

Mockups: https://claude.ai/artifact/NfBGuGT4EbqzogUdhb4A1Q (light mode is the default).

## How we work

- Each phase is one version that you can build on your Mac and test on its own. Phases are in order; each one is useful even if we stop there.
- I write the code here and push it to `claude/teamswatcher-claude-subscription-8mpxr2`. This container has no Swift compiler, so the Python side gets real tests but the Swift side is first compiled on your Mac. Expect a short fix-up round after each `./build.sh`; paste me the errors.
- Every phase ends with a test list (below). Tick it off, tell me what felt wrong, then we start the next phase.
- Rules that apply throughout:
  - Status (on track, at risk, stalled) is always set by you. The app shows facts, never a verdict.
  - Nothing closes automatically. Done is one click.
  - Every item shows where it came from (call, email or typed).
  - Everything stays on the Mac.
  - Never build Gantt charts, resource planning or time tracking.

## Phase 1 (0.10): Commitments

The core: one list of who owes what to whom.

- **Data.** A commitment is: text, owner, the other person, direction (I owe or owed to me), project, source (meeting with timestamp, email, or typed), optional date, done.
  - Meeting action items (`actions.json` per meeting) stay where they are and feed the list.
  - Typed items and your edits go into one `commitments.json` next to the meetings: reassigning an owner, moving a project, "not a commitment".
  - Direction comes from the owner: you means I owe; anyone else means owed to me.
- **Python** (`ownscribe/src/ownscribe/commitments.py`, a new file):
  - Merges the two sources.
  - Adds a CLI: `ownscribe commitments list|add|done|edit`.
  - Gives Ask and the MCP server the same list.
  - Has tests.
- **Mac app:**
  - Sidebar gains **I Owe** and **Waiting On**, filterable by project.
  - Each row shows its source: click it to jump to the moment in the call.
  - Detail view: reassign, change project, set date, done, "not a commitment".
  - Quick add with ⌃⌥T: type a line, pick a project, Enter.
  - Dated items can go to Reminders; undated ones stay in the app.
- Make light mode the default appearance (it is "system" now in `Settings.swift`).

**Test:**
- [ ] I Owe and Waiting On fill from past meetings.
- [ ] Wrong owners can be fixed in one or two clicks.
- [ ] Quick add from any app.
- [ ] Done sticks after a restart.

## Phase 2 (0.11): Home and Today

- **Home:** one row per project, with what I owe, what is overdue, what I am waiting on, and the next meeting. It is ranked by facts (overdue first) and never by a computed health score.
- **Project status chip** that you set by hand, stored per project. It is shown on Home and the project Overview.
- **Today:** what I owe today and overdue, replies owed, and today's meetings with a link to each brief.

**Test:**
- [ ] Opening the app in the morning tells you what to do first.
- [ ] Status only changes when you change it.

## Phase 3 (0.12): Email as a source (no IT needed)

- **Calendar invite text.** Read the Outlook meeting body from the Mac calendar and feed it to the brief and the summary. Today `Integrations.swift` uses it only for matching.
- **Drag emails in.** Drop one or more emails (`.eml`, or straight from Outlook or Mail) onto a project or meeting.
  - The app keeps a copy and never moves the original.
  - It finds commitments with the local model; each one shows the email as its source.
- **Duplicates:**
  - Same Message-ID: skipped, with a note.
  - Same text but a different ID: marked "looks like a copy".
  - Replies are filed, and the quoted text is not counted twice.
- **Project Email tab** and a **person timeline** that mixes meetings and emails.

**Test:**
- [ ] Drag in the same email twice: you get one copy and a clear note.
- [ ] A commitment from an email links back to the email.

## Phase 4 (0.13): Closing the loop

- When a new call or email seems to settle an open item, it shows a "Looks done?" chip on that item. You confirm with one click; it never closes on its own.
- Waiting On gets a nudge draft (the local model writes it; you send it yourself).
- Notifications, such as "Priya replied: mark done?"

**Test:**
- [ ] A suggestion appears after a relevant call or email.
- [ ] Ignoring a suggestion changes nothing.

## Phase 5 (0.14): Project management add-ons

- Project tabs: Overview, Commitments, Meetings, Decisions, Plan, Update, Email.
- **Weekly update:** extends `ownscribe update` (`project_update.py`) to use commitments and emails. You pick the status; the draft never changes it.
- **Plan › Milestones:** key dates with countdowns, also shown on Home.
- **Plan › Risks and issues:** suggested from calls and email; you set the severity.
- **Plan › People:** roles you set, with a flag when nobody is named as approver.
- **Blocked-by links** between commitments.
- **Decision log:** a scope-change flag you set, with before and after.

**Test:**
- [ ] The Friday update needs only light edits before sending.

## Phase 6 (0.15): Small and cheap

- **Plan › Resources:** links, snippets and a context note per project. They show in the live call when mentioned.
- **Markdown folder export:** a plain Markdown copy of everything, readable in Obsidian.

## Later (not scheduled)

- **Exchange sign-in** (Microsoft Graph, like Apple Mail and Google do it). This would be a one-day spike: a Connect button, then a read of the next 7 days of calendar. A work account may need IT approval, so we need to find out first whether yours allows it.
- Mass email filing with a review queue.
- Teams chat.
- Automation (Shortcuts, `teamswatcher://` links).
- iPhone app.
- Kanban, backlinks, snippet placeholders.
