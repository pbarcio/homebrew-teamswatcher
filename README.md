# TeamsWatcher

A Mac menu bar app that records your meetings and turns them into notes, entirely on your Mac.

When Microsoft Teams, Zoom or Webex opens your microphone, TeamsWatcher starts recording. When the call ends, it transcribes it with the people labeled, writes the summary, action items, chapters and a follow-up email draft, and saves it all in one folder. It uses a bundled fork of [ownscribe](ownscribe/FORK.md). No audio or text is sent to any outside service.

Requires an Apple Silicon Mac with macOS 14.2 or later (live captions and dictation need macOS 26).

![The TeamsWatcher window: a meeting's summary as cards, with action items](docs/images/meetings.png)

## Install

```
brew tap pbarcio/teamswatcher
brew trust pbarcio/teamswatcher
brew install pbarcio/teamswatcher/teamswatcher
teamswatcher-setup
```

You need Xcode Command Line Tools first (`xcode-select --install`), because `brew install` builds the app on your Mac. `teamswatcher-setup` installs the ownscribe fork, writes `~/.config/ownscribe/config.toml` (backing up any existing file), downloads the Whisper model, puts TeamsWatcher in /Applications, starts it and adds it to Login Items.

**One-time permissions:** choose **Start Recording** from the menu bar icon and allow **Microphone** and **Screen & System Audio Recording**, and allow notifications. Then **Stop and Transcribe**, and quit and reopen TeamsWatcher.

A short welcome tour opens the first time (**Settings › About › Show Again** brings it back).

To install from a git checkout instead, clone the repo and run `./install.sh`.

## Updating

TeamsWatcher checks weekly and tells you when an update is out; **Settings › About › Check Now** checks straight away. It installs the update, restarts if the app changed, and waits until any call has finished processing. From Terminal: `brew update && brew upgrade teamswatcher && teamswatcher-setup`.

**Keep permissions across updates.** Run this once:

```
~/src/homebrew-teamswatcher/tools/make-signing-cert.sh
~/src/homebrew-teamswatcher/install.sh --rebuild
```

It makes a self-signed certificate, "TeamsWatcher Local Signing", in your login keychain and signs every build with it, so macOS keeps the Accessibility, Microphone, Screen Recording and Calendar permissions across updates. Allow them one last time after that rebuild (and choose **Always Allow** if codesign asks for the key). Without it, macOS asks for the permissions again whenever the app changes.

If Check for Updates says the tap isn't trusted, run `brew trust pbarcio/teamswatcher` once.

## What you get for each call

- **A transcript that shows who's talking.** Your mic and the call audio are separate tracks, so your lines carry your name. The others are told apart by voice (Speaker 1, Speaker 2…) and often named automatically from the conversation ("Thanks, Sarah"). See [Who's talking](#whos-talking).
- **A summary** written by the local model (Qwen 3.6 35B-A3B): overview, key points, decisions, open questions, and a style picked from the meeting's name (one-on-one, stand-up, client call, project check-in or general).
- **Action items** with who, by when and the moment they were agreed.
- **Chapters:** each topic with a line on what was said.
- **A follow-up email draft** to send the others.
- **The real meeting name**, taken from the Teams window (or the calendar, or written from what was said), for the folder and notes.
- **Bookmarks:** press **⌃⌥B** in any app during a call to mark a moment. They show as ★ lines in the transcript and the summary makes sure to cover them.
- **A notification when it's done**, with **Open Notes**, **Open Follow-up Email** and **Name Speakers** buttons.

Two options in the menu are remembered between calls:

- **Create Summary** (on): the summary, action items, chapters and email. The first call downloads the model (about 21 GB); it needs about 24 GB of free memory while it runs.
- **Keep Audio** (off): keep the recording. Needed for playback and audio clips.

Calls under two minutes with almost nothing said (test calls, dropped joins) go to the Trash; turn that off in **Settings › Notes**.

### Where things are saved

```
~/ownscribe/
  2026/
    2026-12 December/
      2026-12-03 Thu 10.00 – Vendor sync · Cutover plan/
        Notes.md          <- title, date, speakers, summary and transcript: upload this one to Glean
        Transcript.md
        Summary.md
        actions.json      <- action items
        speakers.json     <- who's who
        recording*.wav    <- only with Keep Audio
```

**Settings › Notes** can also copy each notes file to OneDrive or another folder. **Tidy…** there converts folders from older versions.

## The menu

![The TeamsWatcher menu during a call](docs/images/menu.png)

The top of the menu says what's happening, with your last call, action items due and your next meeting. Waiting for a call:

| Item | What it does |
|---|---|
| Open TeamsWatcher (⌘O) | The meetings window. |
| Start Recording (⌘R) | Record manually: the meeting app (or all Mac sound) plus your mic. |
| Start In-Person Meeting (⇧⌘R) | Record a meeting in the room on the Mac's mic; voices are told apart afterwards. |
| Record Voice Memo (⌥⌘R) | Talk through an idea; it's written up as notes and to-dos. |
| Pause Auto-Start › | For 1 hour, until tomorrow, until this call ends, or until you turn it back on. |

During a call the icon turns red and the menu offers **Live Captions** (⌥⌘L), **Bookmark This Moment** (⌃⌥B), **Stop and Transcribe** and **Discard This Call…**. **Settings › Recording** can show the call's time beside the icon, or keep the icon plain while recording.

## The meetings window

**Open TeamsWatcher** shows every meeting. The sidebar groups them by date, project or type; click a section header to collapse it (⌥-click for all). Each row shows how long the call ran and an orange count of open action items, or a person icon when voices need names.

At the top of the sidebar:

- **Live now:** the call being recorded (see [Live Captions](#live-captions)).
- **Home:** every project on one page, ranked by facts: overdue first, then what's due soonest. Each row shows what you owe, what's overdue, what you're waiting on (and for how long), the next due date and the last meeting, with the status you set. Tiles at the top count what you owe, what's due today and what you're waiting on.
- **Project status:** On track, At risk or Stalled, set only by you from the chip on Home or the project's page ("set by you · Dec 7"). TeamsWatcher never changes it. Stored in `~/.config/ownscribe/project_status.json`.
- **Today:** what you owe today and what's overdue, new items from yesterday's calls to sort (**Mine** or **Not a commitment**), what others owe you that has gone quiet for a week, then meetings recorded today, yesterday's summaries and today's calendar if it's on.
- **Ask All Meetings:** questions across all your transcripts (see [Ask My Meetings](#ask-my-meetings)).
- **I Owe** and **Waiting On:** your commitments across every project. Action items from calls go to I Owe when they're yours (or nobody's yet) and to Waiting On when someone else owes you. Items you typed in are listed too. Group by project, person, due date or source, or show one project. Every row shows where it came from. Right-click to set the owner, project or due date, add it to Reminders, or choose **Not a Commitment** to hide it for good. Nothing is ticked off or closed for you.
- **To Review:** meetings with voices to name or no summary yet. It also spots two recordings that look like one call (Teams dropped and rejoined) and offers to **Join** them.
- **Decisions, People, Topics, Weekly Digest:** pages across all your meetings (see [Across meetings](#across-meetings)).
- **Project Status:** see [Projects](#projects).

**A meeting's page** has four tabs (⌘1–⌘4): **Summary**, **Transcript**, **Follow-up Email** and **Ask**. Chips under the title show the date, length, project, who was there and what's open. Share it with **Copy Summary**, **Save as PDF**, **Word Document** or **Add Action Items to Reminders**. When the audio was kept, a playback bar shows who was talking when, with bookmarks and action items as pins.

- **Summary:** cards for the overview, key points, decisions and open questions, with action items alongside (tick them off) and chapters at the bottom. **Last time** above it shows what a weekly meeting left open the week before. **Template** rewrites it as another kind of meeting.
- **Transcript:** who said what, with translations under other-language lines and a chapters bar across the top. Click a time to play from there. Select lines and right-click to **Copy as Quote**, **Save Audio Clip** or **Remove from Transcript**.
- **Follow-up Email:** see below.
- **Ask:** questions about just this meeting.

![The transcript with its chapters bar, and the menu for selected lines](docs/images/transcript.png)

**Right-click a meeting** for **Rename…**, **Name Speakers…**, **Create Summary** or **Rewrite Summary**, **Project ›**, **Join with Previous Meeting…**, **Correct Spelling…** and **Move to Trash…**.

**Correct Spelling** fixes a misheard name or term everywhere it appears ("Will Socks" → "Will Sox"): transcript, notes, summary, action items, chapters and email, in one meeting or all of them. It can also add the right spelling to **Spell These Correctly**, so later calls get it right. Select the words in the transcript and right-click **Correct “…”** to start from the selection. From Terminal: `ownscribe correct "Will Socks" "Will Sox" --remember`.

### Follow-up email

![A follow-up email draft](docs/images/followup.png)

A draft of the email you'd send after the call: what was decided, next steps with who and when, and what's still open. Edit it in place, redraft it **More Detailed**, **Shorter**, **More Formal** or **Friendlier**, then **Copy** or **Open as Email**. Nothing is ever sent by TeamsWatcher.

**More Detailed** (or **Draft Detailed Email**) reads the whole transcript and chapters and writes the full picture for someone who missed the meeting: each topic with its specifics, decisions with their reasons, every action item, open questions and risks. It leaves out small talk and takes about 20 seconds.

## Projects

![Project Status: where a project stands, with decisions, open questions and action items](docs/images/project.png)

Put meetings under a client, team or piece of work. In **Settings › Notes**, give each project a name and the words that appear in its meetings' names ("northwind, cutover"), or pick a project from the folder button next to a meeting's title; later meetings with the same name follow it. **All meetings ▾** at the top of the sidebar then shows one project, and Ask can search just one project.

**Project Status** shows one project over the last 7, 30 or 90 days or all time, with tabs:

- **Overview:** "Where it stands" from the latest meeting, and cards for decisions, open questions, milestones, commitments, meetings, people and topics.
- **Commitments** (a card per person), **Meetings** and **Decisions**. Right-click a decision › **Mark as Scope Change…** to note what it was before and after; it's shown under the decision and listed in the weekly update.
- **Plan**, set by you and never worked out for you:
  - **Milestones:** key dates with a plain countdown ("in 5 days", "3 days past its date"). The next one shows on Home.
  - **Risks and issues:** add your own, or turn an open question from the project's calls into one. You set the severity (Low, Medium, High) and close them when they're settled.
  - **People:** who is Sponsor, Approver, Decision maker, Contributor or Informed. Add anyone from the project's meetings in one click. If nobody is named as approver, it says so.
  - **Resources:** the project's links (SOW, board, shared folder), snippets to copy in one click (a dial-in, a standard reply), and a context note for before a call.
- **Weekly Update:** **Draft Weekly Update** writes this week's status email for the client (what happened, decisions, next steps, open questions) in 10 to 30 seconds. It uses the status you set and adds **Milestones** and **Risks and issues** sections when the Plan has them. Edit, then **Copy** or **Open as Email**.

**Blocked by.** Right-click a commitment › **Blocked By** to say it waits for another open item in the same project. The row then reads "Waiting for: …", and "Unblocked" once that item is ticked off. Plans are kept in `.projects/plans.json` in your notes folder.

**Export to Markdown.** **Export** on Home (or the share button on a project page) writes one Markdown file per project into a folder you choose, plus `Index.md`: status, context note, milestones, what you owe, what you're waiting on, risks, people, decisions (with scope changes), open questions, meetings (linked to their folders), links and snippets. Good for Obsidian, a wiki, or a backup you can read. The files are written again on each export. From Terminal: `ownscribe export-markdown ~/Documents/Projects [--project Northwind]`.

## Across meetings

These pages are built from what's already saved, so they open instantly and need no model:

- **Decisions:** what each meeting decided, newest first; switch to **Open Questions** for what was left unanswered.
- **People:** everyone you've named, with what's open with them, what you've talked about and decided, and every meeting together.
- **Topics:** every meeting's chapters, with recurring ones at the top.
- **Weekly Digest:** a week on one page: meetings, hours, people, decisions, open questions and action items. **Write Highlights** adds the main points. On Friday afternoons it's saved to `Digests/` and you get a notification.
- **Last time:** when a call starts and its name matches an earlier meeting, a notification says what happened last time. With your calendar on, it comes two minutes before.

## Shortcuts in any app

These work wherever you are and never show up when you share your screen. Turn each on or off in **Settings › Recording › Shortcuts in any app**.

![Quick search over every meeting, with filters](docs/images/search.png)

**⌃⇧Space: search my meetings.** A search box over the app you're in lists every place the words were said, across every meeting, instantly. Press ↩ to open the meeting at that moment.

- Narrow it with `@ana` (what Ana said), `project:northwind`, and dates such as "today", "last week" or "monday". Mix them: `@ana labels last week`.
- The last row sends your words to Ask My Meetings. It also runs commands: "record", "stop", "bookmark", "today", "digest", "settings".

**⌃⌥A: Ask My Meetings** from anywhere.

**Emails.** Drag emails from Outlook or Mail onto the TeamsWatcher window (or drag them to the desktop first and drop the .eml files), choose a project, and the local model finds the commitments in them: what people promised you goes to Waiting On, what you promised goes to I Owe, each linking back to the email. A copy is kept in `.emails/` in your notes folder; the originals aren't moved. The same email twice is skipped, one that looks like a copy is reported, and a reply's quoted text isn't read again. Each project has an **Email** tab, and a person's page lists their emails. From Terminal: `ownscribe email import *.eml --project Northwind`.

**Looks done?** When a later meeting summary or email seems to settle an open item ("I've attached the invoice template"), the item shows **Looks done?** with the sentence and where it came from, on its row and on Today. **Mark done** ticks it off; **No** hides that suggestion for good. Nothing is closed for you. You get a notification for new ones. For something someone owes you, right-click › **Draft a Nudge…** writes a short reminder to copy into Outlook or Teams.

**Calendar invites.** With the calendar on, the invite's text (the agenda, without the Teams join block) is kept with the recording and given to the summary as context.

**⌃⌥T: add a commitment.** From any app, type what you owe (or what someone owes you, with their name), pick a project and optionally a date, and press Return. It goes to I Owe or Waiting On. Typed items are kept in `.commitments/actions.json` in your notes folder; from Terminal: `ownscribe commitments list|add|set`.

**⌃⇧W: draft a reply.** Select a message in Outlook or Teams and press ⌃⇧W. The local model drafts a reply from what was actually agreed in your meetings, and lists the meetings it used. If no meeting covers it, the draft says you'll check. Type a hint ("yes, but next week") to redraft. The same panel can **Rewrite**, **Shorten**, **Fix spelling** or **Clean up rough notes** in your own text, and **Paste into Outlook** (⌘↩) puts it back.

**Hold ⌃⌥D: dictation.** Hold, speak, let go: your words are typed where the cursor is. Tap once instead to keep listening, and tap again to finish.

- **Hold ⌃⌥⇧D to dictate and polish:** the local model takes out filler words and false starts and fixes punctuation, keeping your words.
- Say "new line", "new paragraph", "comma", "period", "question mark", "colon" or "bullet". "The period of time" stays as words.

Reading the selection and pasting need Accessibility permission (**Settings › Recording › Allow…**). Without it, copy the message first, and dictated words are left on the clipboard.

## Live Captions

![A live call: captions with translation, a question for you, and a catch-up](docs/images/live.png)

During a call, **Live Captions** (⌥⌘L) opens a floating panel, and **Live now** in the sidebar shows the same call on a full page. Both are hidden from screen sharing.

- **Captions and translation:** each side's lines as they're spoken, with a translation underneath (for example Spanish to English). Pick the languages in the panel's options.
- **For you:** when someone asks you something ("Can you send the slides by Monday?"), it's pinned at the top, with **Help Me Answer** for a suggested reply. If the page is hidden, you get a notification.
- **What did I miss?** catches you up on the last few minutes or the whole call. The lightbulb suggests questions you could ask.
- **From earlier meetings:** past meetings about what's being discussed, with the passage that matched.
- **Notes:** type a note and press Return; it's saved as a bookmark at that moment.
- **Ask about this call:** "what did they just ask me?"

Captions use Apple's on-device speech recognition and translation. They're a preview: the saved transcript is still made by Whisper after the call.

## Ask My Meetings

Ask a question across all your transcripts, like "what did we decide about the go-live date?". TeamsWatcher finds the best-matching passages and the local model writes an answer citing them; click a source to open that meeting. A typical answer takes 10 to 30 seconds.

- Name a time to narrow it: "yesterday", "last week", "my last 3 meetings".
- Use the words that were said; matching is by words.
- Each question stands alone, and the answer can be wrong. Check the sources.

From Terminal: `ownscribe ask "what did we decide about the go-live date?"` (`--project Northwind` for one project).

## Who's talking

Your own lines always carry your name. The other side is one audio track, so voices are told apart on the Mac with two small models (about 40 MB).

- **Named from the conversation:** when people are addressed or introduce themselves ("Hey Mike", "This is Dev from IT") and the same name points at the same voice at least twice, that voice is named automatically, with **Show Why** and **Undo**. A single clue becomes a suggestion.
- **Name Speakers…** on a meeting's page shows each voice with a few things they said. Type a name or click a suggestion; **Accept All** takes every suggestion. Giving two voices the same name merges them.
- **Remember voices** (off by default, **Settings › People & Language**) recognizes people you've named in later calls. Voiceprints stay in `~/.local/share/ownscribe/voices.json`.

It isn't perfect: similar voices can share a label and a bad line can split one person in two. Fix either in Name Speakers.

## Importing, in-person meetings and voice memos

- **Import:** drop any audio or video file on the window, or use the toolbar's import button. It's transcribed, summarized and listed under the day it was recorded.
- **In-person meeting** (⇧⌘R): records the room on the Mac's mic; name the voices afterwards. Put the Mac in the middle of the table.
- **Voice memo** (⌥⌘R): written up as notes and to-dos, with no follow-up email.

## Older meetings

**Settings › Notes › Review Older Meetings** writes the summaries, action items and chapters missing from meetings recorded before summaries were on. It goes newest first, about a minute per meeting, pauses during calls, and **Stop** keeps what's done. Meetings named only after the app get a title from their summary, and a name shared by many meetings gets its topic added ("Teams NRC · Label printing"). From Terminal: `ownscribe backfill --plan`, then `ownscribe backfill`.

## Languages

Transcription is English by default. Turn on Spanish (or enter codes such as `pt` or `fr`) in **Settings › People & Language**, and calls can switch languages at any point: each stretch of speech is transcribed in the language it was spoken in, with an English translation underneath. Only turn on languages your calls actually use.

**Spell These Correctly**, in the same tab, lists names and terms that transcription, summaries, drafts, dictation and live captions should get right.

## Meeting apps

Teams, Zoom and Webex are on by default; Slack huddles and browsers (Chrome, Edge, Safari) can be turned on in **Settings › Recording**, and **Add App…** adds others by bundle ID. Recording starts once the app has held the mic for 10 seconds and stops 30 seconds after it lets go. Only the meeting app's audio and your mic are recorded. **Use a headset when you can**: on laptop speakers your mic also picks up the other side.

## Claude and other AI agents (MCP)

`ownscribe mcp` is a read-only MCP server for Claude Code or Claude desktop:

```
claude mcp add ownscribe -- ~/.local/bin/ownscribe mcp
```

Tools: `list_meetings`, `search_meetings`, `get_meeting`, `list_action_items`, `list_decisions`, `list_people`, `list_topics`, `project_status`, `weekly_digest` and `meeting_brief`. Prompts: **brief** (before a meeting), **recall** (what did we say about…) and **week** (your week).

The server never changes anything, but **whatever Claude reads from your meetings is sent to Claude**. Don't use it for calls that must stay on the Mac.

## Settings

![Settings](docs/images/settings.png)

Everything is set in the app (**Settings…**, ⌘,); you never need to edit a file.

| Tab | What's there |
|---|---|
| **Recording** | What's written after each call, which apps start a recording, live captions and other options during a call, the calendar, briefs and weekly digest, and the shortcuts in any app |
| **People & Language** | Your name, telling voices apart and naming them, remembered voices, languages and translation, Spell These Correctly, the Whisper model |
| **Notes** | The recordings folder, meeting names, the notes file and an extra copy, projects, Review Older Meetings, skipping short calls, Tidy |
| **About** | Appearance, version and updates, logs, the welcome tour |

Settings are stored in `~/.config/teamswatcher/config.json` and `~/.config/ownscribe/config.toml`. Updates never overwrite your changes to the latter; new defaults are saved alongside as `config.toml.new`.

## Troubleshooting

**"No audio was captured," or only your side is in the transcript.** In System Settings › Privacy & Security › Screen & System Audio Recording, turn TeamsWatcher off and on, then quit and reopen it. This is common after an update unless you've run `make-signing-cert.sh`.

**Testing it.** In Teams, Settings › Devices › Make a test call starts a recording like a real meeting.

**A call wasn't detected, or got the wrong name.** During a call, choose **Settings › About › Log Audio Processes**. The meeting app should be listed with `in=true`, along with its window titles.

**⌃⌥B does nothing.** Another app may use the shortcut (the log says so at startup). **Bookmark This Moment** in the menu still works.

**Logs** are in `~/Library/Logs/TeamsWatcher/`: `teamswatcher.log`, one `ownscribe-*.log` per recording and one `update-*.log` per update.

## Uninstall

```
teamswatcher-uninstall
brew uninstall teamswatcher
```

Your recordings in `~/ownscribe` are kept.

## Privacy and consent

Audio, transcripts and summaries never leave the Mac unless you copy the notes to a synced folder, upload them yourself or connect an AI agent over MCP. The only downloads are the Whisper, summary and speaker models, once each.

Tell people when you're transcribing a call, especially clients; some places and companies require everyone's consent. Remembered voiceprints are biometric data in many places: tell people, follow your company's rules, and use **Forget All Remembered Voices…** when someone asks.

---

## For maintainers

| Path | What it is |
|---|---|
| `*.swift`, `Info.plist`, `build.sh` | The menu bar app: `main.swift` (menu, hotkeys, notifications), `Library.swift` (meetings window), `Insights.swift`, `Projects.swift`, `Integrations.swift`, `LiveCaptions.swift`, `Speakers.swift`, `Ask.swift`, `QuickSearch.swift`, `Draft.swift`, `Dictation.swift`, `Settings.swift`, `Welcome.swift` |
| `ownscribe/` | The ownscribe fork: transcription, speakers, summaries, action items, `ask`, `update`, `correct`, the MCP server. See `ownscribe/FORK.md`. |
| `ownscribe-config.toml` | Default transcription settings installed by setup |
| `teamswatcher-setup`, `install.sh`, `uninstall.sh` | Setup and removal |
| `Formula/teamswatcher.rb` | The Homebrew formula (this repo is its own tap) |
| `release.sh` | Publishes a release |
| `tools/screenshots/` | The README pictures, drawn with made-up data in `screens.html` and rendered to `docs/images/` by `node tools/screenshots/render.js` (Playwright, or playwright-core with Edge or Chrome) |
| `AppIcon.png`, `tools/make_icon.py` | The app icon and the script that draws it |

**Publishing a release:** commit, push, then `./release.sh 0.9.0` (the next version). It tags the commit, points the formula at the release and pushes; users get it from Check for Updates. The repo must stay public and named `homebrew-teamswatcher`.

**Tests:** `cd ownscribe && uv run pytest` and `uv run ruff check src tests`. The Swift app has no automated tests, so check `./build.sh` before releasing.

Telling speakers apart uses sherpa-onnx (pyannote segmentation 3.0 and 3D-Speaker CAM++) on the "Them" track only, downloaded from sherpa-onnx's GitHub releases with pinned SHA-256 checksums.
