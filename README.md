# Speedate

A Mac menu bar app that turns a date you see on screen into a calendar event in a few keystrokes.

Press a hotkey, drag a box around anything with a date in it (an email, a course page, a flyer, a group chat), check what Speedate found, press Enter. It's in your calendar. A second hotkey opens a quick-add box for typing an event in plain words.

![Speedate demo: a syllabus table captured into four calendar events, then a quick-add typed in plain words](docs/demo.gif)

*The real app with scripted input, recorded by `scripts/record-demo.sh`.*

## What it does

- **Capture (⇧⌘E):** drag over part of the screen. Speedate reads the text on your Mac, finds the dates and builds events from what's around them: title, date and time, place, and a note with the text it read.
  - One event opens a small popup with the fields filled in. Fields it's unsure of are shown as guesses, ready to be typed over.
  - Two or more open a checklist: upcoming events are ticked and past ones aren't. Type on a row to change it ("fri 3pm", "in Royce 190"), Space to tick, Enter to add.
- **Quick-add (⇧⌘D):** type `math 27b office hours thurs 3-4pm ms 6229` and press Enter.
- **Deadlines vs. events:** "due Fri 11:59pm" becomes a short deadline entry ending at that time, not a one-hour meeting.
- **Reads dates the way people write them:** "tmr 7p", "next Tuesday 2–3pm", "Thu 29-Oct", "Dec 6 from 12–3pm", "Due Date: Saturday, December 12, 2026 9:00 AM". Relative dates in a chat or email count from when the message was written ("Yesterday 9:41 PM … dinner tmr?"), not from when you capture it.
- **Recently added:** the menu bar menu lists the last 5 events Speedate added; click one to open it in your calendar.
- **Nothing is added without your confirmation.** After saving, a small bubble says "Added ✓" (⌘Z to undo), or "Couldn't add" (⌘R to retry, ⌘E to edit). Events that can't be sent yet wait on disk and go out when the connection is back.

Both hotkeys can be changed in Settings.

| Key | What it does |
|---|---|
| ⇧⌘E | Capture part of the screen |
| ⇧⌘D | Quick-add |
| Enter | Add (in the checklist: the ticked rows) |
| ⌘Enter | Checklist: add all |
| Space · ↑ ↓ · Tab | Checklist: tick, move between rows |
| ⌘A | Checklist: tick all / untick all |
| ⌘E | Checklist: open a row in the full popup |
| Esc | Cancel |
| ⌘Z · ⌘R · ⌘E | While a bubble shows: Undo (on "Added ✓") · Retry · Edit |

## How it works

- **Text recognition on your Mac:** Apple's Vision framework (the engine behind Live Text) reads the captured image. The image is held in memory only for the read and its temporary file is deleted at once.
- **Its own date parser, no AI:** a rule-based parser (`Packages/SpeedateCore`) groups the text into lines and blocks, finds dates, times and ranges, works out the "written at" time of chats and emails, picks a title (largest line, field labels like "Due Date:", event words, list patterns) and a place. Every rule is pinned by a phrase table (`tests/parser-cases.txt`) and a capture table (`tests/capture-cases.txt`) that's drawn as stand-in screenshots and read back through the real text recognizer.
- **Calendars:** Google Calendar (signing in through your browser, with the narrowest scopes that can add events and list calendars) or Apple Calendar (EventKit, any account set up on the Mac). Events go to a small outbox file before sending, so a failed save is never lost and retries can't make duplicates.
- **Speed:** the popup appears within about 300 ms of letting go of the drag. The reader is warmed up at launch and again when ⇧⌘E is pressed, because macOS lets it cool down within seconds.

Native Swift (AppKit + SwiftUI for Settings), macOS 14 or later, menu bar only.

## Privacy

- What you capture never leaves your Mac. Text recognition and parsing run locally, with no AI service and no analytics.
- The only thing sent anywhere is the event you confirm, to the calendar you chose.
- Google sign-in is stored only in the macOS Keychain. Speedate has no accounts or servers of its own.
- On disk (in `~/Library/Application Support/Speedate`): events waiting to be sent, and fingerprints of events already added (so the checklist can say "already added"). These are hashes, not titles.

## Build it

Requirements: macOS 14 or later and a recent Xcode (developed with Xcode 27).

1. Open `Speedate.xcodeproj`, select the Speedate target › Signing & Capabilities and choose your own team (a free Personal Team works). If you change the bundle ID, change it in `Config/Signing.xcconfig`.
2. For Google Calendar: create an OAuth client of type "Desktop app" in Google Cloud Console, enable the Google Calendar API, copy `Config/google-oauth-template.plist` to `Speedate/GoogleOAuth.plist` and fill in your client ID and secret. That file is git-ignored; never commit it. Apple Calendar works without this step.
3. Build and run (⌘R), or from the terminal:
   ```sh
   xcodebuild -project Speedate.xcodeproj -scheme Speedate -derivedDataPath build/DerivedData build
   open build/DerivedData/Build/Products/Debug/Speedate.app
   ```
4. The first capture asks for Screen Recording permission, and the first Apple Calendar save asks for Calendar access.

Checks: `scripts/check.sh` runs the unit tests, the phrase table, the capture table (stand-in screenshots read with real text recognition) and the app's self-check. `scripts/check-secrets.sh` can run as a pre-push hook to refuse pushes that contain credentials.

## Known limits

- English only, and dates in US style (month first for "12/5"; "12-Nov" is day-month).
- Repeating events ("every Tue/Thu 2–3:15") aren't understood yet: only the next one is found.
- The rules are tuned on real screenshots but are still rules: an unusual layout can give a wrong title or miss a date. Guesses are shown as guesses, and the full text is kept in the notes.
- A first capture several seconds after the last one can take up to ~200 ms longer than the next one, while the system's text reader wakes up. Very large captures (a whole page of text) can exceed the 300 ms target.
- Google sign-in uses an unverified app in "production" mode: Google shows an "unverified app" warning (Advanced › Go to Speedate), and it's limited to 100 users.
- ⇧⌘D and ⇧⌘E are global shortcuts, so they take over those keys in other apps (change them in Settings). For the first 10 seconds of a failure bubble, ⌘R and ⌘E belong to it in every app.
- Not signed or notarized for distribution: build it yourself.
