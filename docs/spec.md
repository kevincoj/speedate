# Speedate: detailed spec (for the builder)

The product brief is `docs/brief.md`. This file holds the builder-level detail.

## Hotkeys (defaults; both can be changed in Settings › Shortcuts)
| Action | Default |
|---|---|
| Capture region | ⌃⌥⌘E (recorder ready; switched on in milestone 3) |
| Quick-add | ⇧⌘D (was ⌃⌥⌘A until 2026-11-30) |

A shortcut is refused, with the reason shown next to its recorder, when it has no ⌘/⌃/⌥, matches Speedate's other shortcut, is an enabled macOS shortcut, or can't be registered (taken by another app).

## Capture
- v1: launch the system's interactive region capture (`screencapture -i -c` or equivalent) and read the image from the clipboard, or use ScreenCaptureKit if that's cleaner. Don't hand-build a selection overlay in v1.
- Needs Screen Recording permission. Handle the first-run prompt and the "permission denied" case clearly.
- Esc during selection cancels with no popup.

## Extraction pipeline (no AI)
1. **OCR with layout:** Vision text recognition. Keep each line's text and bounding box. Pre-warm the request at launch. Compare fast vs. accurate recognition on the test set and pick the fastest one that's accurate enough.
2. **Group into blocks:** consecutive lines with small vertical gaps form one block, and a large gap starts a new one. Table rows, paragraphs and flyer sections each become their own block. Every date belongs to its block.
3. **Find dates:** `NSDataDetector` (date type) over each block, keeping text ranges.
   - **Merge fragments:** a date-only match and a time-only match in the same block become one event ("Saturday, Dec 6" + "from 12–3pm").
   - **Drop distractors:** dates preceded by *posted, sent, updated, published, edited, ©, since, last modified*; email header lines (`Sent:`, `Date:`); bare years.
   - **No year:** assume the next occurrence relative to now.
   - **Past dates:** keep them, but unchecked.
4. **Deadline vs. event:** deadline if the block has *due, deadline, submit by, turn in, closes, no later than, by <time>*. Deadline entry = titled with the item, at the deadline time, short duration (guess: 15 min, ending at the deadline). Otherwise a normal event, 1 hour by default when there's no end time; an all-day event when there's no time at all.
5. **Title (try in order):**
   - the largest line in the block (by bounding-box height), if clearly larger than the rest;
   - phrase patterns: "hosting a ___", "join us for ___", "___ will take place", "___ is due", "deadline for ___", "___ on <date>";
   - a noun phrase containing an event word (bbq, meeting, exam, midterm, final, quiz, workshop, party, social, office hours, lecture, discussion, lab, interview, game, concert), via Apple's NaturalLanguage framework;
   - fallback: the block's first sentence, trimmed to about 40 characters.
   - Mark the title as **confident** only for the largest-line or deadline-pattern cases, and as a **guess** otherwise.
6. **Location:** `NSDataDetector` addresses; patterns like "at/in ___ (Hall|Room|Park|Center|Building|Library|Lab)", "@ ___", room codes ("MS 6229", "Boelter 3400"); NaturalLanguage place names. Leave it empty if there's nothing.
7. **Notes:** always the full block text, plus the source line ("Captured <date/time>").

## Quick-add parsing
The same pipeline, minus OCR and blocks. The typed text is one block. The date phrase is removed from the title, location patterns are extracted, and what's left is the title.

## Popup
- Field states: **confident** = normal text, **guess** = filled and pre-selected, **unknown** = empty with a placeholder. The cursor starts in the first guess or empty field.
- Single event fields: Title · Date · Start–End (or All-day / Deadline toggle) · Location · Calendar.
- Checklist rows: checkbox · date/time · editable title. Expanding a row shows its full fields.
- Keys: Enter = save · Tab/⇧Tab = move between fields · Esc = cancel · ↑/↓ = move between rows · Space = check/uncheck · ⌘Enter = add all.
- Appears near the selection or at screen center, above all windows, focused immediately.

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

> "We're hosting a BBQ for the Habitat charity! It will take place on Saturday, Dec 6 from 12–3pm. We're looking to have it at Sunset Park. Posted Nov 28."
>
> Expected: one event · **BBQ for the Habitat charity** · Sat Dec 6, 12:00–3:00pm · Sunset Park · not a deadline · "Posted Nov 28" ignored · full paragraph in notes.
