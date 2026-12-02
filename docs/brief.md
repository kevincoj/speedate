# Speedate: brief

## What it is
A Mac menu bar tool that turns a date you see on screen into a calendar event in a few keystrokes. Press a hotkey, drag a box around text with a date in it (an email, a Canvas page, a flyer, a group chat), check what it found, hit Enter. A second hotkey opens a quick-add box for typing an event without opening the calendar. Built for me (a student) first: fast, keyboard-only, not flashy, works without AI.

## How it's used
**Capture:** I see "PS6 due Thu Dec 4, 11:59pm" in Canvas → press the capture hotkey → drag a box around it → a small popup appears with the title, date and time filled in → Enter → popup closes instantly, a small "Added ✓ · Undo" notification confirms it's in Google Calendar.

**Several dates at once:** I drag over a schedule or an announcement with multiple dates → the popup shows a checklist, one row per event, future dates pre-checked, past ones unchecked → arrow keys and Space to adjust → Enter adds the checked ones, ⌘Enter adds all.

**Quick-add:** press the quick-add hotkey → type `math 33a office hours thurs 3-4pm ms 6229` → Enter → it's in the calendar.

Best case is hotkey, drag, Enter. Nothing in that path should ever make me wait.

## v1
**Must do:**
- **Capture hotkey:** drag a box around part of the screen, read the text on-device, find every date in it, and group each date with the details around it.
- **Confirmation popup:** one event shows as editable fields, several show as a checklist. Fields it's sure of are filled in, guesses are filled in and pre-selected (typing replaces them), unknowns are left empty. Only the date is required. Fully keyboard-driven.
- **Quick-add hotkey:** a Spotlight-style text box that uses the same parsing and the same popup.
- **Deadlines vs. events:** "due / deadline / submit by / by 11:59pm" becomes a deadline entry instead of a 1-hour meeting.
- **Google Calendar (main) and Apple Calendar:** pick one in Settings, and pick which calendar events go to.

**Later:**
- "Scan whole window" hotkey (no dragging)
- Undo button on the confirmation notification (if it doesn't make v1)
- Recurring events ("every Tue/Thu 2–3:15")
- Syllabus PDF import: drop a PDF on the menu bar icon, get every date as one checklist
- Conflict warning ("you already have Math 61 then")
- Default reminders by type (e.g. 1 day before deadlines)
- Smart defaults by keyword ("math" → Classes calendar)
- Rebindable hotkeys
- Optional on-device AI fallback (Apple's Foundation Models) only for cleaning up titles when the rules aren't confident. It must never delay the popup.
- Sharing with friends: Google app verification, a signed/notarized download

**Not doing:**
- Cloud AI or any paid API in the main path
- A full calendar app (viewing or editing my schedule)
- Windows, iPhone, or a browser extension
- Outlook or other calendar providers
- Accounts or servers of its own

## How it's built (plain terms)
A small native Mac app (Swift) that lives in the menu bar and is always running, so the popup appears instantly. It reads text from the screen with Apple's built-in text recognition (the same engine as Live Text) and finds dates with Apple's built-in date detector, all on my Mac with no AI and no internet needed. It saves events to Google Calendar by signing in with Google once, or to Apple Calendar with one permission prompt. Why: a native app is the only option that works across every app on screen, opens instantly from a hotkey, and gets Apple's text recognition and date detection for free. A script or browser extension can't do all three.

Builder's detail lives in `docs/spec.md`.

## Standing rules (every change must respect these)
- **Speed first.** The popup appears within ~300ms of finishing the drag or pressing the hotkey. Saving happens in the background after the popup closes. Nothing in the main path waits on the network or on AI.
- **Nothing is added without my confirmation** (Enter or a checkbox).
- **On-device only.** Screen text never leaves my Mac. The only thing sent anywhere is the final event, to the calendar I chose.
- **Keyboard-complete.** Everything in the popup can be done without the mouse.
- **Never lose information.** An event's notes hold the full captured text, even when the title guess is wrong (one event, emails, chats, paragraphs). Only a real list (repeated title + date items, or lines that each have their own date) is trimmed: each item's notes hold the list's heading or the email subject (if any), then its own lines, then the "Captured with Speedate on …" line. (Owner, 2026-12-01.)
- **Failures are visible.** If a save fails, I'm told and can retry. Nothing fails silently.
- **Google sign-in is stored only in the macOS Keychain.**
- The checks (including the extraction test set) must pass before anything is called done.

## How to run it
Open `Speedate.xcodeproj` in Xcode and press ⌘R (signed with the Personal Team). Or ask Claude to rebuild and restart it. A calendar icon appears in the menu bar (no Dock icon). Press ⌃⌥⌘A for quick-add. The first save asks for Calendar access; approve it. Later milestones add Screen Recording (capture) and Google sign-in.

## Milestones
1. **Quick-add works.** Menu bar app plus quick-add hotkey. Type an event, see the parsed fields in the popup, Enter saves to Apple Calendar. (Apple first because it needs no sign-in setup.) (done 2026-11-30: owner re-test passed; independent review passed)
2. **Google Calendar.** (done 2026-12-01: owner tested sign-in, Google save, Undo, offline → quit → reopen → sent automatically, and the "In production" switch; final review's fixes made) Sign in with Google, choose a calendar, quick-add saves to Google Calendar in the background with an "Added ✓" notification and retry on failure. Settings lets me choose Apple or Google.
3. **Screen capture.** ✅ Done 2026-12-01 (owner's go-ahead; both steps built and tried. The last changes, Tab between rows/boxes, footer keys and ⇧⌘E with a waiting list, pass the automatic checks and are still to try by hand) Capture hotkey → drag → text read on-device → dates found → single-event popup or checklist → save. Includes the extraction rules in the spec.
4. **Make it reliable.** (started 2026-12-01: first real course-page screenshot fixed and added as a private test) Run the extraction test set (real screenshots: Canvas, syllabus table, flyer, prose paragraph, email with header dates, group chat), tune the rules, confirm the ~300ms target with timing logs, then polish.
5. **Slash commands in quick-add** (planned 2026-12-01, not started; details to be planned when we start). Typing "/" in quick-add shows a command menu. "/move <search>" and "/delete <search>" (aliases /mv, /reschedule; /del, /rm, /cancel) search upcoming events (next ~60 days); ↑/↓ + Enter picks one. Move takes a new time typed like quick-add and keeps the duration. Delete asks for a one-key confirmation. Both end with a bubble with Undo. Guests are never notified; if the event has guests, Speedate warns first. Permissions to note:
   - Apple Calendar: Speedate already asks for full calendar access (needed to read and change events, not just add them). The permission text ("adds the events you confirm…") would need to also say it can find, move and delete events you pick.
   - Google: the current access ("events on calendars you own") already allows reading, changing and deleting those events; for events someone else organized (invitations), a change or delete only affects your own copy, so Speedate should say so or skip them. No new Google permission is expected. Guests not notified = Google's "send updates: none".
   - Privacy policy: must be updated before shipping, since Speedate would then read your upcoming events' titles and times (Apple: on this Mac; Google: fetched from your calendar) to search them.

## Decisions (and why)
- Day-month dates (owner, 2026-12-01, from a class schedule table): "12-Nov", "12 Nov", "Nov-12", "12-Nov-2026" and "Thu 12-Nov" are dates. With a weekday and a date, the date wins; a matching weekday confirms it, a mismatch makes it a guess. With no year, the weekday can pull a date back to a year where it already happened ("Wed 12-Nov" → Nov 12 2025 on last year's schedule; "Thu 12-Feb" → this past February), but never moves an upcoming date ("Saturday, Dec 6" stays Sun Dec 6, a guess). Past dates are still flagged as guesses, as before. "No class" keeps its "No". The owner's real schedule screenshot is still to be added as a private test (only a stand-in of the 4 rows is tested so far).
- Notes and vague titles (owner, 2026-12-01): notes are trimmed only for real lists (see the standing rule). A list's dated lines read like items, not sentences: a dated line ending in "." "?" or "!" (an email paragraph, a chat message) means it isn't a list, so it keeps the full text. A list item's notes start with a big heading, else the email's Subject, else a heading-like line just above the list (never a greeting like "Hi all,"). A vague title ("The first", "That one", "It is …", "This ends …") falls back to the nearest heading above or the nearest email Subject, with "Re:"/"Fwd:" removed; "It's Leo's piano recital" keeps its own title.
- Capture lists and labels (owner, 2026-12-01, from a real course page): in captured screen text a lone "a"/"p" after a number is am/pm only with time context (after at/@/by/from, in a range like "10a-11a", or right next to a date or day word); typed text (quick-add, row edits) reads "dinner 7p" as 7 PM (owner refinement, same day). Both: never right after a code word in capitals (DIS/LEC/SEM/SEC/LAB: "LAB 2A" is a code, "lab 2p tmr" is 2 PM), so "DIS 1A", "M73A", "LEC 1" stay codes; "11:30p" (with minutes) and capitals with context ("PARTY FRI 9P") are still times. A clearly bigger heading still wins over the line above "When:". Field labels ("Due Date:", "Date:", "Due:", "When:", "Time:", "Deadline:") are never titles: the title is the nearest non-label line above, and "Due"/"Deadline" make it a deadline; "Location:"/"Where:" fill the place. A repeating title + date pattern (dated lines evenly spaced and starting alike) is a list with one event per item. Titles drop a trailing status like "(Open)"/"(Closed)" and a leading term code like "26F"; course codes keep their case ("Ocean Sci M73A DIS 1A").
- Native Swift app instead of the kit's default single page/script: needs global hotkeys, screen capture and on-device text recognition across all apps. (2026-11-30)
- No AI in v1: rules plus Apple's built-in date detection are fast, free and private. The confirmation popup covers the gaps. (2026-11-30)
- Dates are now worked out by Speedate's own rules, with Apple's date detector only as a backup for unusual fixed-date formats. Why: the detector can't be told what "now" is, so results drifted day to day and couldn't be tested against a fixed table. Same speed and privacy. (2026-11-30)
- Date rules decided by the owner: a day already past is kept but flagged; "tonight" after 7 PM = next full hour; "next friday" = Friday of next week (guess); bare hour after a day: 1–7 PM, 8–11 AM, 12 noon (guess); past date within 3 months stays this year (guess), older → next year; "mwf" → next matching day (guess); end before start → overnight only PM→AM, otherwise 1 hour (guess); same day named twice → the mention with the time sets the date, the other stays in the title; "this fri" is sure. (2026-11-30)
- Bare hours read context words (lists in one place, `TimeContext.swift`): evening words → 5–12 PM (12 = midnight); morning words → 5–11 AM; lunch → 11 AM, 12 noon, 1–2 PM; otherwise 1–7 PM / 8–11 AM. Always a guess. Short and any-case am/pm (11p, 9a, 10A, 9 P.M.) accepted; a lone a/p only when attached or last. Explicit am/pm is always sure and beats context; a time with no date goes to its next occurrence. (2026-11-30)
- A number or range before a day is an hour only with a context word ("standup 7 tmr" → 7 AM; "hw 3 tmr" stays a title). A bare range right after a day is a time ("wed 10-11" → 10–11 AM), before a day it needs a context word ("read ch 3-4 fri" stays a title). Ordinals are dates only after due/on/by/before/until/the, never before floor/draft/place/year/period/round/try/half/quarter/time/edition; the next time that day of the month comes around. (2026-11-30)
- Milestone 3 in two steps: (1) capture → the best event in the familiar popup, with "N more dates found"; (2) the checklist. Best event = the first upcoming one in reading order (top to bottom); a past one only if nothing is upcoming. Text but no date → popup with a guessed title and empty date; no text at all → "No text found" bubble. Checklist (step 2): upcoming ticked, past unticked; Enter adds ticked, ⌘Enter adds all including past. (2026-12-01)
- Capture uses macOS's own drag-to-select into a private temporary file that's deleted right after reading; the clipboard is never touched. Text is read with Apple's on-device recognition in "accurate" mode: "fast" misread words on the stand-ins (e.g. "Paty"); accurate reads in ~90 ms (slowest ~230 ms). Reader and word rules are loaded at launch so the first capture is quick (~130 ms from drag release to popup, not counting macOS's capture step). (2026-12-01)
- Capture checks: tests/capture-cases.txt (committed stand-ins and expected results, also drawn as images and read with real recognition); the owner's real screenshots go in tests/private-fixtures/ (git-ignored, never in history) with a .txt of what's expected, and run automatically when present. (2026-12-01)
- "tmr"/"tomorrow" between 12:00 and 4:00 AM means later today, as a guess (you haven't slept yet). After 4 AM it's the next day, sure. (2026-12-01)
- Screenshots (milestone 3): relative dates are read relative to when the text was written (chat/email/post timestamp in the capture), not when it was captured; with no timestamp, use now and mark relative dates as guesses. Details and test cases in the spec. (2026-12-01)
- Bubble layout: Undo on the title's line at the right, centered on the title; several failure actions on a second line under the text; tight padding. Measured by the app self-check. (2026-12-01)
- Google consent screen is "In production" (unverified) so sign-in doesn't expire weekly. Branding links point to a public site: home https://kevincoj.github.io/speedate-site/ and privacy policy …/privacy.html (public repo kevincoj/speedate-site, source in the git-ignored `site/` folder; commits use the GitHub no-reply email). Contact is GitHub issues; no name or email on the pages. Undo: "Back to testing" in Google Auth Platform → Audience; delete the repo to take the pages down. (2026-12-01)
- Milestone 2 choices: saved/failed shown in a small bubble under the menu bar icon (not macOS notifications); Undo in the "Added ✓" bubble; Google is the default after sign-in, Apple Calendar stays an option; Settings window from the menu (⌘,). Google permissions: only "see your calendar list" + "create/change/delete events on calendars you own". Sign-in token in the Keychain only. (2026-11-30)
- Unsent events (offline, signed out) are kept on disk, survive quitting, and retry automatically; covered by a check. (2026-11-30)
- Google client ID/secret live only in `Speedate/GoogleOAuth.plist` (git-ignored); `scripts/check-secrets.sh` runs before every push and blocks it if credentials are tracked or in history. (2026-11-30)
- Quick-add default is ⇧⌘D (⌃⌥⌘A was awkward). Both shortcuts can be re-recorded in Settings › Shortcuts; problems (taken, clash with a macOS or Speedate shortcut, no ⌘/⌃/⌥) are shown right there. The capture shortcut has its own recorder now and turns on in milestone 3. (2026-11-30)
- Settings opens at a fixed size that fits all its controls; checked by the app self-check in `scripts/check.sh`. (2026-11-30)
- Mass testing: a phrase table (`tests/parser-cases.txt`) with a fixed "now" (Mon Nov 30 2026, 9 PM); `scripts/check.sh` runs everything and prints expected vs. got. Every reported bug is added there first. (2026-11-30)
- A place written after the time without "at" counts only if it ends in a place word (Hall, Ballroom…) or is "building room" ("ms 6229"); text starting with with/for/about/to/re stays in the title. "building + short room" without a place word is shown as a guess. (2026-11-30)
- Google Calendar is the main backend, with Apple Calendar supported, behind one shared calendar interface. (2026-11-30)
- Fill confident fields, pre-select guesses, leave unknowns blank, so a correct guess costs nothing and a wrong one is fixed by typing. (2026-11-30)
- Milestone 1 saves to the Google calendar "Speedate" through the Mac Calendar app (Google account added there). Direct Google sign-in stays in milestone 2. (2026-11-30)
- Xcode project with automatic signing under the Personal Team and a fixed app ID, so macOS remembers permissions across rebuilds. (2026-11-30)
- Quick-add shows the parsed fields live as you type; one Enter saves. Guesses are shown in italics. (2026-11-30)
- After a successful save, the menu bar icon briefly shows a check mark (the full "Added ✓" notification is milestone 2). A failed save shows a message with Retry / Edit / Discard. (2026-11-30)
- Capture "No text found" on clear text (owner's Math 61 syllabus, 2026-12-01): the picture file was deleted before macOS had actually read its pixels, so the reader saw a blank image. Now the picture is fully loaded into memory first; the stand-in checks and the app self-check go through the same file → load → delete → read steps, so this can't come back unnoticed. (2026-12-01)
- Capture: a block where every line has its own day, and every line (or none) has a time, is a list: one event per line, each with its own title; a big title above it applies to every line. Otherwise dates join across lines (flyer date above "7–10 PM", wrapped paragraphs). (2026-12-01)
- Capture: when one sentence names several dates, each event takes its title and place only from its own part of the sentence, split at the first "and", ";" or "," between one date and the next (commas inside a date don't count). Dates joined only by "," / "and" / "or" ("Mon, Wed and Fri 3pm", "Dec 4 and Dec 5") are a list and share the title and place. (2026-12-01)
- Capture titles drop leading connectors (then, also, and, plus, next) and trailing linking verbs (is, are, will be); "both in …", "all in …", "each in …" gives every event in that sentence the place. (2026-12-01)
- Checklist (step 2): a capture with 2+ events opens a checklist. Upcoming ticked, past unticked ("past"), already-added unticked ("already added"). ↑/↓ · Space ticks · Enter adds ticked · ⌘Enter adds all (not already-added ones unless ticked) · ⌘E opens the row in the familiar popup and back · Esc cancels. Typing a letter edits that row's title (the letter replaces it; Space types a space; Enter/Tab finish without adding; Esc undoes); double-click a title to edit it in place. One calendar for the list (the Settings one). (2026-12-01) (Superseded 2026-12-01: typing now opens a box read like quick-add; see below.)
- Checklist saving: one bubble for the batch ("Added 3 events", or "Added 2 of 3 · 1 waiting" with the reason); Undo removes only the events that were added. Waiting ones send on their own later, as before. (2026-12-01)
- Already added = same title (ignoring case and spaces), same start, same calendar, in Speedate's own record (or still waiting to be sent). The record keeps only scrambled fingerprints, on the Mac (Application Support/Speedate/added.json); Undo removes them. The calendar itself isn't read. (2026-12-01)
- Checklist keys (owner, 2026-12-01): Tab / ⇧Tab move between rows like ↓ / ↑; in a row's box, Tab saves and opens the next row's box (empty, so a date alone changes only the date), ⇧Tab the previous one; at the ends it saves and closes the box. Enter saves and stays. The footer lists the keys on its own line. ⇧⌘E while a list with changes is open brings it back with "⇧⌘E again for a new capture"; a second ⇧⌘E discards it and captures. The same when a row is open in the full popup (⌘E) and the list or that row has changes (2026-12-02): the row goes back to the list with what was typed in the popup (as if Enter; as if Esc when it has no usable date), then the list comes back. With no changes anywhere, both close and the capture starts.
- Checklist editing (owner's choices, 2026-12-01): typing on a row is read like quick-add and changes only what it names; a day alone keeps the time, a time alone keeps the day, the length is kept; "fri"/"tomorrow" count from today, not from a date in the picture; ⌘A doesn't tick already-added rows (like ⌘Enter); ticks alone don't count as changes for the Esc warning, edits made in the full popup (⌘E) do. With changes, clicking away keeps the list open (also after clicking away from the ⌘E popup); without, it closes.
- Speed checks use the middle of 5 runs after the launch warm-up, not a single run: one slow first read shouldn't fail the checks at random. Every run is printed, so slow ones stay visible. (Owner's call, 2026-12-01)
- Capture shortcut is ⇧⌘E (owner's choice: quicker than ⌃⌥⌘E), next to quick-add's ⇧⌘D. Like ⇧⌘D, it takes ⇧⌘E over inside other apps. (2026-12-01)
- Capture: a run of 2+ lines that each have their own date is a list even inside a bigger block (a heading above, a paragraph below), so a wider capture gives the same events as a tight one. (2026-12-01)
- Capture debug mode: opening Speedate with `--debug-capture <folder>` keeps the last captured picture there (only that one, private to you). Off on a normal launch. Each capture logs permission, picture size (pixels and points) and where the drag ended. (2026-12-01)
- Positioning: free, on-device, student-focused, keyboard-first Mac tool. iPhone/Android/Gmail already have AI "add to calendar" features; the Mac is where built-in options are weakest. Live Text was tried and didn't work well for this. (2026-11-30)

- Bubble keys (owner, 2026-12-02): while a bubble shows, ⌘Z = Undo on "Added ✓" (only a bubble that fades by itself, so ⌘Z is never held for long; review finding 2026-12-02), ⌘R = Retry and ⌘E = Edit on a failed one, for its first 10 seconds (owner, 2026-12-02; then click only, and the key labels go); the keys are written on its buttons. They're active only while the bubble is visible, and pause while a Speedate window (popup, list, Settings) is in front so its own ⌘E / ⌘Z keep working.

- Typing on a row (owner, 2026-12-02): a last word that's only the start of a date/time word ("f", "th", "tomo", "M") waits instead of flashing in as the title; it's read when it becomes a whole word, after a 150 ms pause, or on Enter/Tab/arrows. Other words and numbers show at once.

- First-read speed (2026-12-02): macOS lets the text reader cool down within seconds, so a warm-up at launch alone only helps a capture made right away. Speedate now also warms the reader the moment ⇧⌘E is pressed, while you drag. A capture-sized launch picture and keeping one reader object made no difference, and a constant background keep-alive would cost battery all day, so neither was kept. Measured on the 3 real screenshots after 20 s idle (first read, 3 fresh runs each, scripts/first-read.sh): exam times 358–501 → 133–236 ms, class schedule 288–401 → 109–205 ms, course page 708–763 → ~465 ms (one 1255 ms outlier; rerun alone, evidence/first-read-canvas-rerun.txt, because the first run overlapped an app build: 681–819 → 464–591 ms).

- Slow reads (owner, 2026-12-02): if the text isn't read within 250 ms of the drag ending, the popup appears at once saying "Reading…" (nothing to edit yet) and fills in when done; a list or "No text found" replaces it instead. Esc or a click elsewhere while it reads cancels, and nothing appears afterwards.
- Commit email (owner, 2026-12-02): this repo commits with the GitHub no-reply address (set for this project only). The whole history was rewritten to it; force-pushed with the owner's OK; the old history is kept locally in the branch backup/before-email-rewrite until the owner says to delete it.

- Table rows (2026-12-02, found while preparing the demo): a row that names itself in its first cell, with only the date, time and place in the other cells ("Midterm 1 | Fri Oct 23 | 11:00–11:50 AM | Pine Hall 120"), takes that cell as its title, even under a bigger heading ("Exams and deadlines"), which stays context. A table with another text column ("Week 9 | Tue Nov 24 | Midterm 2 | MS 6229") keeps the usual rules.

- Recently added (2026-12-02): the menu lists the last 5 events Speedate saved, newest first; click opens the event (Google: its page in the browser; Apple: Calendar). Kept in memory only, so it starts empty after a restart: the on-disk "already added" history holds only scrambled fingerprints, so nothing new is stored and the privacy policy stays as is. Calendar names show only when the listed events are in more than one calendar. Undo removes an event; events still waiting aren't listed.
- README demo (2026-12-02): recorded by the app itself (`scripts/record-demo.sh`, hidden `--demo` flag) with real parsing and saving and "now" fixed at Tue Oct 6 2026, 6 PM. It draws its own 800×500 stage (shown 1.6× bigger, so text reads at half size), records at 2× and shrinks to 1280×800. It saves to a throwaway "Speedate Demo" calendar (On My Mac if there is one; this Mac has none, so iCloud, with the owner's OK) and deletes it afterwards; a calendar by that name with other events is never touched. Each scene is checked, and the run fails rather than hiding a difference.

## Known limits
- Capture: a paragraph with "Mon/Wed/Fri" ("Lectures meet Mon/Wed/Fri") is read as dates, so dragging over a whole syllabus page (not just its table) adds stray events.
- "Reading…": after Esc on it, ⇧⌘E does nothing until the cancelled read has finished (usually well under a second). ⇧⌘D while it reads switches to quick-add and the capture is dropped. Whether keys typed while it says "Reading…" are ignored, and the real Esc key, are checked by hand only (the self-check closes it directly).
- Speed: a large, dense capture (a whole course page) still takes ~465 ms on the first read after a pause, and ~285 ms even when warm: over the 300 ms target. A very quick drag (under ~0.3 s) gives the warm-up less time. Smaller captures are ~110–240 ms.
- Checklist: a title starting with the start of a date word ("M…", "Th…") shows its first letters ~150 ms late while you type.
- Bubble keys: a bubble that stays on screen (any "Couldn't add…", "needs sign-in", "Couldn't keep", or a partly-failed list like "Added 2 of 3 · 1 waiting") holds ⌘R and/or ⌘E in every app for its first 10 seconds (e.g. ⌘R won't reload a browser page then); after that its keys are released and only clicks work. ⌘Z is only ever held by "Added ✓", for its 4 seconds. While Speedate's own popup, list or Settings is in front, the bubble's keys pause.
- Capture: which lines count as "when it was written" is a set of rules (Today/Yesterday + time, a weekday with an exact-minute time like "Mon 3:12 PM", a past date alone on a line, "Sent:", "Posted …"). A chat time on a round quarter hour ("Mon 3:00 PM") is read as an event, not a timestamp. To tune in milestone 4 with real screenshots.
- Capture: "largest line = title" uses text width per character; an all-caps line can look bigger than it is. A "Due Date:"-style line takes its title from the line above only when they're close together; with a big gap between them (their own paragraphs), the title isn't picked up. The full text is still in notes.
- Capture: on screen, a lone a/p with no time context isn't a time ("review 7p" in a capture has no time; "7pm", "at 7p" or "FRI 9P" do). Typed, it is.
- Capture: "Date:" followed by a date that's still ahead is read as an event's field; a past one is still an email's sent date.
- Capture: the fast text reader (comparison only, not used by the app) misreads the new course-list stand-ins; the accurate reader the app uses reads them all.
- Checklist: the batch bubble appears once every event has had its first try, so a long list to Google can take a few seconds to report. Clicking into another app while a row is open with ⌘E closes the list too (like clicking away from the list), unless the list has changes.
- Checklist: the "already added" fingerprints aren't salted: nobody can read titles from them, but someone with the file could confirm a guessed title and time.
- Checklist: Without "in"/"at", a phrase is a place when it's a place name (up to 3 words ending in Hall, Center, Library, Ballroom, Building…, or a place word with a 3–4 digit room: "Boelter Lab 2444") or a building code with a 4-digit room ("ms 6229"). "Royce 190", "physics lab", "Lab 6", "study room" and course codes ("CS 161") are titles; type "in Royce 190".
- Checklist: study hall / town hall read as places. A phrase whose words besides the date end in a strong place word (Hall, Center, Gym…) is read as a place, so "study hall 3pm" or "town hall thu 6pm" on a row sets the place and keeps the old title (Esc undoes; "in"-less place names were the owner's choice).
- Checklist: a second ⇧⌘E discards the waiting list before the drag, so cancelling that drag doesn't bring it back.
- Checklist: the real ⇧⌘E hotkey and the real switch to another app can't be scripted; the self-check calls the same code directly.
- Checklist: arrow keys, Esc and Enter typed while editing are checked by unit tests and the self-check through the same code path; the real typing in the title box needs a hand try.
- Capture: in "quiz friday … nvm quiz is thursday" the best event is Friday (first upcoming in reading order), even though the later message corrects it; Thursday is one of the "more dates found".
- A single captured event's notes hold everything that was captured (all paragraphs, email headers, timestamps); typing in the popup's top box never replaces them. In a list, each item's notes hold the list's heading (or email subject) and its own lines: other text around the list (a paragraph below it, a table above its heading) isn't in any item's notes.
- The spec's BBQ example says "Saturday, Dec 6", but Dec 6, 2026 is a Sunday: Speedate keeps Dec 6 and marks it a guess.
- Other calendar apps show a new event only after they sync with Google (Apple Calendar on a timer; set Refresh Calendars to every minute or Push). Speedate's save itself is immediate.
- If the network looks connected but isn't (e.g. hotel Wi-Fi before logging in), the first "Couldn't add" can still take ~15 s and say "Google didn't answer in time". Truly offline is reported at once.
- Small review findings not fixed (owner to decide): no bubble when an expired sign-in is found during an automatic retry (menu still shows it); Google's rate-limit 403 waits for you instead of retrying; a token error other than "expired" retries silently; Apple Undo says "Removed" even if the event was already gone; a new bubble replaces an open failure bubble (the event stays in the menu's waiting count).
- Google sign-in setup: after sign-in works in "Testing", the consent screen is switched to "In production" without Google's verification, so sign-ins stop expiring weekly. Trade-offs: Google shows an "unverified app" warning on the sign-in screen (click Advanced › Go to Speedate), and an unverified app is capped at 100 users. Fine for personal use; sharing widely needs Google's verification.
- Still open in the table: "meeting tmr 3 a lot of people" (the lone-"a" guard blocks the 3 PM guess → all-day) and "show and tell tmr 9" ("show" is an evening word → 9 PM).
- "show" counts as an evening word, so "show and tell tmr 9" → 9 PM.
- ⇧⌘D is a global shortcut, so it takes over ⇧⌘D inside other apps (e.g. Finder's "Desktop", Safari's "Add to Reading List"). Change it in Settings if that gets in the way.
- Whether Settings gets keyboard focus can't be checked automatically (macOS only grants focus after a real click); the self-check reports it as "by hand".
- After a "no Calendar access" error, choosing Open Settings drops that event; it has to be typed again.
- "tn" means tonight only when nothing else in the text names a day.
- A bare number after a day is read as an hour ("quiz tmr 2" → 2 PM, as a guess). Accepted trade-off; documented in the table.
- "mwf"/"tth" picks only the next matching day (repeating events are later).
- Quick-add: a weekday written as a single letter ("M 3-4pm") isn't understood.
- Quick-add: "Saturday, Dec 6" when Dec 6 is a Sunday keeps Dec 6 and shows the date as a guess (italic) to check.
- Rooms: a building with a 3-digit room is only recognized after "in"/"at" ("in Royce 190"), so course codes like "CS 161" aren't taken for places.
- Google sign-in is "In production" but unverified: other people would see an "unverified app" warning, and at most 100 people can ever sign in. Sharing widely needs Google's verification review.
- Title guesses from plain paragraphs will sometimes be awkward. The popup is the fix.
- Ambiguous text (a bare "4" in a table, "tomorrow" in an old message) may be misread.
- Dates with no year assume the next time that date comes around, unless it passed within the last 3 months (then it stays this year, flagged as a guess).

## Where we left off
2026-12-02 (session 4):
- Milestone 4 continues. New: "Recently added" in the menu (last 5 saves, click to open). The README demo can be re-recorded with one command (`scripts/record-demo.sh`, ~25 s, hands off): scene 1 syllabus → checklist → "Added 4 events" → the real menu; scene 2 quick-add "dinner with sam tmr 7". Output in demo/ (git-ignored): 18.8 s MP4 1.8 MB, GIF 3.8 MB.
- Waiting on the owner: approve the stills, then the GIF goes into the README (placeholder still there) and README gets a line about Recently added. Also to try by hand: clicking a recent Apple and a Google event opens it (Calendar's link format is undocumented).
- Known: the small grey key hints under the checklist and quick-add popup can't be read at half size (they're the app's real size).
- Earlier today: class-schedule fixture, bubble keys, reader warm-up, README, history check, "Reading…" popup, no-reply email and history rewrite (pushed).
- Next: more real wide screenshots into tests/private-fixtures; whether large captures over 300 ms need work.
- Open/fragile: titles ending in Hall/Center/Gym typed on a row are read as places; click-away and ⇧⌘E behaviour only checked by imitation; "Mon/Wed/Fri" in a paragraph read as dates.
