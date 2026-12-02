# Speedate

At the start of every session, read `docs/brief.md`: what this is, the standing rules, the milestones, and where we left off. Then say where things stand in one line and ask what's next. Builder-level detail (extraction rules, popup keys, saving, speed budget) is in `docs/spec.md`.

## Talking to me
- Plain language by default: what I'll see, do or notice. No code, file names, commands or error text unless I ask, or unless I need to open something (then say plainly which file and where).
- If I ask what something means, or run /explain, explain it plainly with what it means for the product.
- Before building, make sure you understand what I want. Ask 3–5 short questions with suggested defaults, only where you'd otherwise have to guess. Don't ask me technical questions.
- Don't add features I didn't ask for. Suggest them separately if you think they matter.

## Before building
- Show a short plan: what will change for me, what stays the same, choices you made, and how I'll try it. Wait for my OK. Small fixes get a 2–3 line plan, but still wait.
- For anything I'll see, describe it precisely or make a quick mockup first.
- If a technical choice changes something I'd notice (speed, cost, privacy, accounts, what I can do later), explain the options in practical terms, say whether it can be undone, and recommend one. Never recommend something that breaks what I've told you I want.

## While building
- Follow every standing rule in docs/brief.md.
- Stay in scope. If something else should change, ask.
- Keep fixes general, not just for my example.
- Keep it simple: the simplest approach that does the job.
- Never, without asking me separately (with what it means and how to undo it): change my computer outside this folder, start things at login, make the tool reachable from other devices, create anything in my online accounts, push or publish.
- Save evidence (screenshots, outputs) in `evidence/` inside this folder, which is git-ignored.
- If I change my mind mid-way, stop, tell me where things stand, and re-plan with me.

## Parser bugs
- Whenever I report a parsing bug, first add the phrase with its expected result to `tests/parser-cases.txt` (strict section), see it fail, then fix it. Same for bugs a review finds.

## Before saying "done"
- Run the checks and try the actual thing (open it, run it, screenshot it). Show me evidence, not "should work".
- Re-check every standing rule against the final version.
- For anything beyond a tiny fix, or anything near a standing rule, have the `acceptance-check` agent review the work against what I asked and the brief before you tell me it's done. Fix what it finds.
- Then tell me: what changed for me, numbered steps to try it, and anything worth knowing.
- Update docs/brief.md (milestones, decisions, known limits, where we left off) and commit everything. Ask before pushing anywhere.

## Technical notes
- Layout: `Speedate.xcodeproj` (app, menu bar only) + `Speedate/` (app code, auto-synced folder) + `Packages/SpeedateCore` (parsing rules, no UI) + `Config/` (signing xcconfig, entitlements).
- Checks: `scripts/check.sh` runs everything (unit tests, the phrase table, and `scripts/check-app.sh`: builds the app and runs `Speedate --self-check`, which opens Settings briefly and measures it). Plus the phrase table `tests/parser-cases.txt`, printed as expected vs. got, with "now" fixed at Mon Nov 30 2026 9:00 PM Los Angeles). `swift run parsecheck` in `Packages/SpeedateCore` prints just the table. App build: `xcodebuild -project Speedate.xcodeproj -scheme Speedate -derivedDataPath build/DerivedData build`.
- Run the app: build with the xcodebuild line above, then `pkill -x Speedate; open build/DerivedData/Build/Products/Debug/Speedate.app`. Claude can't press keys or screenshot here (no Accessibility/Screen Recording for the terminal), so the owner tries UI changes by hand.
- Signing: automatic, Personal Team `BQJPF9CQ5Y` set on the target in Xcode, fixed bundle ID `dev.speedate.Speedate`. Keep these stable or macOS re-asks for permissions. Hardened runtime is on, so calendar access needs the `personal-information.calendars` entitlement.
- Dates are resolved by Speedate's own rules in `DateFinder` (weekdays, today/tomorrow, in N days, next week, month/numeric dates, times, ranges), always against the `now` passed in. Apple's date detector can't take a reference date (always the real clock), so it's only a fallback for odd absolute formats. Its quirks if it's ever used more: reads "due Fri" as a span from now, defaults date-only to noon, misses "next week" and "sun 2pm".
- Time-of-day context words (evening / morning / lunch) live only in `Packages/SpeedateCore/Sources/SpeedateCore/TimeContext.swift`.
- Older XCTest files use today's date at a fixed noon and check shape; new cases belong in the phrase table instead. A table row can set its own "now" with a `[now Tue Dec 1 2026 12:45 AM]` prefix.
- The app self-check (`Speedate --self-check`) also measures the bubble layout. Keyboard focus can't be checked by a script (macOS only gives focus after a real click).
- Swift language mode 5 for the app and package (avoids strict-concurrency churn).
- Commits here use the GitHub no-reply address (`git config user.email` in this repo only, set 2026-12-02); never the owner's personal email.
- Never commit Google OAuth client secrets or tokens. They live only in `Speedate/GoogleOAuth.plist` (git-ignored, bundled into the app; template in `Config/`). `scripts/check-secrets.sh` runs as a pre-push hook (`.git/hooks/pre-push`, local only: recreate it on a fresh clone).
- Saving: every confirmed event goes into the outbox (`~/Library/Application Support/Speedate/outbox.json`, `Outbox` in SpeedateCore) before sending; `AppModel` routes to Google (`GoogleCalendarClient`) or Apple (`AppleCalendarProvider`) and retries on network return, every 60 s, on launch and after sign-in. Google event IDs come from the outbox item ID, so retries can't duplicate (409 = already saved).
- Google sign-in: `GoogleAuth` (PKCE, one-time listener on 127.0.0.1, refresh token in Keychain service `dev.speedate.google-oauth`). Scopes: calendar.calendarlist.readonly + calendar.events.owned. The account email comes from the primary calendar's ID (no extra scope).
- Public website (home + privacy policy for Google's Branding page): `site/` is its own git repo (git-ignored here), pushed to the public repo kevincoj/speedate-site and served by GitHub Pages. Commit there only with the GitHub no-reply email (set in `site/.git/config`); never put the owner's name or email on the pages. Keep the privacy policy true to what the app does: update it when what's sent or stored changes.
- Capture: `CaptureController` (app) runs `/usr/sbin/screencapture -i -x -o <temp file>`, deletes the file after reading, `TextReader` (SpeedateCore, Apple Vision, accurate) → `CaptureExtractor` (rows → blocks → timestamps as reference "now" → one event per date → title/place/notes). Rules to change go in CaptureExtractor; every capture bug goes into `tests/capture-cases.txt` first (same rule as parser bugs). `swift run capturecheck` draws each case as a stand-in image (saved to evidence/standins/), reads it with real recognition (fast and accurate), and runs `tests/private-fixtures/` (git-ignored; README there). `DUMP=<case name or part of a private screenshot's file name> swift run capturecheck` prints the raw lines the reader returns. macOS screenshot names have a narrow no-break space before "PM": rename private fixtures to plain names. Crop a screenshot to what was actually dragged over (Speedate's own popup in it gets read too).
- Images must be decoded before their file is deleted: `TextReader.load` forces it (CGImageSource is lazy; a deleted file reads as blank → 0 lines). Use `TextReader.loadAndRemove` for captures. capturecheck stand-ins and the app self-check go through file → loadAndRemove → read on purpose.
- Debug a capture: `open build/DerivedData/Build/Products/Debug/Speedate.app --args --debug-capture "$PWD/evidence/captures"` keeps the last capture as last-capture.png; the log line "Capture: permission … · image … px = … pt" (`/usr/bin/log show --last 10m --info --predicate 'subsystem == "com.speedate.app"'`; plain `log` is a zsh builtin) shows permission, size and drag end.
- Checklist (2+ captured events): logic and keys in `Checklist` (SpeedateCore, unit-tested in ChecklistTests), drawing in `ChecklistController` (app). Already-added fingerprints: `AddedHistory` (Application Support/Speedate/added.json). Typing on a row: `QuickAddParser.edit(_:with:)` (RowEdit.swift) changes only what the phrase names; tested in ChecklistRowEditTests. Batch save: `AppModel.submitBatch` → one bubble from `BatchSummary`; Undo only the sent ones. `AppModel.testSend`/`testDelete` let the self-check save without a real calendar.
- Checklist guards: `Checklist.hasEdits` (title/date/place, not ticks) drives the Esc warning, click-away (`closesOnClickAway`) and ⇧⌘E (`ChecklistController.holdForNewCapture`, called from `CaptureController.start`). The self-check imitates click-away and ⇧⌘E by calling these directly (real focus changes and the hotkey can't be scripted); keys are sent as real key events through the window (`pressKey`).
- Speed checks in the self-check (capture popup, checklist) count the middle of 5 timed runs after `CaptureController.warmUpNow()` and print every run; a single first read of a new picture swings 95–330 ms.
- First-read speed: macOS lets the text reader cool down within seconds of not being used (5 s idle → ~200 ms first read, 15 s+ → ~400 ms; reusing the request object or CPU-only doesn't help). So `TextReader.warmUp()` runs at launch and again when ⇧⌘E starts the drag (`CaptureController.start`). `scripts/first-read.sh` (IDLE, DRAG, RUNS) times first reads of the private screenshots in fresh processes, with and without that warm-up.
- NLTagger is told the text is English (`setLanguage`): letting it guess on short lines loads other language models (50–100 ms first use).
- Text size in captures is measured as width per character, not box height (Vision's box heights vary 24–36 px for the same font).
- Menu: built by `StatusMenu.fill` (shared by the app, self-check and demo). "Recently added" = `RecentlyAdded` (SpeedateCore, memory only, tested in RecentlyAddedTests); AppModel adds on `.sent` and removes on Undo.
- Demo: `scripts/record-demo.sh` → `Speedate --demo <folder>` (`Demo.swift`), launched with `open` so Speedate's Screen Recording/Calendar permissions apply. Don't touch the keyboard or mouse while it runs. It writes demo/report.txt (OK/DIFF per check), demo/frames/ (full and half-size stills). Popups use `placementBounds` (stage as the screen); a menu must be opened from the run loop (`RunLoop.main.perform`), not the main queue, or the script freezes while it's open. Leftover "Speedate Demo" calendars are removed only if they hold just demo events (On My Mac/iCloud only).
- Slash commands (milestone 5): logic in SpeedateCore (`SlashCommand`/`EventSearch`/`MovePlanner`/`CommandChecks` in SlashCommand.swift, `SlashSession` for the popup's states and keys, `CommandRunner` for run/Undo/"Undo delete", `GoogleEventRequests` for list/patch/delete URLs and parsing; tested in SlashCommandTests). App: `QuickAddController` shows the list (`handleSlash`, `renderCommand`), `AppModel.perform` / `undoCommand`, `AppleCalendarProvider.upcoming/move/delete/restore`, `GoogleCalendarClient.upcoming/move/delete/restore` (always `sendUpdates=none`, occurrence IDs from `singleEvents=true`). Self-check uses `AppModel.testFetch`/`testEditor`. Tests waiting on async fetches use `SlashSession.waitForFetches()`; a failed fetch is retried only when you type again (otherwise it loops).
- Apple Calendar check: `scripts/apple-check.sh` → `Speedate --apple-check <folder>` (`AppleCheck.swift`, launched with `open` so Speedate's Calendar permission applies; report in evidence/apple-check/report.txt). Throwaway "Speedate Check" calendar in iCloud (On My Mac if none), events titled "Speedate check …", removed at the end (a leftover is recognised by evidence/apple-check/.check-calendar-id or by holding only its own events). Not part of check.sh (it touches iCloud); run it after changing `AppleCalendarProvider`. After `store.reset()` fetch the calendar again by ID (old objects "don't belong to that event store"). Calendar clears a deleted event's alerts, so copy details before `remove`.

