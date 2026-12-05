# TeamsWatcher

A Mac menu bar app that records your meetings and turns them into notes, entirely on your Mac.

When a meeting app (Microsoft Teams, Zoom or Webex) opens your microphone, TeamsWatcher starts recording. When the call ends, it transcribes the call with the people labeled, writes the summary, action items and a follow-up email draft, and saves everything in one folder. It uses a bundled fork of [ownscribe](ownscribe/FORK.md). No audio or text is sent to any outside service.

Requires an Apple Silicon Mac with macOS 14.2 or later.

![The TeamsWatcher window: a meeting's summary, open questions and chapters](docs/images/meetings.png)

## What you get for each call

- **A transcript that shows who's talking.** Your mic and the call audio are recorded as separate tracks, so your lines are labeled with your name. The other people are told apart by voice and labeled Speaker 1, Speaker 2 and so on (just "Them" when only one other person spoke). After the call, choose **Name Speakers…** to give them names; the transcript, notes and summary are updated. See [Who's talking](#whos-talking).
- **Fast, local transcription.** Whisper large-v3-turbo runs on the Mac's GPU.
- **Mixed-language calls, if you need them.** Transcription is English by default. Turn on Spanish (or other languages) and people can switch languages at any point; each stretch of speech is transcribed in the language it was spoken in.
- **A notes file ready to upload to Glean.** It holds the title, date, duration, app and speakers, then the summary (if on) and the transcript.
- **The real meeting name.** Teams names its meeting window after the meeting, and TeamsWatcher uses that for the folder and notes, so you get "Weekly cutover sync" instead of "Microsoft Teams call". No calendar access is needed.
- **Bookmarks.** Press **⌃⌥B** (Control-Option-B) in any app during a call to mark something important. You hear a short sound and the menu bar icon briefly turns into a bookmark. Bookmarks show up as ★ lines in the transcript and in a **Bookmarks** list at the top of the notes, and the summary (if on) makes sure to cover them.
- **Live captions, if you want them.** A floating window shows what you and the others are saying as it's said, and can translate each line (for example Spanish to English). See [Live Captions](#live-captions).
- **Ask My Meetings.** Ask questions across all your transcripts, like "what did we decide about the go-live date?" or "what was I asked to do last week?". The local model answers and lists the meetings it used; click one to open its notes.
- **A notification when it's done.** Clicking it opens Finder at that recording's folder, with the notes selected, or the meeting in the TeamsWatcher window with **Name Speakers** open when there are voices to name. Its buttons (hover over it, or click **Options**) are **Open Notes**, **Open Follow-up Email** and, when voices are left, **Name Speakers**.
- **A short tour the first time.** Five pages on what TeamsWatcher does and the shortcuts; **Settings › About › Show Again** brings it back.

Two options are in the menu (a checkmark shows when they're on):

- **Create Summary (on by default):** after each call, the local AI model (Qwen 3.6 35B-A3B) writes the summary, with key points, decisions and open questions, plus the action items, chapters and a follow-up email draft. The first call downloads the model, about 21 GB, so it takes longer. It needs about 24 GB of free memory while it runs and is freed again when it's done. Updating from a version where this was off turns it on once; turn it off from the menu, and choose which of these you want in **Settings**.
- **Keep Audio (off by default):** keep the audio files. When it's off, audio is deleted once it's transcribed. Audio clips need it on.

Both are remembered between calls. Changing one during a call applies to that call, as long as you change it before the call ends.

## Where things are saved

Recordings are grouped by year and month, and each gets one folder named with the date, weekday, time and title:

```
~/ownscribe/
  2026/
    2026-10 October/
      2026-10-19 Mon 14.05 – Spec handoff/
        Notes.md          <- the notes: upload this one to Glean
        Transcript.md
        Summary.md        <- only with Create Summary
        speakers.json     <- who's who, for Name Speakers
        recording.wav, recording.me.wav,
        recording.them.wav   <- only with Keep Audio
      2026-10-20 Tue 09.30 – Go-live date and cutover plan/
        ...
```

The title is the meeting's name from the Teams window. Otherwise the local model writes one from what was said (for example "Go-live date and cutover plan"), and if the model hasn't been downloaded yet, it's the app's name, such as "Microsoft Teams call". While a call is still being recorded, the folder is just the date and time, and it gets its title when processing finishes. The copy of the notes in OneDrive (if on) is named after the folder, since a folder of files all called Notes.md wouldn't help there.

**Cleaning up older recordings:** older versions used folder names like `2026-10-19 1405 - Spec handoff` or `2026-10-19_1405_spec-handoff`, all in one folder, and versions before 0.4 kept notes in a separate `Exports` folder. Choose **Tidy…** in **Settings › Notes** to convert them. It shows what will change before doing anything: it renames old folders and moves them into year and month folders, renames their files to Notes.md, Transcript.md and Summary.md, moves each notes file from `Exports` into its recording's folder, and removes empty folders left by failed recordings. It only deletes empty folders and never touches a recording made in the last 10 minutes. From Terminal, the same thing is `ownscribe tidy` to preview and `ownscribe tidy --apply` to make the changes.

## The menu

![The TeamsWatcher menu during a call](docs/images/menu.png)

The menu stays short: the TeamsWatcher window has everything else. The top of the menu says what's happening ("Watching Teams, Zoom and Webex", with your last call under it, and a third line when action items are overdue or due today, plus your next meeting when the calendar is on), and **Open TeamsWatcher** shows what's waiting for you ("2 voices to name · 5 action items").

**Waiting for a call:**

| Item | What it does |
|---|---|
| Open TeamsWatcher (⌘O) | The meetings window (see below). |
| Start Recording (⌘R) | Record manually. With no meeting app on the mic, this records all sound the Mac plays, plus your mic, until you stop it. |
| Start In-Person Meeting (⇧⌘R) | Record a meeting in the room on the Mac's mic, until you stop it. The voices are told apart afterwards, just like the other side of a call. |
| Record Voice Memo (⌥⌘R) | Talk through an idea or a to-do list, until you stop it. It's written up as notes: a summary, key points and to-dos (no follow-up email). |
| Pause Auto-Start › | **For 1 Hour**, **Until Tomorrow** (7 am) or **Until I Turn It Back On**; while a meeting app has the mic, also **Until This Call Ends**. **Resume Auto-Start** turns it back on. |
| Create Summary / Keep Audio | The two options above. |
| Settings… (⌘,) / Quit (⌘Q) | |

**During a call**, the call's own controls replace Start and Pause, and the menu bar icon turns red (**Settings › Recording › Show the call's time in the menu bar** adds a timer beside it; it's off because the menu bar shows when you share your whole screen):

| Item | What it does |
|---|---|
| Live Captions (⌥⌘L) | Show or hide the Live Captions panel (see below). Option-click to open the call in the TeamsWatcher window instead. |
| Bookmark This Moment (⌃⌥B) | Mark the current moment as important; the count shows how many so far. The shortcut works in any app. |
| Stop and Transcribe | Stop and write it up. Stopping during a call doesn't start again until that call ends; Start Recording picks it back up. |
| Discard This Call… | Stop and delete what was recorded, after asking. Nothing is transcribed or saved, and it doesn't start again until the call ends. |

Where the other commands went: **Ask My Meetings** is in the window's sidebar (and ⌃⌥A from any app); **Name Speakers** is on each meeting's page; **Import Recording** is the window's toolbar button; **Tidy** and the recordings folder are in **Settings › Notes**; **Check for Updates**, the logs and **Log Audio Processes** are in **Settings › About**. Updates are also checked weekly on their own, and you're only told when one is available.

The menu bar icon shows what's happening: microphone = watching, red microphone = recording, hourglass = processing, crossed-out microphone = paused.

## Install

```
brew tap pbarcio/teamswatcher
brew trust pbarcio/teamswatcher
brew install pbarcio/teamswatcher/teamswatcher
teamswatcher-setup
```

`brew install` builds the app on your Mac, so you need Xcode Command Line Tools first (`xcode-select --install`). `teamswatcher-setup` then:

- installs the bundled ownscribe fork and builds its audio capture helper
- writes the transcription settings to `~/.config/ownscribe/config.toml`, backing up any existing file
- downloads the Whisper model (no accounts or tokens needed)
- puts TeamsWatcher in /Applications (or ~/Applications if you aren't an admin), starts it, and adds it to Login Items

**One-time permissions:** choose **Start Recording** from the menu bar icon and allow the **Microphone** and **Screen & System Audio Recording** prompts. Allow notifications too, so the notifications can be clicked. Then choose **Stop and Transcribe**, and quit and reopen TeamsWatcher.

To install from a git checkout instead (for example, to try changes), clone the repo and run `./install.sh`.

## Updating

TeamsWatcher checks once a week and tells you when an update is out; **Check Now** in **Settings › About** checks straight away. If a new release is out, TeamsWatcher offers to install it and restarts if the app itself changed. Updates wait until any call has finished processing.

**Keep permissions across updates:** run this once:

```
~/src/homebrew-teamswatcher/tools/make-signing-cert.sh
~/src/homebrew-teamswatcher/install.sh --rebuild
```

It makes a self-signed certificate called "TeamsWatcher Local Signing" in your login keychain, and every build is then signed with it. macOS recognises each update as the same app and keeps its Accessibility, Microphone, Screen Recording and Calendar permissions. Allow them one last time after that rebuild. The certificate stays on your Mac and only signs TeamsWatcher; delete it in Keychain Access to go back. The first build after making it may ask whether codesign can use the key: choose **Always Allow**.

Without it, each build is signed ad hoc, so whenever the app itself changes macOS asks for its permissions again. If recordings come out silent after an update, see Troubleshooting.

Newer versions of Homebrew won't install anything from a tap until you trust it. If Check for Updates… says so, run `brew trust pbarcio/teamswatcher` once.

From Terminal, the equivalent is `brew update && brew upgrade teamswatcher && teamswatcher-setup`. Run `brew update` first, because Homebrew only checks for new releases about once a day on its own.

## The meetings window

**Open TeamsWatcher** shows every recorded meeting in one window:

- **Right-click a meeting** in the sidebar for **Open Notes**, **Show in Finder**, **Rename…** (the folder and notes get the new name; the date and time stay), **Name Speakers…**, **Create Summary** or **Rewrite Summary**, **Project ›**, **Join with Previous Meeting…**, **Correct Spelling…**, **Copy Title** and **Move to Trash…** (also ⌫). Moving to the Trash asks first, and you can put the meeting back from the Trash. From Terminal: `ownscribe rename "<recording folder>" "New title"`.
- **Group and filter:** the button above the list groups meetings by **Date** (Today, Yesterday, This Week, Last Week, then by month), **Project** or **Type** (calls, in person, voice memos), and shows all meetings or just one type. Click anywhere on a section's header to collapse or expand it (⌥-click for all of them); **Collapse All** and **Expand All** are in the same menu. Each meeting has an icon for its type.
- **Sidebar:** meetings newest first. Under each title, the date and how long the call ran ("42 min"). On the right, an orange count of open action items, or a person icon when voices still need names; "no summary" when there isn't one. The search box matches titles straight away, and everything said or summarized once the transcripts are read (a second or two).
- **Live now:** while a call is being recorded, the top of the sidebar shows it in red with a timer, and opens the live call page (see Live Captions).
- **Ask All Meetings:** questions across all your transcripts (see Ask My Meetings).
- **To Review:** meetings with voices to name or no summary yet, each with **Name Speakers…** or **Create Summary**. The ✕ on a row (or **Dismiss…** for all of them, or everything older than a week or a month) takes a meeting off the list without changing it. When two recordings look like one call (Teams dropped and rejoined, or a join that came just before the real call), **Looks like one call** offers **Join** or **Not the Same**. With many meetings missing notes, a link to **Review Older Meetings** appears.
- **Join two recordings:** the second's transcript is added after the first's with its times moved on, its unnamed voices numbered on, its action items carried over and the audio joined; the summary, chapters and follow-up email are written again for the whole call. The second folder goes to the Trash. From Terminal: `ownscribe merge "<first folder>" "<second folder>" --summarize`.
- **Very short calls are skipped:** a call under two minutes with almost nothing said (a test call, a join that was dropped at once) goes to the Trash instead of the list. Turn it off in **Settings › Notes**.
- **Today:** what you recorded today, yesterday's meetings with their summaries, what you promised people, and every open action item (see Today).
- **Decisions, People, Topics and Weekly Digest:** pages across all your meetings (see below).
- **Project Status:** where one project stands, and a weekly update email for the client (see Projects).
- **Projects:** when you have projects, **All meetings ▾** above the list shows just one project's meetings, here and on the Decisions, People and Topics pages. A meeting's project is shown, and changed, next to its title (see Projects).
- **Share** (the arrow next to a meeting's title): **Copy Summary** for pasting into Teams, Slack, Outlook or Word; **Save as PDF** or **Word Document**; **Add Action Items to Reminders** (each item once, with its due date and the meeting in the notes).
- **Import:** the arrow-into-tray button in the toolbar, or drop audio and video files on the window (see Importing recordings).
- **Last time:** above a summary, a meeting you have every week shows what was decided, still open and still to do the time before. Click to expand it.
- **The meeting's page** has four tabs: **Summary**, **Transcript**, **Follow-up Email** and **Ask**. Under the title, small chips show the date, how long it ran, the type, the project, who was there (hover for everyone), the languages and how many items are still open. At the top right: name the speakers, the project, Share, open the notes file, and show it in Finder. When voices still need names, a banner under the title offers **Name Speakers…**.
- **Playback bar:** when the recording was kept, a bar along the bottom of the meeting page plays it: play/pause, back and forward 15 seconds, a slider to scrub through the call, where you are and how long it is, and the speed (1×, 1.25×, 1.5×, 2×). Above the controls, a strip shows who was talking when, one colour per person (the same colours as the transcript), with a star for each bookmark and a green pin for each action item. Hover for the time and who's speaking; click to go there; click a pin to play from it.
- **Keyboard:** ⌘1 to ⌘4 switch tabs, ⌘F finds in the transcript, ⌘[ and ⌘] go to the previous and next meeting, and ↑ ↓ move through the list when it's selected.
- **Summary:** shown as cards: the overview across the top, then key points, decisions, open questions and the rest side by side when the window is wide enough. Sections that just say "None" are left out and listed in one line. The switch at the top left shows it as one page instead. The summary includes **Open Questions** (things raised but not settled). If there isn't one, **Create Summary** makes it with the local model. The summary is written for the kind of meeting, picked from its title: one-on-one ("1:1", "one-on-one"), stand-up, client or vendor call ("client", "vendor", "kickoff", "demo"…), project check-in ("check-in", "status", "go-live", "planning"…), or a general meeting. **Template** above the summary rewrites it as another kind; the folder keeps its name.
- **Summary** also lists the meeting's **Chapters** at the bottom: each topic, with a line on what was said. Click a chapter's time to jump to it in the transcript.
- **Transcript:** who said what, with translations under other-language lines and search matches highlighted. If the recording was kept (Keep Audio), click a time to play from there; the line being played is highlighted and the transcript follows along. A bar across the top shows the meeting's chapters, sized by how long each ran, with a star for each bookmark; hover for what was said, click to jump there. Each chapter also gets a heading in the transcript. Under the bar, each speaker's colour and share of the talking ("Ana 42%"), and **Jump to ▾** for any chapter. Chapters are found after each call when the summary model is downloaded; for older meetings, click **Find Chapters**.
- **Quotes, clips and removing things:** select some lines in the transcript and right-click:
  - **Copy as Quote** copies what was said with who said it, the meeting and the time, ready to paste into a chat or email.
  - **Save Audio Clip** saves that stretch of the recording as an .m4a in the meeting's `Clips` folder and shows it in Finder (only when the recording was saved).
  - **Correct “…”** (when you select a name or a few words) fixes a misheard name or term, like "Will Socks" → "Will Sox". It replaces whole words in the transcript, notes, summary, action items, chapters and follow-up email, in this meeting or every meeting (it shows how many first), and can add the right spelling to **Spell These Correctly** so later calls get it right. It's also on the meeting's right-click menu as **Correct Spelling…**. An extra copy of the notes elsewhere (**copy_to**) isn't changed. From Terminal: `ownscribe correct "Will Socks" "Will Sox" --remember` (`--folder` for one meeting, `--dry-run` to count).
  - **Remove from Transcript** takes those lines out of the transcript and the notes file, and silences the recording there, after asking first. It can't be undone. The summary, action items and follow-up email aren't changed; click **Rewrite Summary** afterwards if they mention it. A copy of the notes elsewhere (the **copy_to** setting) isn't changed either. From Terminal: `ownscribe cut "<recording folder>" 12:30 14:05`.
- **Action items** sit beside the summary, each with who, by when and a link to the moment. Tick items off; ticking writes to the meeting's `actions.json`. The **Action Items** row at the top of the sidebar lists open items from every meeting; click an item's time to jump to that moment in the transcript.
- **Follow-up Email:** a draft of the email you'd send the others: thanks, what was decided, next steps with who and when, and what's still open. It's written after the summary, from the summary and action items. Edit it in place, redraft it **More Detailed**, **Shorter**, **More Formal** or **Friendlier**, then **Copy** it or **Open as Email** (a new message in your email app; add the recipients there). **More Detailed** (also **Draft Detailed Email** when there's no draft yet) reads the transcript and chapters as well as the summary and writes the full picture for anyone who missed the meeting: each topic with its specifics, decisions with their reasons, every action item with its owner, open questions and risks, and next steps, in about 350 to 700 words. It leaves out small talk and personal remarks, and takes about 20 seconds. Nothing is ever sent by TeamsWatcher. From Terminal: `ownscribe followup "<recording folder>" --style shorter` (or `detailed`).
- **Ask:** questions about just this meeting, answered by the local model.


![The transcript with its chapters bar, and the menu for selected lines](docs/images/transcript.png)

![A follow-up email draft](docs/images/followup.png)

## Across meetings

The rows under **Action Items** in the sidebar look across every meeting. They're built from what's already saved (summaries, chapters, action items and named speakers), so they open in a moment and need no AI model.

- **Decisions:** what was decided in each meeting, newest first, with a filter box. Switch to **Open Questions** for the things meetings left unanswered. Click a time to see where it was said.
- **People:** everyone you've named in a meeting, most met first. Pick someone to see what's open with them (action items they own), what you've talked about lately, what you decided together and every meeting with them.
- **Topics:** the chapters of every meeting, with the ones that come up again and again at the top. Click a meeting to jump to that chapter.
- **Weekly Digest:** a week on one page: how many meetings and hours, who you spent most time with, decisions, open questions, action items still open and done, and each meeting's topics. Step through weeks with the arrows. **Write Highlights** adds the week's most important points, written by the local model. **Save as File** saves it as `Digests/2026-W49.md` in your recordings folder. On Friday afternoons TeamsWatcher saves the week's digest (with highlights when summaries are on) and sends a notification; turn it off in Settings.
- **Last time in this meeting:** when a call starts and the meeting's name matches an earlier one (dates and numbers in the name are ignored, so "Weekly sync 3 Dec" matches "Weekly sync 26 Nov"), a notification says what happened last time, and the live page shows the decisions, open questions and to-dos from then.

People appear once their voices are named (or an action item is given to them), and decisions and open questions come from the summary, so meetings without a summary don't add any.

From Terminal: `ownscribe index`, `ownscribe brief --title "Weekly sync"`, `ownscribe digest --week 2026-W49 --highlights --save`.

## Today

The sidebar's **Today** page needs no calendar. It shows:

- **Recorded today:** the meetings you've recorded so far today.
- **Yesterday** (or **Last time: Friday Dec 4** after a weekend or day off): each meeting from the last day you had any, with the first paragraph of its summary.
- **You promised:** the action items you own (your name from **Settings › People & Language**), overdue first, with where you said it.
- **Open action items** (everyone else's, once your name is known): **Overdue** and **Due this week** first, then the rest. Tick them off here; **from Weekly sync · Thursday Dec 3** jumps to where each was said.
- How many meetings still need a summary or voices named, linking to **To Review**.

## Calendar

Off by default. Turn on **Use my calendar** in **Settings → Recording → Before and after calls** and TeamsWatcher reads Apple's Calendar app on your Mac (macOS asks for full calendar access). For Outlook and Teams meetings to be there, add your work account in **System Settings → Internet Accounts**, or subscribe to your Outlook calendar in Calendar. Nothing leaves your Mac.

- **Meeting names:** a recording is named after the calendar meeting going on, when the meeting window doesn't give a name.
- **Who was invited:** saved with the recording; when you name voices, **Invited ▾** next to each name offers them.
- **Today:** the **Today** page adds today's calendar meetings at the top, with who's coming, what happened last time (for a meeting you've had before), and the recording once it's made.
- **Before a meeting:** about two minutes before a meeting you've had before, a notification says what happened last time; click it for the Today page.

Turn it off again in the same place. Declined meetings and all-day events are left out.

## Importing recordings

Use the import button in the TeamsWatcher window's toolbar or drop files on the window. Any audio or video file works (a Zoom or Teams recording, a phone voice memo, a webinar): it's transcribed with the voices told apart, summarized, and listed under the day it was recorded. **Import Voice Memo…** writes it up as notes and to-dos instead. The original file is left where it is. It takes a few minutes per hour of audio.

From Terminal: `ownscribe import ~/Downloads/call.mp4 --title "Vendor demo"` (`--memo` for a voice memo, `--started 2026-12-04T10:00` to set when it was recorded).

## Projects

Put meetings under a client, team or piece of work:

- **Settings → Projects:** give each project a name and the words that appear in its meetings' names (for example "northwind, cutover"). With no words, the project's own name is used.
- **On a meeting's page:** the folder button next to the title picks a project, makes a new one, or sets **No Project**. Later meetings with the same name (ignoring dates) follow it.
- **Then:** **All meetings ▾** at the top of the sidebar shows one project's meetings and narrows the Decisions, People and Topics pages; **Ask My Meetings** can search just one project.
- **Project Status** (in the sidebar, once you have a project): a page per project laid out like a meeting's summary. Pick the project from its name at the top and the period (7, 30 or 90 days, or all time). Chips under the name show the meetings, hours, people, when it last met, and what's open. Tabs:
  - **Overview:** "Where it stands" from the latest meeting, then cards for decisions, open questions, action items, meetings, people and topics, each with **See all**.
  - **Decisions** and **Open Questions:** grouped by meeting, with a filter box; click a time to hear where it was said.
  - **Action Items:** a card per person (yours first). Tick items off here; **All** shows the done ones too.
  - **Meetings:** each meeting with the start of its summary and what it decided and left open.
  - **Weekly Update:** **Draft Weekly Update** has the local model write this week's (or two weeks') status email for the client: what happened, decisions, next steps with who and when, open questions. Edit it, then **Copy** or **Open as Email**. Nothing is sent by TeamsWatcher. It takes 10 to 30 seconds.

From Terminal: `ownscribe project "<recording folder>" Northwind` (`--none`, `--auto`), `ownscribe ask --project Northwind "what's still open?"`, `ownscribe update --project Northwind --days 7`.

## Shortcuts in any app

These work wherever you are, not just in TeamsWatcher. Turn each one on or off in **Settings › Recording › Shortcuts in any app**. None of them show up when you share your screen.

**⌃⇧Space: search my meetings.** A search box opens over the app you're in. Type a few words and it lists every place they were said, across every meeting's transcript and summary, with the meeting, date and time. Press ↩ to open the meeting at that moment. It's instant because it's plain word matching, no model. It also runs commands: type "record", "stop", "bookmark", "today", "action items", "digest" or "settings".

- **Narrow it down:** `@ana` or `person:ana` finds what Ana said (and meetings she spoke in), `project:teva` keeps to one project, and "today", "yesterday", "this week", "last week", "this month" or a weekday ("monday") keeps to those dates. Mix them: `@ana labels last week`. With only filters, it lists the matching meetings. The filters show as chips under the search box. The last row passes what you typed to **Ask My Meetings** for an answer written by the local model.

**⌃⇧W: draft a reply.** Select a message in Outlook or Teams (a client's email, a chat) and press ⌃⇧W. TeamsWatcher looks through your last six months of meetings for what was said about it, and the local model drafts a reply from what was actually agreed. The meetings it used are listed under the draft; click one to check it. If no meeting covers it, the draft says you'll check and follow up instead of making something up.

- **What do you want to say?** Type a hint ("yes, but next week") and press ↩ to redraft with it.
- **Rewrite, Shorten, Fix spelling, Clean up rough notes:** the same panel edits your own text instead. Select what you wrote, press ⌃⇧W, and pick one.
- **Paste into Outlook** (⌘↩) puts the draft back where you were. You can edit it in the panel first.
- A draft takes about 5 to 15 seconds. Nothing leaves your Mac.

**Hold ⌃⌥D: dictation.** Hold the keys, speak, let go: your words are typed where the cursor is, in any app. Tap once (instead of holding) to keep it listening while you think, and tap again to finish. It uses macOS's on-device speech model (the one Live Captions use, macOS 26), in the language set for Live Captions. The first time, macOS asks for the microphone.

- **Hold ⌃⌥⇧D: dictate and polish.** The same, then the local model tidies it before it's typed: filler words ("um", "you know") and false starts go, punctuation and paragraphs are fixed, your words stay. It adds a few seconds. If the model isn't there, it types what you said.
- **Say punctuation and layout:** "new line", "new paragraph", "comma", "period" (or "full stop"), "question mark", "exclamation mark", "colon" and "bullet". "The period of time" stays as words.
- The names and terms in **Spell These Correctly** help it hear them right.

**Reading the selection and pasting** need Accessibility permission (**Settings › Recording › Read the selection and paste for you › Allow…**). It's optional. Without it, copy the message (⌘C) before pressing ⌃⇧W, and dictated words are left on the clipboard for you to paste with ⌘V. Updates keep it once you've run `tools/make-signing-cert.sh` (see Updating).

From Terminal: `ownscribe draft --text-file message.txt` (add `--mode rewrite`, `shorten`, `fix` or `polish`, or `--note "yes, but next week"`).

## In-person meetings and voice memos

**Start In-Person Meeting** (⇧⌘R) records a meeting in the room with you on the Mac's microphone, until you choose **Stop and Write Up**. Everyone is on the same mic, so all of it is transcribed and the voices are told apart afterwards: name them with **Name Speakers…** on the meeting's page, as you would for a call. Put the Mac in the middle of the table for the best results.

**Record Voice Memo** is for talking through an idea, a plan or a to-do list on your own. It's transcribed as you, and summarized as notes: what it's about, key points and to-dos. No follow-up email is drafted.

Both are saved, searched and summarized like calls. From Terminal: `ownscribe --kind room` or `ownscribe --kind memo`.

## Ask My Meetings

Choose **Ask All Meetings** in the TeamsWatcher window's sidebar (or press ⌃⌥A in any app) and type a question. TeamsWatcher finds the passages of your transcripts that best match it and has the local model (the same one Create Summary uses) write an answer, citing them as [1], [2] and so on. Under the answer, each source shows the meeting and where in it the passage starts; click it to open that meeting's notes. Nothing leaves your Mac.

- **Name a time to narrow it down:** "today", "yesterday", "this week", "last week", "on Monday", "past 10 days". "The last meeting", "my latest call" or "my last 3 meetings" means just your most recent recordings.
- **Use the words that were said.** Matching is by words, so "go-live date" finds the passage where people said "go-live". Names of people help if they were said aloud, or once you've named the speakers in that recording.
- **Each question stands alone.** It doesn't remember the previous question, so "and what about Friday?" won't work; ask in full.
- **Speed:** a typical answer takes 10 to 30 seconds on a recent Mac (most of it is the model reading the passages), and it appears as it's written. The first question downloads the model, about 21 GB, unless Create Summary already did.
- **It can be wrong.** It only sees the best-matching passages, not every transcript in full. Check the sources before acting on anything important.

From Terminal: `ownscribe ask "what did we decide about the go-live date?"`.

## Who's talking

Your own lines always carry your name. Everyone else comes from the call audio, which is one track, so TeamsWatcher tells them apart by voice, on the Mac, with two small models (about 40 MB, downloaded once during setup):

- Each different voice gets a label: Speaker 1, Speaker 2, … in the order they first spoke. If only one other person spoke, they stay "Them".
- **Name them after the call.** When a recording has voices to name, the notification says so; click it, or choose **Name Speakers…** on the meeting's page (or in **To Review**). For each voice you see how long they spoke and a few things they said. Type a name, or click a suggestion: the local model suggests names when people are addressed by name in the call ("Thanks, Sarah"). Giving two voices the same name merges them, which fixes a person the model split in two.
- **Named from the conversation.** After each call, TeamsWatcher looks for people being addressed or introducing themselves ("Hey Mike", "Thanks, Sarah", "This is Dev from IT") and works out which voice answered. When the same name points at the same voice on at least two separate lines, and at no other voice, that voice is named on its own; the meeting page says "named from the conversation" with **Show Why** and **Undo**. A single clue, or clues that disagree, become a suggestion instead. Turn it off in **Settings › People & Language › Name voices from the conversation**. Long calls are read in full for this. For older meetings, the clues are found the first time you open them.
- **See why, accept all.** In Name Speakers, each suggestion shows the lines it came from ("Why:"); **Accept All** takes every suggestion at once.
- **Remember voices (off by default).** Turn it on in **Settings › People & Language** and each person you name is remembered by voice and labeled automatically in later calls ("recognized by voice" in the Name Speakers window). A voice that only roughly matches is offered as a suggestion instead. Voiceprints are kept in `~/.local/share/ownscribe/voices.json` on your Mac, readable only by you. **Forget All Remembered Voices…** in Settings removes them; from Terminal, `ownscribe voices list` and `ownscribe voices forget "Sarah"`.
- It isn't perfect. Two similar voices can get one label, and someone on a bad line can get two. Crosstalk lines go to whoever was loudest. Rename or merge in Name Speakers.
- Telling voices apart adds a few minutes per hour of call (about 5 minutes per hour on a 4-core test machine; less on an M-series Mac). Turn it off in **Settings › People & Language** to get the old "Them" labels.

From Terminal: `ownscribe speakers name "<recording folder>" "Speaker 1=Sarah" "Speaker 2=Dev"`, `ownscribe speakers clues "<recording folder>"` to see the clues (`--apply` to name from them, `--undo Mike` to take one back).

## Live Captions

![A live call in the TeamsWatcher window: captions with translation, a catch-up and notes](docs/images/live.png)

During a call, choose **Live Captions** from the menu (⌥⌘L) for a dark panel that floats over the meeting app: the timer and meeting name, a **Bookmark** button and one options button at the top, the captions with each side's name in colour and translations in grey under the original, then one box for notes and questions, switched with **Note** / **Ask**, beside **What did I miss?**. **Settings › Recording › Show Live Captions when a recording starts** opens it automatically. **Live now** at the top of the TeamsWatcher window's sidebar shows the same call on a full page.

- **Captions settle instead of jumping.** New words fade in as they're heard and stay grey until they're final, then the line settles in place; translations fade in under it. The page scrolls with the call. Scroll up to read back and it stops following; **Jump to Live** returns. (With Reduce Motion on, words just appear.)
- **Panel and page:** the page's pop-out button opens the panel; **Open in TeamsWatcher Window** in the panel's options opens the page. Option-click **Live Captions** in the menu to go straight to the page.
- **Hidden from screen sharing.** The panel, and the TeamsWatcher window while a call is recorded, are kept out of screen sharing and screen recordings, so your captions and notes don't appear when you share your screen.
- **Options** (the sliders button) open under the header: spoken language, translation, text size and what to show first:
- **Spoken:** the language of the call. Live captions follow one language at a time; switch it mid-call if the conversation changes language.
- **Translate to:** adds a translation under each line, updated a few times a second while the sentence is still being spoken and corrected once it's finished. **Show the Translation First** puts the translation in large type with what was said under it. The first time you pick a language pair, macOS asks to download it.
- **Larger Text**, **Smaller Text** and **Clear Captions** are in the same menu. The bookmark button marks the moment, like ⌃⌥B.
- **Notes:** type in the note box and press Return. The note is saved as a bookmark at the moment you started typing, so it shows up in the transcript (`> ★ Bookmark [12:04] — your note`), in the notes file's Bookmarks list, and the summary takes it into account.
- **For you:** when someone asks you something ("Can you send the slides by Monday?", "Alex, what do you think?"), it's pinned under the call's header, and the line gets a small marker in the captions. **Help Me Answer** has the local model suggest a reply from what's been said; the checkmark unpins it. If the page isn't in front of you, you also get an "Asked of you" notification; click it to open the call. Spotting questions is plain text matching on this Mac, so it's instant, but it can miss a question or pin something that wasn't for you.
- **Catch up:** click **What did I miss?** for the last few minutes, or use its arrow for **The Whole Call So Far**. Come back to the page after a couple of minutes away, or open it well into a call, and a banner offers **Catch Me Up** from where you left.
- **Suggest a question:** the lightbulb button has the local model suggest three short questions you could ask now.
- **From earlier meetings:** as the call goes on, TeamsWatcher looks through your meetings from the last six months for what's being discussed (names, systems, projects) and lists up to three with the passage that matched. Click one to open that meeting at that point; **Live now** in the sidebar brings you back. It's a keyword search on this Mac, no model, so it's quick.
- **Ask about this call:** type a question like "what did they just ask me?". The local model answers from the live captions so far, in a few seconds (it needs the summary model, see Create Summary).
- **All through the call:** captions keep running for the whole call even with the page closed, so nothing above misses the time you weren't looking. Turn it off in **Settings › Recording › More › Listen for questions for you all through the call**; then captions only run while the page or panel is open. **Show earlier meetings about what's being discussed** turns off the earlier-meetings list.
- It all runs on this Mac with Apple's built-in speech recognition and translation (macOS 26 or later). The first use of a language downloads its speech model, once.
- Live captions are a preview. They're less accurate than the saved transcript, which Whisper still makes after the call with speakers told apart and names. Captions on screen aren't saved (your notes are), and closing the page or the panel doesn't affect the recording.

## Action items

After each call, the local model (once it's downloaded) lists the call's action items: what, who, by when, and the moment it was agreed. They're saved in `actions.json` in the recording's folder.

- From Terminal: `ownscribe actions list` (`--open` for just the ones not done), `ownscribe actions done <folder> <id>` to tick one off.
- For recordings made before this: `ownscribe actions extract --missing` (about 30 seconds per hour of meeting). Add `--days 7` (or `--since 2026-11-27`) for just recent ones; without `--missing` it redoes those, keeping what you ticked off.
- Naming speakers also renames who owns each item.
- In the app: the Action Items list in the meetings window. **Group by** shows them by meeting, by person (whoever owns them, with no one last) or by due date (Overdue, Today, This week, Later, No date). Right-click an item to set its **Due** date (today, tomorrow, next Monday, in a week, or a date), change its **Owner**, or open the meeting. Grouped by meeting, drag items to reorder them; the order is saved in the meeting's `actions.json`.

## Claude and other AI agents (MCP)

`ownscribe mcp` is a read-only MCP server, so Claude Code or Claude desktop can search your meetings, read a meeting's summary, action items and transcript, and list open action items. To add it to Claude Code:

```
claude mcp add ownscribe -- ~/.local/bin/ownscribe mcp
```

Tools: `list_meetings`, `search_meetings`, `get_meeting`, `list_action_items`, `list_decisions` (and open questions), `list_people`, `list_topics`, `project_status`, `weekly_digest` and `meeting_brief`. Prompts (as `/` commands in Claude Code): **brief** (before a meeting), **recall** (what did we say about…) and **week** (a recap of your week).

Then ask Claude things like "what did we decide about the sandbox server in my meetings last week?". The server only reads your recordings folder and never changes anything, but **whatever Claude reads from your meetings is sent to Claude**, like anything else you share with it. Don't use it for calls that must stay on the Mac.

## Meeting apps

Teams, Zoom and Webex are on by default. To change the list, open **Settings… › Recording** and check or uncheck apps.

| App | Default | Note |
|---|---|---|
| Microsoft Teams, Zoom, Webex | on | |
| Slack huddles | off | |
| Google Chrome, Microsoft Edge, Safari | off | Any website using the mic would start a recording (Google Meet, Teams on the web, and so on). |

To add another app, click **Add App…** on the same tab and enter its name and bundle ID. Find an app's bundle ID with `osascript -e 'id of app "AppName"'`.

Recording starts once the app has held the mic for **10 seconds**, which keeps device tests from triggering it, and stops after the app has released it for **30 seconds**. While recording, only the meeting app's audio and your mic are captured, so music or videos playing elsewhere on the Mac aren't included.

**Use a headset when you can.** On laptop speakers, your mic also picks up the other side. Lines the mic picked up from the call are filtered out, but a headset gives the cleanest result.

## Languages

Transcription is **English only** by default. If your calls use other languages, open **Settings… › Transcription** and check Spanish, or enter other language codes such as `pt` or `fr`.

With more than one language on, calls can switch between them at any moment, mid-conversation or person to person. Each track is split at natural pauses, the language of every stretch of speech is detected (choosing only among the languages you turned on), and each stretch is transcribed in that language. The notes file lists the languages, such as `languages: ["en", "es"]`, when more than one was spoken.

- Very short replies like "sí" or "OK" keep the language of the surrounding conversation, unless they're clearly the other one.
- A switch in the middle of a sentence, with no pause, is transcribed in whichever language most of that stretch was in.
- **English translations.** Lines spoken in another language get an English translation underneath, written by the local summary model after the call (once it's downloaded), like this:
  ```
  [00:09] La fecha de arranque se mueve al 9 de noviembre.
  > ↳ The start date is moved to November 9.
  ```
  Titles, summaries, Name Speakers suggestions and Ask My Meetings read the English. Turn it off in **Settings › People & Language**.
- **Turn the language on.** If Spanish is spoken but only English is on, Whisper tries to write the Spanish as English and the result is poor. Lines that still come out in Spanish are caught and translated, but checking Spanish gives much better transcripts.
- The summary is written in English, covering all the languages spoken.
- Only turn on languages your calls actually use. Each extra language gives Whisper one more option to mistake speech for, especially on short replies.
- Mixed-language calls need the default GPU (`mlx`) backend.

## Reviewing older meetings

Meetings recorded before summaries were on (or before the summary model was downloaded) have a transcript but nothing else, so Decisions, People, Topics, briefs and Ask can't use much of them. **Settings › Notes › Review Older Meetings** goes back through them and writes what's missing: the summary, the action items and the chapters (whichever are turned on in **Settings › Recording**). It shows how many meetings are missing each before you start.

- Newest meetings first, so the ones you're most likely to need are done first.
- It runs in the background with the local model, about a minute per meeting, and the menu shows how far it's got. The window fills in as it goes.
- It pauses while a call is recorded and processed (both need the model), then carries on.
- **Stop** keeps everything written so far; clicking the button again carries on from there. A meeting that fails is skipped and retried next time.
- Meetings with a real name keep it; ones named only after the app, like "Microsoft Teams call", get a title from their new summary. A name used for three or more meetings ("Teams NRC") gets the meeting's topic added, like "Teams NRC · Label printing", so you can tell them apart (`--no-topics` to skip).
- From Terminal: `ownscribe backfill --plan` to see what's missing, `ownscribe backfill` to write it (`--no-chapters` and so on to skip parts).

## Settings

Everything is set in the app: choose **Settings…** from the menu (or press ⌘, while the menu is open). You never need to edit a file. Changes take effect when you click **Save**. Keep Audio and Create Summary also apply to a call that's already being recorded.

![Settings](docs/images/settings.png)

| Tab | What you can change |
|---|---|
| **Recording** | **For each call:** create a summary, its style (automatic from the meeting's name, or always general, one-on-one, stand-up, client, project or brief bullets), action items, chapters and a follow-up email draft; keep audio. **Which apps start a recording** (Teams, Zoom, Webex, browsers), and **Add App…** for others. **During a call:** show Live Captions when a recording starts, the ⌃⌥B bookmark shortcut, the call's time in the menu bar (off by default), a plain menu bar icon while recording, the notification when a call is done, and under **More**, recording only the meeting app's audio, how long the mic must be in use before recording starts (10 s) and released before it stops (30 s), listening for questions for you, and recalling earlier meetings. **Before and after calls:** your calendar and the brief before meetings, what happened last time when a call starts, and the Friday weekly digest. **Shortcuts in any app:** ⌃⇧Space search, ⌃⌥A Ask My Meetings, ⌃⇧W draft a reply, hold ⌃⌥D dictation (⌃⌥⇧D to polish), and permission to read the selection and paste |
| **People & Language** | Your name; telling the other voices apart, naming them from the conversation, remembering voices and forgetting them; the label for everyone else when voices aren't told apart; the languages spoken in your calls and the English translation; names and terms to spell correctly (used by transcription, summaries, drafts, dictation and live captions); accuracy (the Whisper model) |
| **Notes** | The recordings folder; naming recordings after the meeting's window title, or from what was said; the notes file, the transcript in it, and an extra copy in your work OneDrive or another folder; your projects and the words in meeting names that put a meeting under each; **Review Older Meetings** (see below); skipping very short calls; **Tidy…** for older recordings |
| **About** | **Appearance:** System (follows your Mac's Light or Dark Mode), Light or Dark, and whether the Live Captions panel stays dark; the version, the weekly update check and **Check Now**; the logs and **Log Audio Processes**; the welcome tour again; the settings files, for support only |

<details>
<summary>Where the settings are stored (for support)</summary>

- `~/.config/teamswatcher/config.json`: recording, meeting apps, live captions and notifications.
- `~/.config/ownscribe/config.toml`: transcription, notes and what's written after each call. Saving from the window changes only the lines for the settings you changed and keeps the file's comments. Updates never overwrite your changes to this file. If a later release changes its defaults, they're saved alongside as `config.toml.new`. One exception: if the file still names the old default summary model (Llama 3.1 8B), setup switches it to the new one (Qwen 3.6 35B-A3B) and keeps a backup.

A few developer options exist only in the files, such as `extraArgs` (extra ownscribe flags) in `config.json`, and `backend = "whisperx"` (CPU instead of GPU) in `config.toml`.
</details>

## Troubleshooting

**"No audio was captured," or only your side appears in the transcript.** TeamsWatcher doesn't have Screen & System Audio Recording permission, which is needed to hear the call. In System Settings > Privacy & Security > Screen & System Audio Recording, turn TeamsWatcher off and on again, then quit and reopen it. This is common right after an update. If your work Mac's management software blocks this permission, call audio can't be recorded.

**Testing it.** In Teams, go to Settings > Devices > Make a test call. It starts recording just like a real meeting. Or, with no meeting app open, choose **Start Recording**, play a video on the Mac, and talk over it. Sound from a TV or another device only reaches your mic, which records it as you, and usually too quietly to transcribe.

**A call wasn't detected.** Join a test call, then choose **Log Audio Processes (Debug)**. The meeting app should be listed with `in=true`. Also check that `in=true` stays on when you mute yourself; if it drops, increase the stop delay in **Settings… › General**.

**The folder has the wrong meeting name, or no name.** During a call, choose **Log Audio Processes (Debug)**. The log lists each meeting app window, and what TeamsWatcher made of it. It reads window titles with the Screen & System Audio Recording permission, so without that permission you get "Microsoft Teams call". To turn this off, uncheck it in **Settings… › General**.

**⌃⌥B does nothing.** Another app may already use that shortcut; the TeamsWatcher log says so at startup. **Bookmark This Moment** in the menu still works.

**Notifications can't be clicked.** Allow notifications for TeamsWatcher in System Settings > Notifications.

**Recording stopped right after it started.** If ownscribe exits within a minute, auto-start pauses so it doesn't keep failing. Click the notification to see the log. It's usually a permissions problem.

**Logs** are in `~/Library/Logs/TeamsWatcher/`: `teamswatcher.log` for the app, one `ownscribe-*.log` per recording, and one `update-*.log` per update.

## Uninstall

```
teamswatcher-uninstall
brew uninstall teamswatcher
```

`teamswatcher-uninstall` removes the app, its settings and logs, and optionally ownscribe. Your recordings in `~/ownscribe` are kept.

## Privacy and consent

Audio, transcripts and summaries never leave the Mac, unless you set `copy_to` to a synced folder or upload the notes yourself. The only downloads are the Whisper, summary and speaker models, once each.

With Remember voices on, TeamsWatcher keeps a voiceprint of each person you name. That's biometric data in many places: tell people, follow your company's rules, and use **Forget All Remembered Voices…** when someone asks.

Tell people when you're transcribing a call, especially clients. Some places and companies require everyone's consent.

---

## For maintainers

**Repository layout**

| Path | What it is |
|---|---|
| `main.swift`, `Settings.swift`, `Ask.swift`, `Speakers.swift`, `LiveCaptions.swift`, `Library.swift`, `Insights.swift`, `Integrations.swift`, `QuickSearch.swift`, `Draft.swift`, `Dictation.swift`, `MeetingViews.swift`, `Projects.swift`, `Welcome.swift`, `Info.plist`, `build.sh` | The TeamsWatcher menu bar app, its Settings window, the meetings window (Library; the Decisions, People, Topics and Weekly Digest pages in Insights; calendar, Today, Reminders, exports and projects in Integrations), the Ask My Meetings, Name Speakers and Live Captions windows, and the shortcuts that work in any app (quick search, drafts, dictation) |
| `tools/screenshots/` | The README pictures: drawings of the windows in `screens.html`, rendered to `docs/images/` with `node tools/screenshots/render.js` (needs Playwright) |
| `AppIcon.png`, `tools/make_icon.py` | The app icon and the script that draws it (`python3 tools/make_icon.py AppIcon.png`, needs Pillow) |
| `ownscribe/` | The ownscribe fork: transcription, labels, speakers by voice, notes, bookmarks, `ask`, `tidy`. See `ownscribe/FORK.md` for how it differs from upstream. |
| `ownscribe-config.toml` | Default transcription settings installed by setup |
| `teamswatcher-setup`, `install.sh`, `uninstall.sh` | Setup and removal |
| `Formula/teamswatcher.rb` | The Homebrew formula (this repo is its own tap) |
| `release.sh` | Publishes a release |

**Publishing a release.** Commit your changes, push, then run `./release.sh 0.4.0` (or the next version number). It tags the commit, points the formula at the new release, and pushes. Coworkers then get it from **Check for Updates…**. The repo must stay public and named `homebrew-teamswatcher` for `brew install pbarcio/teamswatcher/teamswatcher` to work.

**Tests** for the ownscribe fork: `cd ownscribe && uv run pytest`. The Swift app has no automated tests, so check a build with `./build.sh` before releasing.

Telling speakers apart uses sherpa-onnx (pyannote segmentation 3.0 and 3D-Speaker CAM++), on the "Them" track only, downloaded from the sherpa-onnx GitHub releases with pinned SHA-256 checksums; no HuggingFace account. WhisperX's own diarization stays off.
