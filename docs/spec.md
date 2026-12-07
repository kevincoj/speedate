# Speedate: detailed spec (for the builder)

The product brief is `docs/brief.md`. This file holds the builder-level detail.

## Hotkeys (defaults; both can be changed in Settings › Shortcuts)
| Action | Default |
|---|---|
| Capture region | ⇧⌘E (changeable in Settings) |
| Quick-add | ⇧⌘D (was ⌃⌥⌘A until 2026-11-30) |

A shortcut is refused, with the reason shown next to its recorder, when it has no ⌘/⌃/⌥, matches Speedate's other shortcut, is an enabled macOS shortcut, or can't be registered (taken by another app).

## Capture
- v1: launch the system's interactive region capture (`screencapture -i -c` or equivalent) and read the image from the clipboard, or use ScreenCaptureKit if that's cleaner. Don't hand-build a selection overlay in v1.
- Needs Screen Recording permission. Handle the first-run prompt and the "permission denied" case clearly.
- Esc during selection cancels with no popup.

## Extraction pipeline (no AI)
1. **OCR with layout:** Vision text recognition. Keep each line's text and bounding box. Pre-warm the request at launch. Compare fast vs. accurate recognition on the test set and pick the fastest one that's accurate enough.
   - Accurate reading retries captures whose median equivalent text height (twice the width per character) is under 16 px at 3× with high-quality scaling, uses that reading for day-cell repair, then returns positions in the original image's pixels; normal-size captures keep one read.
2. **Group into blocks:** consecutive lines with small vertical gaps form one block, and a large gap starts a new one. Table rows, paragraphs and flyer sections each become their own block. Every date belongs to its block.
   - A table cell wrapped across two lines stays with the vertically centred cells beside it, keeping both location lines, the row's days and time, and its title together without extra events.
3. **Find dates** (also day-month forms "29-Oct", "Nov-12", "29-Oct-2026", "Thu 29-Oct"; the date wins over a weekday, a mismatch is a guess): `NSDataDetector` (date type) over each block, keeping text ranges.
   - **Merge fragments:** a date-only match and a time-only match in the same block become one event ("Saturday, Dec 6" + "from 12–3pm").
   - **Reference date ("written at"):** relative words (*today, tomorrow, tmr, Friday, this weekend, in 2 days, next week*) and year-less dates are read relative to **when the text was written**, not when it's captured.
     - Look for a sent/posted timestamp in the capture: chat day separators or message times ("Yesterday 9:41 PM", "Today", "Mon 3:12 PM", "Nov 28"), email header lines (`Sent:`, `Date:`), and *posted, sent, updated, published, edited* followed by a date.
     - Resolve that timestamp itself against now ("Yesterday 9:41 PM" → the day before the capture, 9:41 PM; "Nov 28" with no year → the most recent Nov 28 not in the future), then pass it to the parser as its `now` (the parser already takes `now` as an input).
     - If the capture has several, use the nearest one above the event's block (the message the date is in), else the latest one.
     - The timestamp is a reference, never an event: it's not offered as a date of its own.
     - The after-midnight "tmr" rule (12:00–4:00 AM means later today) applies to the written-at time.
     - **No timestamp found:** small captures count from now as guesses; on 4+ row lists, waiting relative dates share “Relative dates count from:”, suggesting today (⏎ accepts; ⇧Tab/click changes it); typed yearless dates and weekdays use their most recent occurrence through today, and written years are kept; its answer dates all those rows, independently of the week answer, while bare weekdays still need a typed date. Absolute dates with a year stay sure.
     - Show which reference was used, so a wrong one is noticed: e.g. a small "read as of Sat Nov 28, 9:41 PM" line in the popup.
   - **Drop other distractors:** ©, *since*, *last modified*; bare years.
   - **No year:** the next occurrence relative to the reference date.
   - **Past dates:** keep them, but unchecked.
4. **Deadline vs. event:** deadline if the block has *due, deadline, submit by, turn in, closes, no later than, by <time>*. Deadline entry = titled with the item, at the deadline time, short duration (guess: 15 min, ending at the deadline). Otherwise a normal event, 1 hour by default when there's no end time; an all-day event when there's no time at all.
5. **Title (try in order):**
   - the largest line in the block (by bounding-box height), if clearly larger than the rest;
   - phrase patterns: "hosting a ___", "join us for ___", "___ will take place", "___ is due", "deadline for ___", "___ on <date>";
   - a noun phrase containing an event word (bbq, meeting, exam, midterm, final, quiz, workshop, party, social, office hours, lecture, discussion, lab, interview, game, concert), via Apple's NaturalLanguage framework;
   - fallback: the block's first sentence, trimmed to about 40 characters.
   - Mark the title as **confident** only for the largest-line or deadline-pattern cases, and as a **guess** otherwise.
6. **Location:** `NSDataDetector` addresses; patterns like "at/in ___ (Hall|Room|Park|Center|Building|Library|Lab)", "@ ___", room codes ("MS 4120", "Boelter 3400"); NaturalLanguage place names. Leave it empty if there's nothing.
6b. **Lists and field labels:** a repeating item pattern (title line + dated line, optionally a "Location:" line; dated lines evenly spaced and starting with the same word) gives one event per item, even when every item has the same date and time. A line starting "Due Date:", "Date:", "Due:", "When:", "Time:" or "Deadline:" holds the date ("Due"/"Deadline" make it a deadline) and takes its title from the nearest non-label line above; "Location:"/"Where:"/"Place:" give the place. Titles drop a trailing "(Open)"/"(Closed)"-style status and a leading term code ("26F"). On screen, a lone "a"/"p" ("1A", "9p") is am/pm only after at/@/by/from, in a range, or next to a date or day word (`DateFinder(screenText: true)`); typed text reads "7p" as 7 PM. Never right after DIS/LEC/SEM/SEC/LAB in capitals ("lab 2p" is a time). A clearly larger heading beats the line above a label. A table row whose first cell is a name and whose other cells are only date, time and place takes its first cell as the title (the heading above stays context).
7. **Notes:** everything captured, except for list items (repeated title + date items, or 2+ lines that each have their own date, in a capture with several events): the list's heading or the email's Subject, then the item's own lines. Always plus the source line ("Captured with Speedate on <date/time>"). A list's dated lines must not end like sentences (. ? !). Heading order: big heading, Subject, heading-like line above (not a greeting). A vague title ("The first", "That one", "It is …", "This ends …") falls back to the nearest heading above or the nearest Subject, minus "Re:"/"Fwd:".

## Quick-add parsing
The same pipeline, minus OCR and blocks. The typed text is one block. The date phrase is removed from the title, location patterns are extracted, and what's left is the title.
Bare mixed ranges such as “9–18” (start 1–12, end 13–23, no minutes or AM/PM) keep their written hours and mark AM/PM guessed; explicit “9am–6pm” stays sure.

## Popup
- Field states: **confident** = normal text, **guess** = filled and pre-selected, **unknown** = empty with a placeholder. The cursor starts in the first guess or empty field.
- Single event fields: Title · Date · Start–End (or All-day / Deadline toggle) · Location · Calendar.
- Checklist rows: checkbox · date/time · title (· place). Typing on a row opens a box under it, read like quick-add as you type (a last word that's only the start of a date word, like "f" for "fri", waits for the whole word or a 150 ms pause): a date, time or place alone changes just that (a day keeps the time, a time keeps the day, the length is kept); title words replace the title. Enter finishes and stays; Tab / ⇧Tab save and open the next / previous row's box (empty; at the ends they just close it); Esc undoes that edit. Outside a box, Tab / ⇧Tab move like ↓ / ↑. Footer: "type to edit · Tab next · Space tick · ⏎ add N · ⌘⏎ add all M · ⌘A tick all · ⌘E full edit · Esc cancel". ⇧⌘E while a list with changes is open brings it back ("⇧⌘E again for a new capture"); a second ⇧⌘E discards it and captures. Clicking the highlighted row's title opens the box with the title in it. ⌘E opens the row in the full popup. ⌘A ticks all (not already-added rows) or unticks all. With changes made, the first Esc says "Esc again to discard changes" (for 2 s), and clicking away keeps the list open.
- Keys: Enter = save · Tab/⇧Tab = move between fields · Esc = cancel · ↑/↓ = move between rows · Space = check/uncheck · ⌘Enter = add all.
- In capture checklists of 5 or more rows, Enter first visits each ticked row with a guess about AM/PM, the repeat end, or an all-day “before class” fallback. The footer starts “⚠ N to check · ⏎ check them”; on a guess, Enter checks the whole row and moves to the next, and typing a fix to its guessed part checks it too. While visiting: “⏎ looks right · type to fix · ⌘⏎ add now without checking · Esc cancel”. After “✓ Guesses checked · ⏎ add N”, Enter adds. Unticked and waiting rows are skipped; ⌘Enter adds immediately without checking. Checking alone isn't an edit. Small lists and quick-add keep their existing keys.
  - Review footers appear only if the list has had a review stop since opening and has at least one ticked, addable row; otherwise it uses the usual footer, never “add 0”.
- Appears near the selection or at screen center, above all windows, focused immediately. A capture whose read takes over 250 ms shows a small "Reading…" tag (spinner) where the drag ended, then the popup, list or bubble in its place; Esc or a click elsewhere while reading cancels.

## Saving
- One `CalendarProvider` interface (`addEvent`, `listCalendars`) with two implementations:
  - **Apple:** EventKit. Request access on first use.
  - **Google:** Google Calendar API, OAuth for desktop apps (browser sign-in with PKCE and a loopback redirect). Use the narrowest scopes that allow creating events and listing calendars (check current scope names). Store the refresh token in the Keychain.
- Save in the background after the popup closes. Show an "Added ✓" notification (with Undo if it's in scope), or "Couldn't add · Retry" on failure.

## Speed budget
- Target from drag release (or hotkey) to popup visible: ≤ 300ms for a typical region.
- Log timing per stage (capture, OCR, extraction, popup) in debug builds and report it in milestone 4.

## Extraction test set (milestone 3–4)
Keep 10–15 real screenshots in `tests/fixtures/` with the expected events written next to each one. At minimum: a Canvas assignment page, a syllabus schedule table, an event flyer, a prose paragraph (the BBQ example below), an email with header dates, a group chat message with "this Friday at 7", and a page with a "posted on" date.

Reference-date cases (each fixture states the capture time it's tested at):

| Screenshot | Captured | Expected |
|---|---|---|
| iMessage: separator "Yesterday 9:41 PM", message "dinner tmr at 7?" | Tue Dec 1, 10 AM | Dinner · **Tue Dec 1** 7 PM (tmr from Mon Nov 30) · date sure, 7 PM a guess (bare hour) |
| Group chat: "Sat Nov 28", message "study group this friday 4pm" | Tue Dec 1 | Study group · **Fri Dec 4** 4 PM · sure |
| Email: `Sent: Monday, November 23, 2026 3:02 PM`, body "the review session is tomorrow at 5 in MS 4120" | Tue Dec 1 | Review session · **Tue Nov 24** 5 PM · MS 4120 · past, so unchecked |
| Forum post: "Posted Nov 28", body "Office hours moved to next Tuesday 2–3pm" | Tue Dec 1 | Office hours · **Tue Dec 1** 2–3 PM ("next Tuesday" from Sat Nov 28) · guess (as "next" always is) |
| Chat: "Today 12:50 AM", message "lunch tmr?" | Tue Dec 1, 9 AM | Lunch · **Tue Dec 1** noon · guess (written after midnight) |
| Chat, two messages: "Mon 3:12 PM" "quiz friday" … "Today 9:00 AM" "nvm quiz is thursday" | Tue Dec 1 | Two candidates: Quiz Fri Dec 4 and Quiz Thu Dec 3, each from its own message's time |
| Screenshot with no timestamp: "party saturday 9pm" | Tue Dec 1 | Party · Sat Dec 5 9 PM · **guess** (no written-at time found) |
| No timestamp, absolute: "Final exam Dec 12, 2026 8am" | Tue Dec 1 | Final exam · Sat Dec 12 8 AM · sure |


> "We're hosting a BBQ for the Habitat charity! It will take place on Saturday, Dec 6 from 12–3pm. We're looking to have it at Sunset Park. Posted Nov 28."
>
> Expected: one event · **BBQ for the Habitat charity** · Sat Dec 6, 12:00–3:00pm · Sunset Park · not a deadline · "Posted Nov 28" ignored · full paragraph in notes.
