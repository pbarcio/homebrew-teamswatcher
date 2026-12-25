# Handoff

Written 2026-12-23, at commit `1795d0f` on `claude/teamswatcher-claude-subscription-8mpxr2`. This file is for whoever picks the project up next. `README.md` describes every feature for users and `ownscribe/FORK.md` lists what the Python side adds to upstream; this covers what those don't.

**Read this first**

- Work up to `407013a` was written in a Linux container with **no Swift compiler**. It has since been compiled on a Mac, with fixes.
- **Nothing has been merged since 0.9.0**, and Homebrew is still on it. 0.10.0 is released from `bundled-app` as a disk image. The branch is 32 commits ahead of `main` (plus this file). Don't merge, tag, open a pull request or run `release.sh` unless the user asks.
- **The repository is public.** Keep names of people, clients and employers, and anything from real meetings, out of code, tests, commits and docs. No passwords, keys or certificate files, ever.

## What the app does

TeamsWatcher is a Mac menu bar app meant to be one place for calls, email and to-dos across many projects: what you owe, what others owe you, and where each item came from. Everything runs and stays on the Mac.

1. It sees Teams, Zoom or Webex open the microphone and starts recording, then stops when the call ends.
2. It transcribes the call with the speakers labeled, and writes a summary, action items, chapters and a follow-up email draft with a local model.
3. Action items, filed emails and typed items become one list of commitments, shown as I Owe and Waiting On, by project.

Around that: Home, an Inbox for sorting, a prep page before calls, project pages, People, Ask, live captions and translation, dictation, reply drafts, quick search, filing from Apple Mail, and a read-only MCP server (off until connected in Settings › About, where `reference.py` also shows every tool and command).

## How it's built

Two parts that talk through command-line calls and shared files:

| Part | What it is |
|---|---|
| `*.swift` (repo root) | The app: AppKit and SwiftUI, macOS 14.2+, Apple Silicon, compiled by `build.sh` with plain `swiftc`. No Xcode project, no packages. Live captions and dictation need macOS 26. |
| `ownscribe/` | A Python fork of [paberr/ownscribe](https://github.com/paberr/ownscribe) 0.15.0: recording, Whisper (MLX), telling voices apart, the local summary model (Qwen 3.6 35B-A3B, about 21 GB), and all the logic over meetings, emails and commitments. Includes a Swift audio helper in `ownscribe/swift/`. |

- **Setup:** `./install.sh` runs `teamswatcher-setup`, which installs ownscribe with uv, builds the audio helper, builds and signs the app, installs it and adds it to Login Items.
- **Where the app's code is:** `main.swift` holds the app delegate (menu, detecting calls, recording, background jobs, notifications, saving settings). `Library.swift` holds the main window, its model, commitments and the meeting page. The other files are one feature each. `MenuBar.swift` is the menu bar at the top of the screen; its recording shortcuts match the menu bar icon's menu. `SidebarList` (Library.swift) doesn't watch the model: it's redrawn only when its `SidebarState` changes, so anything new it shows has to be added there.
- **How they connect:** the app runs `ownscribe <command> --json` (`OwnscribeJSON.run` in `Insights.swift`) and reads the recording folders directly for speed. Recording runs inside `/usr/bin/script`, with options passed through environment variables and a small options file.
- **Data:** everything about meetings is plain files under `~/ownscribe` (layout in the README). Settings are in `~/.config/teamswatcher/config.json` (app), `~/.config/ownscribe/config.toml` (transcription), `~/.config/ownscribe/projects.json` (projects) and `~/.config/ownscribe/mail_sync.json` (how far Mail was read). Remembered voices are in `~/.local/share/ownscribe/voices.json`. Logs are in `~/Library/Logs/TeamsWatcher`.
- **Both sides change the same JSON files.** Always write them safely: `files.write_json` / `write_text` in Python, `SafeFile` (`Library.swift`) and `ActionsFile.save` in Swift. They swap the new file in whole and keep a damaged one aside.

### Working on it

```
git fetch && git checkout claude/teamswatcher-claude-subscription-8mpxr2 && git pull
./build.sh                                   # compile the app only
./install.sh                                 # build, sign and install everything that changed
cd ownscribe && uv run pytest && uv run ruff check src tests
```

- `./install.sh` reinstalls ownscribe by itself when anything in it changed. `--upgrade` is only needed to also fetch newer versions of its dependencies. `--rebuild` reinstalls the app even if it's unchanged.
- **The self-contained app** (branch `bundled-app`): `tools/bundle-app.sh` builds it (`--reuse` keeps Python and its libraries from last time), `tools/make-dmg.sh` makes the disk image, `--notarize` sends it to Apple, `tools/publish-dmg.sh` publishes it. The last two only with the user's OK.
- **A new Swift file** has to be added in three places: both lists in `build.sh` and the hash list in `teamswatcher-setup`.
- **Adding a field to a struct** can break places that build it in other files. Search for every caller.
- `uv run` creates `ownscribe/uv.lock`, which isn't tracked. Leave it out of commits.
- The app and its commands work on real data in `~/ownscribe`. Try anything that changes files on a copy, or with `--dry-run` / preview where the command has one.
- The README pictures are of the real app on a made-up library from `tools/screenshots/library.py`; the README (For maintainers) says how to take them. A test copy needs `CFFIXED_USER_HOME` as well as `HOME`, or it opens the real data.
- An older checkout on a Mac may hold a hand-applied patch or a stash from 22 December (to `Ask.swift` and `Draft.swift`). The fix is in the branch (`3d90de1`). Look at `git status` and `git stash list` before pulling.

## What's finished

Built and pushed. "Finished" here means written, with tests on the Python side; see the next section for what has been tried.

- **Recording and notes:** automatic recording, transcripts with speakers, summaries, action items, chapters, follow-up drafts, in-person and voice memo recordings, imports.
- **All six phases of `docs/build-plan.md`:** commitments, Home, email, "Looks done?", project add-ons (milestones, risks, people, blocked-by, scope changes), links and notes, Markdown export.
- **Since then:** Inbox with keyboard triage, Prepare before a call, Ask over calls, emails and commitments with sources, learning from corrections, quality scores, merging and renaming people with company and project, ignoring a voice, notes on closed items, fresh start, stale and snooze, text size with ⌘+ and ⌘−, call names from the calendar.
- **Reliability pass (`2ac000e`, `2976e7f`):** a call that's cut off is finished later (`ownscribe recover`), recording stops and is written up if the app dies, files survive a crash, long background jobs have limits, failed recordings back off before retrying.
- **Email import limit (`219190d`, `1795d0f`):** Settings › Recording › Email › Only emails from, default 30 days, by the date an email was sent. A test with 20,000 made-up emails took about 6 seconds.
- **Settings inside the main window (`1795d0f`):** at the bottom of the sidebar; the menu bar item and ⌘, open the same page.
- **Version number:** `release.sh` writes it to `Info.plist` in the tagged commit, so Settings › About and the notarized zip's name are right from the next release on.
- **A Mail check makes way for a call:** it's stopped when recording starts and carries on once the call is processed.
- **Smaller Macs:** with less than 32 GB of memory, setup uses Llama 3.1 8B for summaries instead of the 21 GB model.
- **Signing:** setup uses a Developer ID certificate when that Mac has one, and says why when it doesn't. `tools/notarize.sh` makes a notarized zip.

- **Self-contained app (branch `bundled-app`; 0.9.0 is a notarized test version, posted as the pre-release `v0.9.0-app-test`; 0.10.0 is the first real release, for the self-contained app only: Homebrew and `main` stay at 0.9.0):** the app carries its own Python, ownscribe, audio helper and ffmpeg, so it needs no Homebrew, uv or Xcode. A setup window at first launch asks for the permissions and downloads the models (`Setup.swift`), and updates come from GitHub Releases (`Updater.swift`), installed only when signed with this Developer ID. Homebrew installs keep working as before.
- **Setup's Ask Again** clears refused Microphone and Screen Recording permissions with `tccutil` and reopens the app: ones left by a differently signed copy look turned on but don't count. `tccutil` only knows apps in an Applications folder, so test it from there.
- **One action item list:** the summary's own list is hidden beside the action items. When none were found in the transcript, the summary's are offered under "Mentioned in the summary", each with an Add button.
- **Model downloads carry on where they stopped** (`downloads.py`): huggingface_hub starts a stopped file over. Each one is checked against its SHA-256.

## What's untested

**Self-contained app, tried on a Mac on 23 December:** a recording and summary with Homebrew, Xcode and uv blocked; the setup window's download, Stop, Continue and Done; an update from 0.9.0 to a 0.9.1 test image, and refusing one signed by someone else and one changed after signing. Notarized by Apple the same day (the first scan took about 45 minutes). Not tried: a Mac that never had TeamsWatcher (permission prompts from scratch), an update from a real GitHub release. Moving an older install over to it worked on the user's work Mac on 23 December, after resetting its Microphone and Screen Recording permissions with `tccutil` (README, Updating); transcription crashed there (macOS 26.6): uv had picked libraries for macOS 27, the build Mac's version. `bundle-runtime.sh` now builds for macOS 14.2 and stops if anything needs a newer one. The fixed build works there: a recording got its transcript, two voices, summary and chapters. A real Teams call is still to do. To try an update, start the app with `TW_UPDATE_URL` set to a file like GitHub's `releases/latest`.

**Compiled and installed on a Mac on 23 December** (16 GB, macOS 27): no errors. Checked there: Settings opens with ⌘,, saves, survives a restart, keeps unsaved changes across pages, and Undo Changes works; a Mail check (a stand-in) stops when a recording starts and restarts after it. Not checked yet: a real call, and the rest of the list below.

**Check these on the Mac, roughly in this order:**

1. `./build.sh` compiles.
2. Settings opens from the sidebar, the menu bar and ⌘,. Changing something and saving works, and is still there after a restart. Unsaved changes survive looking at another page. Undo Changes works. A project added from another page meanwhile isn't lost.
3. Turning on the email limit clears the backlog quickly and gives one notification at the end.
4. Setup stops a running Mail check instead of refusing to install.
5. A short Teams test call has both sides in the transcript. This matters most after switching to the Developer ID certificate, because it uses stricter permissions.
6. Force quit during a recording of two or three minutes: it should stop by itself and its notes should appear in the list.
7. Live captions: changing the language or translation in Settings during a call.
8. `tools/notarize.sh` has not been reported as run on the current code.

**Tests:** all 721 Python tests pass on a Mac. Two in `test_config.py` (`TestResolveDiarizationDevice`) fail if the files run in a different order, because torch gets imported twice. The Swift app has no automated tests.

**Not reviewed closely in the reliability pass:** `whisperx_transcriber.py` (the backup transcriber), `multilingual.py`, `textlang.py`, and most of `evaluate.py`.

## Known bugs and limits

- **Voice matching is weak.** The user reported that remembered voices were recognized only 5–10% of the time. It was reworked in `53fbc83`, but there's no result from real use yet. Sometimes one "voice" is a mix of several people; those can be ignored, not split.
- **A direct call during a scheduled online meeting** gets that meeting's name.
- **Old calls named "Teams NRC"** (a Teams background window) keep that name when nothing was in the calendar at the time.
- **Renaming or merging people** doesn't change their name inside summary sentences.
- **Old emails imported before the limit** stay filed. There's no bulk way to remove them.
- **Text size** doesn't affect the live captions strip or a few small icons and badges.
- **On other people's Macs** Homebrew compiles the app locally, so it isn't signed with the Developer ID certificate, and macOS may ask for permissions again after each update.

## Decisions and why

| Decision | Why |
|---|---|
| Everything stays on the Mac; no cloud services | Calls and email are confidential. The MCP server is the one exception: whatever Claude reads through it goes to Claude. |
| The app never decides a project's status. It shows facts and the user sets the status. | The user doesn't want a computed verdict. |
| Nothing closes by itself. "Looks done?" is a suggestion with one click to accept. | A wrong guess would hide real work. |
| Every item shows where it came from | Extracted owners and dates can be wrong, so the source has to be one click away. |
| No Gantt charts, resource planning or time tracking | Out of scope from the start. |
| It has to stay quiet and fast: few notifications, short windows, lists set aside rather than deleted | A large import of old data made the lists noisy. |
| Calls take the calendar meeting's exact name, before the Teams window's, with no topic added | The user asked for the name only. |
| Topics, the weekly digest page and Today are gone from the sidebar | The user found them useless as separate pages. The week is in Project Status, and Today is part of Home. |
| Light mode by default. Plus Jakarta Sans for titles only, the system font for reading. | The style comes from the user's Stories app; its font was hard to read at small sizes. |
| Email is read from Apple Mail's files, not a Microsoft sign-in | It needs no approval from an IT department. It does need Full Disk Access. |
| The email limit goes by the sent date and defaults to 30 days | Adding an account to Mail downloads years of email with new file dates, so all of it looked new and took days. |
| Settings has a Save button, and saving writes only what was changed there | Projects, the menu and live captions change some of the same settings while the page is open. |
| Developer ID first, then a local certificate, then none | The same certificate on every build keeps macOS permissions across updates. |
| No CI for the app | The user was offered it and is fine with how it is. |

## Next steps

1. **Go through the checks above** that are still open.
2. **Get the Developer ID certificate onto this Mac** if `security find-identity -v -p codesigning` doesn't list it. The README (Updating) says how to move it. Notarizing also needs the `teamswatcher-notary` keychain profile, made once with `xcrun notarytool store-credentials`. The user does both of these; don't ask for the files or passwords.
3. **The self-contained app is the way forward** (the user's choice: for them and a couple of coworkers, from GitHub Releases, no App Store). Released as 0.10.0; the work Mac updated to it from inside the app. 0.10.1 adds a progress window to updates. 0.11.0 adds the full menu bar, printing, storage and login settings, and is faster with many meetings. 0.12.0 adds: summary model choice, direct calls named after the caller, renames followed into summaries, names in live captions by voice (`speakers/live.py`), naming a line mid-call, corrections move a remembered voice instead of copying it. 0.13.0 adds: Ask by meaning (`meaning.py`: EmbeddingGemma through llama.cpp, vectors in `~/.cache/ownscribe/meaning.db`, blended with the word search) and follow-up questions, backup and restore (`backup.py`), Report a Problem (`Report.swift`: only lines on an approved list are taken from the logs, so add new log messages there), and calls recorded before the models are downloaded wait for them. 0.14.0 adds: a new icon and a menu bar icon that moves (`MenuIcon.swift`), connecting AI apps and the Reference (`Reference.swift`, `reference.py`). 0.14.1 fixes: quick search kept showing its first list while you typed (rows carried their position as an id), For you only knew the Mac account's name, and a person's page left out items typed in or from emails. Next: a real Teams call, then whether to merge `bundled-app` into `main` and what to do with the Homebrew version.
4. **Release when the user says so.** `main` has only a merge commit that this branch lacks, so merging should be clean. Homebrew users are still on 0.9.0.
5. **Improve voice matching and action items from real numbers.** Both wait on the user: the output of `ownscribe voices check`, and 10–15 meetings marked **Checked: this list is right** followed by **Score Now** in Settings › Notes › Quality.

**Offered, not answered. Don't build these without a yes:**

- a morning notification of what's due
- naming leftover "Teams NRC" calls from their summaries
- a way to clear out old emails that were already imported

**On hold by the user's choice. Don't start or suggest them:** the iPhone app, Microsoft or Teams sign-in, more project management features. Their designs and `docs/build-plan.md` ("Later") are there for when the user brings them up. Mockups are in `design/`; `design/backlog-mockups/gen.py` redraws the ones that aren't tracked.
