# Speedate

A Mac menu bar app that turns a date you see on screen into a calendar event in a few keystrokes.

Press a hotkey, drag a box around anything with a date in it (an email, a course page, a flyer, a group chat), check what Speedate found, press Enter. It's in your calendar. A second hotkey opens a quick-add box for typing an event in plain words.

![Speedate demo: a syllabus table captured into four calendar events that then show in Google Calendar, a quick-add typed in plain words landing on Wed Oct 7, and a week of classes captured and sent to one chosen calendar](docs/demo.gif)

*The real app with scripted input, recorded by `scripts/record-demo.sh`; the events are really saved to a throwaway Google account and shown in its Google Calendar.*

## What it does

- **Capture (⇧⌘E):** drag over part of the screen. Speedate reads the text on your Mac, finds the dates and builds events from what's around them: title, date and time, place, and a note with the text it read.
  - One event opens a small popup with the fields filled in. Fields it's unsure of are shown as guesses, ready to be typed over.
  - Two or more open a checklist: upcoming events are ticked and past ones aren't. Type on a row to change it ("fri 3pm", "in Royce 190"), Space to tick, Enter to add.
- **Quick-add (⇧⌘D):** type `math 27b office hours thurs 3-4pm ms 4120` and press Enter.
- **Deadlines vs. events:** "due Fri 11:59pm" becomes a short deadline entry ending at that time, not a one-hour meeting.
- **Reads dates the way people write them:** "tmr 7p", "next Tuesday 2–3pm", "Thu 29-Oct", "Dec 6 from 12–3pm", "Due Date: Friday, December 11, 2026 9:00 AM". Relative dates in a chat or email count from when the message was written ("Yesterday 9:41 PM … dinner tmr?"), not from when you capture it.
- **Move or delete an event (/move, /delete):** in quick-add, type `/move midterm` or `/delete dinner` (also /mv, /reschedule, /del, /rm, /cancel). Your upcoming events (next 60 days, or the day you name: `/delete math 47 tue`, `/cancel lecture dec 15`), show as you type with their calendar's name (Google: only calendars you own; Apple: calendars you can change, with a warning on events someone else organized); ↑/↓ and Enter pick one. For a move, type the new time (`fri 3pm`): the length stays the same and the popup shows old → new (a bare hour like "9" takes morning or evening from the event, marked as a guess). A delete asks once more. Guests are never notified, a repeating event changes only that occurrence, and both end with Undo.
- **Click a bubble** ("Added", "Moved"…) to open that event in your calendar.
- **History (menu → History…):** every batch Speedate added, moved or deleted for the last 60 days, each with "Undo this batch". It still works days later, and if some of the events were changed since, it asks first (Undo anyway / Skip changed / Cancel).
- **Checklist details:** ⌘I (or "Show details") shows each row's full place, which parts are guesses, and the calendar it goes to.
- **Due dates:** deadlines are saved as "Due: …". One with no time is all day on its date (it stays on that date if you travel). "11:59 PM ET" is converted to your time, with the original kept in the notes. "Due before class" takes the class start when the class schedule is in the same capture.
- **Recently added:** the menu bar menu lists the last 5 events Speedate added; click one to open it in your calendar.
- **Nothing is added without your confirmation.** After saving, a small bubble says "Added ✓" (⌘Z to undo), or "Couldn't add" (⌘R to retry, ⌘E to edit). Events that can't be sent yet wait on disk and go out when the connection is back.

Both hotkeys can be changed in Settings.

| Key | What it does |
|---|---|
| ⇧⌘E | Capture part of the screen |
| ⇧⌘D | Quick Add: type an event, or / for commands (/move, /delete) |
| Enter | Add (in the checklist: the ticked rows) |
| ⌘Enter | Checklist: add all |
| Space · ↑ ↓ · Tab | Checklist: tick, move between rows |
| ⌘A | Checklist: tick all / untick all |
| ⌘E | Checklist: open a row in the full popup |
| Esc | Cancel |
| ⌘Z · ⌘R · ⌘E | While a bubble shows: Undo (on "Added ✓") · Retry · Edit |

In capture lists of 5 or more rows, Enter checks guesses about when before adding; type to fix a row, or ⌘Enter to add immediately.

## How it works

![Syllabus to calendar in four steps: press ⇧⌘E and drag over the dates, check the list, press Enter, and the events are in Google Calendar](docs/steps-syllabus.png)

![Quick-add in four steps: press ⇧⌘D in any app, type “dinner with sam tmr 7”, press Enter, and it's in Google Calendar on Wed Oct 7](docs/steps-quickadd.png)

*Frames from the demo recording above.*

- **Text recognition on your Mac:** Apple's Vision framework (the engine behind Live Text) reads the captured image. The image is held in memory only for the read and its temporary file is deleted at once.
- **Its own date parser, no AI:** a rule-based parser (`Packages/SpeedateCore`) groups the text into lines and blocks, finds dates, times and ranges, works out the "written at" time of chats and emails, picks a title (largest line, field labels like "Due Date:", event words, list patterns) and a place. Every rule is pinned by a phrase table (`tests/parser-cases.txt`) and a capture table (`tests/capture-cases.txt`) that's drawn as stand-in screenshots and read back through the real text recognizer.
- **Calendars:** Google Calendar (signing in through your browser, with the narrowest scopes that can add events and list calendars) or Apple Calendar (EventKit, any account set up on the Mac). Events go to a small outbox file before sending, so a failed save is never lost and retries can't make duplicates.
- **Speed:** the popup appears within about 300 ms of letting go of the drag. The reader is warmed up at launch and again when ⇧⌘E is pressed, because macOS lets it cool down within seconds.

Native Swift (AppKit + SwiftUI for Settings), macOS 14 or later, menu bar only.

## Privacy

- What you capture never leaves your Mac. Text recognition and parsing run locally, with no AI service and no analytics.
- The only thing sent anywhere is the event you confirm, to the calendar you chose.
- /move and /delete read your upcoming events (from your Mac for Apple Calendar, from Google for Google Calendar) only while you type a command, keep them in memory only, and change only the event you pick and confirm.
- Google sign-in is stored only in the macOS Keychain. Speedate has no accounts or servers of its own.
- On disk (in `~/Library/Application Support/Speedate`): events waiting to be sent; fingerprints of events already added (so the checklist can say "already added"; these are hashes, not titles); and History, the last 60 days of what Speedate added, moved or deleted (titles, dates, places, calendars, the first line of what was captured or typed; a deleted event's notes too, so it can be put back), so it can be undone later. Older entries are deleted. History never leaves your Mac.

## Building it yourself

You need macOS 14 or later and Xcode 27 (what it is developed and tested with; older versions are untested). There's no installer: you build and run it from source.

1. **Clone and open** `Speedate.xcodeproj`. Select the Speedate target › Signing & Capabilities and choose your own team (a free Personal Team works). If you change the bundle ID, change it in `Config/Signing.xcconfig` too. Keep the team and bundle ID the same between builds, or macOS asks for its permissions again.
2. **Apple Calendar only? Skip to step 4.** Without a Google client, Speedate saves through Apple Calendar (any account added to the Calendar app) and Settings just won't offer Google.
3. **Google Calendar (optional): set up your own OAuth client.** Speedate doesn't ship one.
   1. In [Google Cloud Console](https://console.cloud.google.com/), create a project and enable the **Google Calendar API**.
   2. Under **Google Auth Platform**, set up the consent screen (External). Add the scopes `https://www.googleapis.com/auth/calendar.calendarlist.readonly` and `https://www.googleapis.com/auth/calendar.events.owned`. While the app is in "Testing", add your Google account as a test user (testing sign-ins expire after 7 days; "In production" without verification shows an "unverified app" warning instead).
   3. Create an OAuth client of type **Desktop app**.
   4. Copy `Config/google-oauth-template.plist` to `Speedate/GoogleOAuth.plist` and fill in the client ID and secret. **`Speedate/GoogleOAuth.plist` is git-ignored: never commit it.** `scripts/check-secrets.sh` checks tracked files and history for Google credentials; install it as a pre-push hook with `ln -s ../../scripts/check-secrets.sh .git/hooks/pre-push`.
4. **Build and run** (⌘R), or from the terminal:
   ```sh
   xcodebuild -project Speedate.xcodeproj -scheme Speedate -derivedDataPath build/DerivedData build
   open build/DerivedData/Build/Products/Debug/Speedate.app
   ```
   Speedate lives in the menu bar (no Dock icon). The first capture asks for Screen Recording permission, and the first Apple Calendar save asks for Calendar access.

**Checks:** `scripts/check.sh` runs the unit tests, the phrase table, the capture table (stand-in screenshots read with real text recognition) and the app's self-check. **Demo:** `scripts/record-demo.sh` re-records the GIF above with the real app. It saves to a throwaway Google account (signed in once with `scripts/demo-sign-in.sh`, kept apart from your normal sign-in), shows the events in that account's Google Calendar in a demo-only Chrome window, and deletes them afterwards. **Apple Calendar check:** `scripts/apple-check.sh` runs /move, /delete and Undo against real Apple Calendar events in a throwaway "Speedate Check" calendar (iCloud, or On My Mac if there's no iCloud) and removes it afterwards.

## Known limits

- English only, and dates in US style (month first for "12/5"; "29-Oct" is day-month).
- Repeating events ("every Tue/Thu 2–3:15") aren't understood yet: only the next one is found.
- The rules are tuned on real screenshots but are still rules: an unusual layout can give a wrong title or miss a date. Guesses are shown as guesses, and the full text is kept in the notes.
- A first capture several seconds after the last one can take up to ~200 ms longer than the next one, while the system's text reader wakes up. Very large captures (a whole page of text) can exceed the 300 ms target.
- Google sign-in uses an unverified app in "production" mode: Google shows an "unverified app" warning (Advanced › Go to Speedate), and it's limited to 100 users.
- ⇧⌘D and ⇧⌘E are global shortcuts, so they take over those keys in other apps (change them in Settings). For the first 10 seconds of a failure bubble, ⌘R and ⌘E belong to it in every app.
- /move and /delete can't change Apple Calendar events that have guests (Apple gives apps no way to stop the notices); change those in Calendar. Undoing an Apple delete puts back a copy, and a deleted occurrence of a repeating Apple event comes back as a one-off event.
- Not signed or notarized for distribution: build it yourself.

## License

MIT, see [LICENSE](LICENSE).
