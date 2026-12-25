# TeamsWatcher

A Mac menu bar app that records your meetings, turns them into notes, and keeps track of who owes what, entirely on your Mac.

When Microsoft Teams, Zoom or Webex opens your microphone, TeamsWatcher starts recording. When the call ends, it writes a transcript with the people labeled, a summary, action items, chapters and a follow-up email draft. Action items, emails you drag in and things you type become one list of commitments per project. No audio or text is sent to any outside service, unless you [connect an AI app](#claude-and-other-ai-apps-mcp) yourself. It's built on a fork of [ownscribe](ownscribe/FORK.md).

Requires an Apple Silicon Mac with macOS 14.2 or later (live captions and dictation need macOS 26).

![The TeamsWatcher window: a meeting's summary as cards, with action items](docs/images/meetings.png)

## Install

1. Download the disk image from the [latest release](https://github.com/pbarcio/homebrew-teamswatcher/releases/latest) and open it.
2. Drag TeamsWatcher to Applications, then eject the disk image.
3. Open TeamsWatcher from Applications. A setup window asks for the permissions and downloads the AI models: about 6.5 GB, or 23 GB with 32 GB of memory or more. Calls you record before that's done are kept, and written up when it is.

<img src="docs/images/setup.png" alt="The setup window: permissions and one download" width="480">

Nothing else is needed. A short welcome tour opens the first time (**Settings › About › Show Again** brings it back). Coming from Homebrew? See [Switching](#switching-from-the-homebrew-version).

## Updating

TeamsWatcher checks weekly and tells you when an update is out (**Settings › About › Check Now** checks straight away). Press **Update Now**: it downloads the new version, waits until any call has finished processing, and reopens. Your permissions, settings and models stay. If your own account put the app in Applications, no administrator password is needed.

If a version before 0.11.0 says "Install this one by hand", download the latest disk image and drag it to Applications as above. From then on it updates itself.

### Switching from the Homebrew version

Your recordings, settings, remembered voices and downloaded models carry over.

1. When no call is recording or processing, quit and remove the old app. Don't use `teamswatcher-uninstall` here: it also deletes your settings.

   ```
   osascript -e 'quit app "TeamsWatcher"'; sleep 2; rm -rf /Applications/TeamsWatcher.app ~/Applications/TeamsWatcher.app
   ```

2. Clear the old app's permissions, so macOS asks again for the new one (**Ask Again** in the setup window does this too):

   ```
   tccutil reset Microphone net.barcio.teamswatcher
   tccutil reset ScreenCapture net.barcio.teamswatcher
   ```

3. Install the app as above, and allow the permissions in the setup window.

### The older Homebrew version

Homebrew still installs 0.9.0, which lacks much of what's on this page. It builds the app on your Mac, so it needs Xcode Command Line Tools first (`xcode-select --install`).

```
brew tap pbarcio/teamswatcher
brew trust pbarcio/teamswatcher
brew install pbarcio/teamswatcher/teamswatcher
teamswatcher-setup
```

`teamswatcher-setup` installs the ownscribe fork, writes `~/.config/ownscribe/config.toml` (backing up any existing file), downloads the models, puts TeamsWatcher in /Applications, starts it and adds it to Login Items. Then choose **Start Recording** from the menu bar icon, allow **Microphone**, **Screen & System Audio Recording** and notifications, choose **Stop and Transcribe**, and reopen TeamsWatcher.

## What you get for each call

- **A transcript that shows who's talking.** Your mic and the call audio are recorded separately, so your lines carry your name. Other voices are told apart (Speaker 1, Speaker 2…) and often named from the conversation ("Thanks, Sarah"). See [Who's talking](#whos-talking).
- **A summary** by a model that runs on your Mac: overview, key points, decisions and open questions, in a style picked from the meeting's name (one-on-one, stand-up, client call, project check-in or general). With the calendar on, the invite's agenda is given to it as context.
- **Action items** with who, by when and the moment they were agreed. They feed [I Owe and Waiting On](#commitments-i-owe-and-waiting-on).
- **Chapters:** each topic with a line on what was said.
- **A follow-up email draft** to send the others.
- **The real meeting name**, from the calendar, the Teams window or what was said.
- **Bookmarks:** press **⌃⌥B** in any app during a call to mark a moment. They show as ★ lines in the transcript, and the summary covers them.
- **A notification when it's done**, with **Open Notes**, **Open Follow-up Email** and **Name Speakers**.

Two menu options are remembered between calls:

- **Create Summary** (on): the summary, action items, chapters and email.
- **Keep Audio** (off): keeps the recording, for playback and audio clips.

**The summary model** is picked for your Mac: Qwen 3.6 35B (21 GB) with 32 GB of memory or more, Llama 3.1 8B (5 GB) with less. Change it in **Settings › Recording › Summary model**. It also lists action items, drafts emails and answers questions.

Calls under two minutes with almost nothing said (test calls, dropped joins) go to the Trash; turn that off in **Settings › Notes**.

**If a call is cut off** (the Mac restarts, the battery dies, something crashes), what was recorded is kept, with the call's name, bookmarks and notes. TeamsWatcher writes it up a minute after it next opens, once no call is on, and tells you when it's done.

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
  .commitments/           <- items you typed in
  .emails/                <- copies of emails you dragged in
  .projects/plans.json    <- milestones, risks, people, links and notes per project
  .people/people.json     <- each person's company and project
  .checked/               <- meetings you've checked, and past quality scores
```

**Settings › Notes** can also copy each notes file to OneDrive or another folder. **Tidy…** there converts folders from older versions, and **Name calls from the calendar** gives old calls the meeting's exact name in place of a Teams window's ("Teams NRC") or an added topic, listing every change first.

## Commitments: I Owe and Waiting On

Everything someone promised, from calls, emails or typed in, in two lists across every project.

![I Owe: what you owe, grouped by project, with a Looks done? suggestion](docs/images/commitments.png)

- **I Owe:** yours, plus items nobody has been given yet.
- **Waiting On:** what others owe you.

Group by project, person, due date or source, or show one project. Every row says where it came from. Right-click to set the owner, project or due date, add it to Reminders, or choose **Not a Commitment** to hide it for good.

- **⌃⌥T: add one from any app.** Type what you owe (or what someone owes you, with their name), pick a project and optionally a date, and press Return.
- **Emails.** Drag emails straight from Outlook or Mail onto the window (or drop saved .eml files) and choose a project. The local model finds the commitments in them, each linking back to the email. Originals aren't moved. Each project has an **Email** tab that lists its emails and shows the one you pick, with its formatting, attachments (click to save to Downloads) and the commitments found in it. Pictures from the internet and scripts aren't loaded, and links open in your browser.
- **Keep up with Mail** (Settings › Recording › Email, off by default). Every 15 minutes, outside calls, new emails in Apple Mail from the last 30 days are filed on their own when they continue a thread you've filed, have a project's keywords in the subject, or come from a company or people that have only ever been filed under one project (learned from what you file). Other emails sent to you wait in the [Inbox](#inbox) for two weeks; file one there and similar ones go the same way next time. Automatic replies, no-reply senders and mailing lists are left alone. **Only emails from** sets how far back to look, by when an email was sent, from the last 3 days to any time; adding an account to Mail downloads years of email at once, and older ones are passed over. A notification says what was filed where. It reads Mail's copies on this Mac, so give TeamsWatcher **Full Disk Access** (System Settings › Privacy & Security); Mail itself is never changed. From Terminal: `ownscribe email sync --dry-run` shows what it would file.
- **Threads.** A newer reply in a thread you've already filed updates that thread instead of adding another email: the latest message is shown, the earlier ones are kept with it, and commitments in the new text are added (ticked ones stay ticked). An older email of a thread already in, or the same email twice, is skipped.
- **Looks done?** When a later meeting or email seems to settle an open item ("I've attached the invoice template"), the item shows **Looks done?** with that sentence and its source. **Mark done** ticks it off; **No** hides the suggestion for good. You get a notification for new ones.
- **Draft a Nudge…** (right-click something you're waiting on) writes a short reminder to copy into Outlook or Teams.
- **What you did.** When you tick an item off, a field under it asks what you did ("Sent the runbook to Dev"). Press Return to save it or Esc to skip. The row then reads "Done Dec 21: Sent the runbook to Dev", and the note goes into the project's Weekly Update and Markdown export. Right-click › **Edit What You Did…** changes it later.
- **Blocked By** (right-click) says an item waits for another one in the same project. The row reads "Waiting for: …" until that item is done.

- **It learns from you.** **Not a Commitment**, a changed owner or an item you added are shown to the local model as examples the next time it lists action items, for calls and emails. Listing a meeting's items again keeps what you changed.

Nothing is ever ticked off or closed for you.

## Inbox

![The Inbox: a Looks done? suggestion and new items, with their keys at the bottom](docs/images/inbox.png)

Everything that needs sorting, in one list, with a count in the sidebar:

- **Looks done?** items a later meeting or email seems to settle.
- **New items** from calls and emails. They leave by themselves after two weeks and stay in I Owe and Waiting On.
- **Emails with no project** (with Keep up with Mail on).
- **Recordings** with voices to name or no summary, and pairs that look like one call (Teams dropped and rejoined). Those older than a month are listed below, not counted.

| Key | What it does |
|---|---|
| ↑ ↓ (or K, J) | Move. **S** also moves on and leaves it for later. |
| A or Return | Keep the item (or name speakers, create the summary, join the recordings) |
| D | Dismiss: not a commitment, not done yet, or no need to file the email |
| X | Done |
| M | Mine |
| P | Choose a project: type a few letters, Return |
| O | Open where it came from |
| Z | Undo a decision about an item |

## Home

![Home: the latest call, today's calls and what's due](docs/images/home.png)

**Home** is what needs you now.

- **The top card** (with the calendar on): your next meeting, how long until it starts, who's invited and a line on what's between you, with **Prepare** for the whole page, and the rest of today beside it. Without a meeting ahead, it shows your latest call with its gist and **Follow-up Email**.
- **Later today:** the remaining meetings, each with its brief. Earlier meetings fold away, with their recordings.
- **Today's calls** (or the last day's, first thing): the gist of each, with **Follow-up Email** and **Name voices** one click away.
- **Due:** what you owe that's overdue, due today or due in the next two working days, to tick off (and say what you did). With nothing due soon, the newest things you owe without a date.
- **Inbox:** how much there is to sort, by kind.
- **Waiting a week or more**, with **Nudge…**.
- **Active projects:** only those with a meeting in the last two weeks or something due within a week, with what you owe, what you're waiting on, the last meeting and the next milestone. The rest are a click away in Project Status.

**Text size:** ⌘+ and ⌘− make the text bigger or smaller in every window, ⌘0 puts it back. It's remembered.

### Prepare for a call

About ten minutes before a meeting in your calendar, a notification says what's between you and the people invited. Click it (or **Prepare** on Home) for one page: what you owe them, what they owe you, their emails since last time, the questions still open and what was decided. Tick things off right there, or **Copy** it as text. It works for people you've met in other meetings too, and stays quiet when there's nothing. Turn it off in **Settings › Recording**.

### Keeping it calm

Nothing is closed for you, but not everything open needs to be in front of you:

- **Fresh start** (Settings › Recording › Keeping lists calm): open items from meetings and emails before a date you pick move to **I Owe › Before Fresh Start**, out of Home, the counts and notifications. Made for old meetings you imported.
- **Stale:** things you owe with no date and no change in 60 days move to **Stale**.
- **Snooze** (right-click an item): out of the lists until tomorrow, next Monday, two weeks or next month, then back on its own.
- Right-click any set-aside item › **Bring Back to the List**. The **Show** menu on I Owe and Waiting On switches between Open, Snoozed, Stale, Before Fresh Start and Done; closed items, with what you did, stay under Done.
- A project's **Email** tab shows the last 90 days, with the earlier ones a click away.

**Export** writes the projects as Markdown (see [Projects](#projects)). **Project status** (On track, At risk or Stalled) is set only by you, from the chip on a project's card or page, and shown as "set by you · Dec 7". TeamsWatcher never changes it.

## Projects

![Project Status: where a project stands, with decisions, open questions and action items](docs/images/project.png)

Put meetings under a client, team or piece of work. In **Settings › Notes**, give each project a name and the words in its meetings' names ("northwind, cutover"), or pick a project from the folder button next to a meeting's title; later meetings with the same name follow it. **All meetings ▾** at the top of the sidebar then shows one project.

A project's page covers the last 7, 30 or 90 days or all time:

- **Overview:** "Where it stands" from the latest meeting, plus cards for decisions, open questions, milestones, commitments, meetings, people and topics.
- **Commitments** (**+ Add** puts in your own, for you or someone else), **Meetings** and **Decisions** (switch to **Open Questions** there). Right-click a decision › **Mark as Scope Change…** to record what it was before and after.
- **Plan**, set by you and never worked out for you:
  - **Milestones:** key dates with a plain countdown ("in 5 days", "3 days past its date").
  - **Risks and issues:** add your own, or turn an open question from the project's calls into one. You set the severity and close them.
  - **People:** Sponsor, Approver, Decision maker, Contributor or Informed. It says so if nobody is named as approver.
  - **Resources:** links (SOW, board, shared folder), snippets to copy in one click, and a context note for before a call.
- **Weekly Update:** **Draft Weekly Update** writes this week's status email for the client in 10 to 30 seconds, using the status you set, the meetings, commitments, milestones, risks and scope changes. Edit, then **Copy** or **Open as Email**. Switch to **All Meetings This Week** for the week across every meeting: meetings, hours, people, decisions, open questions and action items, with **Write Highlights** for the main points. On Friday afternoons that week is saved to `Digests/` and you get a notification.
- **Email:** the emails filed under the project.

**Export to Markdown** (Home's **Export**, or the share button on a project page) writes one file per project into a folder you choose, plus `Index.md`: status, note, milestones, commitments, risks, people, decisions, open questions, linked meetings, links and snippets. Good for Obsidian, a wiki or a readable backup. The files are rewritten on each export.

## The menu

<img src="docs/images/menu.png" alt="The TeamsWatcher menu during a call" width="420">

The top of the menu shows what's happening, your last call, action items due and your next meeting.

| Item | What it does |
|---|---|
| Open TeamsWatcher (⌘O) | The meetings window |
| Start Recording (⌘R) | Record manually: the meeting app (or all Mac sound) plus your mic |
| Start In-Person Meeting (⇧⌘R) | Record a meeting in the room on the Mac's mic |
| Record Voice Memo (⌥⌘R) | Talk through an idea; it's written up as notes and to-dos |
| Pause Auto-Start › | For 1 hour, until tomorrow, until this call ends, or until you turn it back on |

During a call the icon turns red, its voice moves, and the menu adds **Live Captions** (⌥⌘L), **Bookmark This Moment** (⌃⌥B), **Stop and Transcribe** and **Discard This Call…**. **Settings › Recording** can show the call's time beside the icon, or keep the icon plain. While a call is written up, the notes in the icon write themselves. It stays still if your Mac is set to reduce motion.

## The meetings window

While a TeamsWatcher window is open, the app is in the Dock and the ⌘Tab switcher like any other app; close the windows and it's back to the menu bar alone. **Settings › About › In the Dock and ⌘Tab** can make it always or never show there.

The sidebar lists every meeting, grouped by date, project or type (click a header to collapse it, ⌥-click for all). Rows show the call's length and an orange count of open action items, or a person icon when voices need names. Above the list:

- **Live now:** the call being recorded (see [Live Captions](#live-captions)).
- **Home**, **Inbox**, **I Owe** and **Waiting On** (see above).
- **Ask** (see [Ask](#ask)).
- **People** (see [Across meetings](#across-meetings)) and **Project Status** (see [Projects](#projects)).

**The menu bar at the top of the screen** has everything, with its shortcut, while a window is open:

| Menu | What's in it |
|---|---|
| File | Record (⌘R), import (⌘I), **Copy Summary** (⇧⌘C), **Export as PDF** (⇧⌘E), **Print** (⌘P) |
| Edit | Find in the transcript (⌘F), search all meetings (⌥⌘F) |
| View | A meeting's tabs (⌘1–⌘4), text size, the sidebar (⌃⌘S), full screen (⌃⌘F) |
| Go | Every page (⇧⌘H Home, ⇧⌘I Inbox, ⇧⌘A Ask, ⇧⌘T I Owe, ⇧⌘W Waiting On, ⇧⌘P People, ⇧⌘J Project Status), previous and next meeting (⌘[ and ⌘]) |
| Help | This page, the welcome tour, what's new, **AI Tools and Commands** (see [Claude and other AI apps](#claude-and-other-ai-apps-mcp)), logs, **Report a Problem** (see [Reporting a problem](#reporting-a-problem)), and **Copy Support Details**: versions and permissions to paste when something's wrong (nothing about your meetings) |

**A meeting's page** has four tabs (⌘1–⌘4). Chips under the title show the date, length, project, who was there and what's open. Share it with **Copy Summary**, **Save as PDF**, **Word Document** or **Add Action Items to Reminders**. When the audio was kept, a playback bar shows who talked when, with bookmarks and action items as pins.

- **Summary:** cards for the overview, key points, decisions and open questions, with action items alongside (right-click or ⋯ to correct one, **Add one it missed** below) and chapters below. **Last time** shows what a recurring meeting left open the week before. **Template** rewrites it as another kind of meeting.
- **Transcript:** who said what, with translations under other-language lines and a chapters bar. Click a time to play from there. Select lines and right-click to **Copy as Quote**, **Save Audio Clip** or **Remove from Transcript**.
- **Follow-up Email:** the email you'd send after the call: decisions, next steps with who and when, and what's still open. Redraft it **More Detailed** (the full picture for someone who missed it, about 20 seconds), **Shorter**, **More Formal** or **Friendlier**, then **Copy** or **Open as Email**. TeamsWatcher never sends anything.
- **Ask:** questions about this meeting.

![The transcript with its chapters bar, who talked how much, and a bookmark](docs/images/transcript.png)

![A follow-up email draft](docs/images/followup.png)

**Right-click a meeting** for **Rename…**, **Name Speakers…**, **Create Summary** or **Rewrite Summary**, **Project ›**, **Join with Previous Meeting…**, **Correct Spelling…** and **Move to Trash…**.

**Correct Spelling** fixes a misheard name everywhere it appears ("Will Rocks" → "Will Rox") in one meeting or all of them, and can add it to **Spell These Correctly** so later calls get it right. You can also select the words in a transcript and right-click **Correct “…”**.

## Across meetings

Built from what's already saved, so these open instantly and need no model:

- **People:** everyone you've named, with what's open with them, what you've discussed and decided, their emails, and every meeting together. When one person shows up under two names ("Arthur" and "Arthur Nettleton"), right-click › **Merge Into…**, or use **Same person as…?** on their page. **Rename…** (right-click, or beside their name) changes a name everywhere the same way. Set each person's **Company** and **Project** on their page; they show in the list and the filter finds them. Their transcript lines, action items and remembered voice all move to the name you keep.
- **Last time:** when a call starts and matches an earlier meeting, its page shows what happened last time. With the calendar on, [Prepare](#prepare-for-a-call) says so beforehand.

## Shortcuts in any app

These work in any app and never show when you share your screen. Turn each on or off in **Settings › Recording › Shortcuts in any app**.

<img src="docs/images/search.png" alt="Quick search over every meeting, narrowed to one project" width="660">

| Shortcut | What it does |
|---|---|
| ⌃⇧Space | **Search my meetings.** Every place the words were said, instantly; ↩ opens the meeting at that moment. Narrow it with `@ana`, `project:northwind` or dates ("last week", "monday"). It also runs commands: "record", "stop", "bookmark", "today", "digest", "settings". |
| ⌃⌥A | **Ask** your calls, emails and commitments. |
| ⌃⌥T | **Add a commitment.** |
| ⌃⌥B | **Bookmark** this moment of the call. |
| ⌃⇧W | **Draft a reply.** Select a message in Outlook or Teams; the local model drafts a reply from what was agreed in your meetings and lists the ones it used (or says you'll check). Type a hint ("yes, but next week") to redraft. It can also **Rewrite**, **Shorten**, **Fix spelling** or **Clean up rough notes**, and **Paste into Outlook** (⌘↩). |
| Hold ⌃⌥D | **Dictation.** Hold, speak, let go, and your words are typed at the cursor. Tap once to keep listening and tap again to finish. Say "new line", "comma", "period", "bullet" and so on. |
| Hold ⌃⌥⇧D | **Dictate and polish:** takes out filler words and false starts and fixes punctuation, keeping your words. |

Reading the selection and pasting need Accessibility permission (**Settings › Recording › Allow…**). Without it, copy the message first; dictated words are left on the clipboard.

## Live Captions

![A live call: captions with names, a question for you pinned at the top, and a passage from an earlier meeting](docs/images/live.png)

During a call, **Live Captions** (⌥⌘L) opens a floating panel, and **Live now** in the sidebar shows the call on a full page. Both are hidden from screen sharing.

- **Captions and translation:** each side's lines as they're spoken, with a translation underneath.
- **Names as they talk:** with **Remember voices** on, people you've named before are named in the captions when their voice is a clear match. Lines under two seconds stay "Them".
- **Say who's talking:** on the live page, right-click a line (or click the name above it) and pick someone. Their other lines follow, and the finished transcript uses the name.
- **For you:** when someone asks you something by name ("Robin, can you send the slides by Monday?"), or anything in a one-on-one, it's pinned at the top with **Help Me Answer**, or sent as a notification if the page is hidden.
- **What did I miss?** catches you up on the last few minutes or the whole call; the lightbulb suggests questions to ask.
- **From earlier meetings:** past meetings about what's being discussed.
- **Notes:** type a note and press Return to save it as a bookmark.
- **Ask about this call:** "what did they just ask me?"

Captions use Apple's on-device speech recognition and translation. They're a preview: the saved transcript is still made by Whisper after the call.

## Backup and restore

**Settings › About › Back Up…** saves your meetings, emails, commitments, named voices and settings in one file, with saved audio if you want. AI models aren't in it. The file isn't encrypted: anyone who has it can read your meetings, so keep it somewhere private.

**Restore…** puts a backup back, on this Mac or a new one. Meetings that are already there stay as they are and the missing ones are added. Settings and named voices are replaced; copies of the ones from before are kept in `~/.config/teamswatcher/before-restore-…`. Folders and the summary model stay as they are on that Mac.

From Terminal: `ownscribe backup FILE [--audio]` and `ownscribe restore FILE`.

## Reporting a problem

**Help › Report a Problem…** makes a text file with versions, permissions, what the app did lately, errors and crashes. You see all of it first, and send it yourself. Transcripts, summaries, meeting names and people are left out.

## Ask

Ask across your calls, emails and commitments ("what did we decide about the go-live date?", "what do I owe Dana?"). The local model answers from the best-matching passages and cites them; click a source to open the call at that moment, the email or the commitment. Answers take a few seconds to half a minute. The picker beside the question limits it to one project.

![Ask: a question, a follow-up, and the calls and commitments the answers come from](docs/images/ask.png)

- **By meaning.** Ask finds the words you use and passages that say the same thing in other words: a question about the budget finds "it'll cost forty thousand". This uses a small model on this Mac (EmbeddingGemma, about 330 MB, downloaded once in the background). The first time, it reads all your calls, which can take several minutes; after that, only new ones. Turn it off in **Settings › Notes**.
- **Follow-ups.** Ask "who owns that?" or "shorter please" and it knows what you mean. Under the question you see what it looked for. The pencil button starts a new conversation.
- **A time.** Name one to narrow it: "yesterday", "last week", "my last 3 meetings".

Answers can be wrong: check the sources.

## Who's talking

Your own lines always carry your name. The other side is one audio track, so voices are told apart on the Mac with two small models (about 40 MB).

- **Named from the conversation:** when the same name ("Hey Mike", "This is Dev from IT") points at the same voice at least twice, that voice is named, with **Show Why** and **Undo**. A single clue becomes a suggestion.
- **Name Speakers…** shows each voice with a few things they said, with ▶ to hear each line when the audio was kept. As you type a name, matching people from your meetings appear below: click one or press ⇥. **Accept All** takes every suggestion. Giving two voices the same name merges them. **Ignore** (there or in the meeting's banner) stops asking about a voice you won't name, such as several people mixed into one: it keeps its label and drops out of the Inbox; **Ask Again** brings it back.
- **Remember voices** (off by default, **Settings › People & Language**) recognizes people you've named in later calls. Voiceprints stay in `~/.local/share/ownscribe/voices.json`. People invited to the meeting (from the calendar) are recognized more readily. Voices heard for under 15 seconds aren't remembered. When you name someone, earlier recordings where their voice was kept get **Sounds like…** suggestions (`ownscribe voices rematch`). `ownscribe voices check` shows how well your remembered voices are told apart and suggests a match threshold for your calls.

Similar voices can share a label, and a bad line can split one person in two; fix either in Name Speakers.

## Other recordings and languages

- **Import:** drop any audio or video file on the window, or use the toolbar's import button. It's processed like a call and listed under the day it was recorded.
- **In-person meeting** (⇧⌘R): records the room on the Mac's mic. Put the Mac in the middle of the table and name the voices afterwards.
- **Voice memo** (⌥⌘R): written up as notes and to-dos.
- **Older meetings:** **Settings › Notes › Review Older Meetings** fills in missing summaries, action items and chapters, newest first, about a minute each. It pauses during calls, and **Stop** keeps what's done.
- **Languages:** transcription is English by default. Turn on others in **Settings › People & Language** (Spanish, or codes such as `pt` or `fr`), and calls can switch language at any point, with an English translation underneath. Only turn on languages your calls use. **Spell These Correctly**, in the same tab, lists names and terms everything should get right.

## Is it getting better?

The local model misses things. To see whether an update or a setting helps, give it something to be scored against:

1. On 10 to 15 real meetings, fix the action items once: add what it missed, remove what isn't a commitment, set the owners. Then tick **Checked: this list is right** under them.
2. **Settings › Notes › Quality › Score Now** has the model list them again, changes nothing, and counts what it missed, made up or gave to the wrong person, next to the last score. About a minute per meeting.

Your corrections to a meeting aren't shown to the model while that meeting is scored. The same section counts summaries with a stray "None." or invitees listed as decisions, with **Fix Them**. For voices, `ownscribe voices check` shows how well people are told apart.

## Meeting apps

Teams, Zoom and Webex are on by default. Slack huddles and browsers (Chrome, Edge, Safari) can be turned on in **Settings › Recording**, and **Add App…** adds others by bundle ID. Recording starts once the app has held the mic for 10 seconds and stops 30 seconds after it lets go. Only the meeting app's audio and your mic are recorded. **Use a headset when you can**: on laptop speakers your mic also picks up the other side.

## From Terminal

Everything is in the app, but its command-line tool, `ownscribe`, can do much of it too. It's inside the app, so give it a short name first (add this line to `~/.zshrc` to keep it):

```
alias ownscribe=/Applications/TeamsWatcher.app/Contents/Resources/runtime/bin/ownscribe
```

The Homebrew version puts `ownscribe` in `~/.local/bin` instead. `ownscribe reference` opens a page with every command; these are the most useful:

| Command | What it does |
|---|---|
| `ownscribe ask "…" [--project Northwind]` | Ask |
| `ownscribe prep --title "Vendor sync" --attendee "Dana Cole"` | Prepare for a call |
| `ownscribe email unsorted` | Emails with no project yet |
| `ownscribe score --check FOLDER`, then `ownscribe score` | Quality |
| `ownscribe tidy-summaries [--apply]` | Fix Them, for saved summaries |
| `ownscribe correct "Will Rocks" "Will Rox" --remember` | Correct Spelling |
| `ownscribe people merge "Arthur" "Arthur Nettleton"` | Merge two people |
| `ownscribe commitments list\|add\|set` | Commitments |
| `ownscribe email import *.eml --project Northwind` | File emails |
| `ownscribe update --project Northwind` | Draft the weekly update |
| `ownscribe export-markdown ~/Documents/Projects [--project Northwind]` | Markdown export |
| `ownscribe backfill --plan`, then `ownscribe backfill` | Review Older Meetings |
| `ownscribe backup FILE [--audio]`, `ownscribe restore FILE` | Backup and restore |
| `ownscribe recover` | Write up recordings that were cut off (TeamsWatcher does this by itself) |

## Claude and other AI apps (MCP)

Claude and other AI apps can search and read your meetings, if you connect them in **Settings › About › AI Apps and Commands**:

- **Claude for Mac:** press **Connect…**, then quit and reopen Claude. **Disconnect** takes it out again.
- **Claude Code:** press **Copy Command** and run it in Terminal. **Copy Settings** is for other apps that use MCP.
- **Open Reference** lists every AI tool, which you can try on your own meetings there, and every Terminal command. Also in the **Help** menu, or `ownscribe reference`.

![The reference: every AI tool, to try on your own meetings](docs/images/reference.png)

Tools: `list_meetings`, `search_meetings`, `get_meeting`, `list_action_items`, `list_decisions`, `list_people`, `list_topics`, `project_status`, `weekly_digest` and `meeting_brief`. Prompts: **brief** (before a meeting), **recall** (what did we say about…) and **week** (your week).

The server never changes anything, but **whatever Claude reads from your meetings is sent to Claude**. Don't use it for calls that must stay on the Mac.

## Settings

![Settings › Recording](docs/images/settings.png)

Everything is set in the app: **Settings** at the bottom of the sidebar, or ⌘,. Changes take effect when you press **Save** (⌘S). Look at another page first and they're kept, with a dot beside Settings until you save.

| Tab | What's there |
|---|---|
| **Recording** | What's written after each call, the summary model, which apps start a recording, options during a call, the calendar, filing email from Mail and how far back, call prep and weekly digest, shortcuts in any app |
| **People & Language** | Your name, telling voices apart, remembered voices, languages and translation, Spell These Correctly, the Whisper model |
| **Notes** | The recordings folder, meeting names, the notes file and an extra copy, projects, Review Older Meetings, Quality, skipping short calls, Tidy |
| **About** | Appearance (light by default), whether TeamsWatcher shows in the Dock and ⌘Tab, opening at login, version and updates, backup and restore, connecting AI apps, how much space meetings and AI models take, reporting a problem, logs, the welcome tour |

Settings are stored in `~/.config/teamswatcher/config.json` and `~/.config/ownscribe/config.toml`. Updates never overwrite your changes to the latter; new defaults are saved alongside as `config.toml.new`.

## Troubleshooting

- **"No audio was captured," or only your side is in the transcript.** In System Settings › Privacy & Security › Screen & System Audio Recording, turn TeamsWatcher off and on, then reopen it. With the Homebrew version this is common after an update (see [Signing](#signing)).
- **Testing it.** In Teams, Settings › Devices › Make a test call records like a real meeting.
- **A call wasn't detected, or got the wrong name.** During a call, choose **Settings › About › Log Audio Processes**. The meeting app should be listed with `in=true`, along with its window titles.
- **A shortcut does nothing.** Another app may use it (the log says so at startup). The menu items still work.
- **"ownscribe stopped unexpectedly."** The recorder didn't start. Auto-start tries again after 2 minutes, then 10, then 30; the notification opens the log.
- **A file called `something.damaged-….json`.** That file couldn't be read, so TeamsWatcher kept a copy of it and started a new one. Nothing in it was deleted.
- **Logs** are in `~/Library/Logs/TeamsWatcher/`: `teamswatcher.log`, one `ownscribe-*.log` per recording and one `update-*.log` per update. Those older than 90 days are deleted.

## Uninstall

Quit TeamsWatcher and drag it from Applications to the Trash. Your recordings in `~/ownscribe` stay. To remove the rest as well, delete these folders:

| Folder | What's in it |
|---|---|
| `~/.config/teamswatcher`, `~/.config/ownscribe` | Settings and projects |
| `~/.local/share/ownscribe` | Remembered voices |
| `~/.cache/ownscribe`, `~/.cache/huggingface` | AI models and search indexes (other AI tools may use the second one too) |
| `~/Library/Logs/TeamsWatcher` | Logs |

With the Homebrew version, run `teamswatcher-uninstall`, then `brew uninstall teamswatcher`.

## Privacy and consent

Audio, transcripts, summaries and emails never leave the Mac unless you copy the notes to a synced folder, upload them yourself or connect an AI app. The only downloads are the AI models (transcription, summaries, voices and search), once each, and TeamsWatcher's own updates.

Tell people when you're transcribing a call, especially clients; some places and companies require everyone's consent. Remembered voiceprints are biometric data in many places: tell people, follow your company's rules, and use **Forget All Remembered Voices…** when someone asks.

---

## For maintainers

| Path | What it is |
|---|---|
| `*.swift`, `Info.plist`, `build.sh` | The menu bar app: `main.swift` (menu, hotkeys, notifications), `MenuBar.swift` (the menus at the top of the screen), `Library.swift` (meetings window, commitments), `MeetingViews.swift`, `Emails.swift`, `Home.swift`, `Inbox.swift`, `Prep.swift` (before a call), `CallNames.swift`, `Projects.swift` (project pages, Plan), `Integrations.swift` (calendar, Reminders), `Insights.swift`, `LiveCaptions.swift`, `Speakers.swift`, `Ask.swift`, `QuickSearch.swift`, `Draft.swift`, `Dictation.swift`, `Settings.swift`, `Welcome.swift`, `Backup.swift`, `Report.swift`, `MenuIcon.swift`, `Reference.swift`, `Setup.swift` and `Updater.swift` (self-contained app only) |
| `ownscribe/` | The ownscribe fork: transcription, speakers, summaries, action items, commitments, emails, plans, `ask`, `update`, `correct`, Markdown export, the MCP server. See `ownscribe/FORK.md`. |
| `ownscribe-config.toml` | Default transcription settings installed by setup |
| `teamswatcher-setup`, `install.sh`, `uninstall.sh` | Setup and removal |
| `Formula/teamswatcher.rb` | The Homebrew formula (this repo is its own tap) |
| `release.sh` | Publishes a Homebrew release |
| `tools/bundle-app.sh`, `make-dmg.sh`, `publish-dmg.sh` | The self-contained app, its disk image and its GitHub release |
| `docs/build-plan.md` | The phased plan for commitments, Home, email and project features |
| `tools/screenshots/library.py` | Makes the made-up library the README pictures were taken with (see below) |
| `AppIcon.png`, `AppIcon-small.png`, `tools/make_icon.py` | The app icon, a simpler one for the smallest sizes, and the script that draws both |

The self-contained app is on the `bundled-app` branch. `main` still has the Homebrew version, 0.9.0.

**Publishing the app:** set the version in `Info.plist` and commit, then run these in order, trying the disk image before the last one. People are offered the new version as soon as it's published.

```
tools/bundle-app.sh                 # the app with everything it needs inside (--reuse keeps Python from last time)
tools/make-dmg.sh --notarize        # dist/TeamsWatcher-<version>.dmg, checked by Apple
tools/publish-dmg.sh <version> "What's new"
```

**Publishing the Homebrew version:** commit, push, then `./release.sh <version>`. It tags the commit, points the formula at the release and pushes. The repo must stay public and named `homebrew-teamswatcher`.

**README pictures** are of the real app, with made-up calls. Make the library in a new folder with `ownscribe/.venv/bin/python tools/screenshots/library.py FOLDER`, then open the app on it, with both variables so it can't touch your own data: `HOME=FOLDER CFFIXED_USER_HOME=FOLDER build.noindex/bundle/TeamsWatcher.app/Contents/MacOS/TeamsWatcher`. Quit your own copy first. `screencapture -o -l<window number>` takes one window without its shadow.

### Signing

Every build is signed with the best certificate in your login keychain, so macOS keeps the Accessibility, Microphone, Screen Recording and Calendar permissions across updates:

1. A **Developer ID Application** certificate, if you have an Apple developer account. It has to be in the keychain of the Mac you build on, with its private key: on the Mac that has it, export it from Keychain Access (**My Certificates**) as a .p12 file, open that on the other Mac, then delete the file. Check with `security find-identity -v -p codesigning`. Builds also get the hardened runtime and a secure timestamp, so they can be notarized.
2. Otherwise a self-signed **TeamsWatcher Local Signing** certificate, made once with `tools/make-signing-cert.sh`.
3. Otherwise ad hoc, and macOS asks again after each update.

Setup says which one it used, and why when it isn't the first. It re-signs an installed copy when a better certificate turns up. Allow the permissions one last time after that, and choose **Always Allow** if codesign asks for the key. Over SSH the login keychain is locked: run `security unlock-keychain ~/Library/Keychains/login.keychain-db` first, or run setup in Terminal on the Mac. To force one certificate, set `TEAMSWATCHER_SIGN_ID` to its name or SHA-1.

Notarizing reads the notarytool keychain profile `teamswatcher-notary` (made once with `xcrun notarytool store-credentials`; set `TEAMSWATCHER_NOTARY_PROFILE` for another). `tools/notarize.sh` does the same for an installed Homebrew build, and leaves a zip in `dist/`.

**Tests:** `cd ownscribe && uv run pytest` and `uv run ruff check src tests`. The Swift app has no automated tests, so check `./build.sh` before releasing.

Telling speakers apart uses sherpa-onnx (pyannote segmentation 3.0 and 3D-Speaker CAM++) on the "Them" track only, downloaded from sherpa-onnx's GitHub releases with pinned SHA-256 checksums.
