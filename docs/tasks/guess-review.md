# Accuracy step 3: guess review in big lists

## Goal
In the capture checklist, a list of 5 or more rows where at least one row has a "when" guess makes the owner check those guesses
before Enter adds. Approved by the owner 2026-12-05/06 (design below is the approved one). Small lists (1–4 rows) and quick-add are unchanged.

## What the owner will notice (approved design)
```
 8 events found
 ☑  Mon Jan 11, 10:00–10:50 AM     CS 101 Lecture · Pine Hall 120
 ☑▸ Wed Jan 13, 7:00–8:00 PM       Review session · Oak Hall 5      ← this row
 ☑  Fri Jan 15, 2:00–3:00 PM       Lab 1 · Pine Hall 310
 …
 Calendar: ● Classes  ⌘K
 ⚠ 3 to check · this one: 7:00 PM (AM/PM guessed)
 ⏎ looks right · type to fix · ⌘⏎ add now without checking · Esc cancel
```
1. Before any step, the footer says "⚠ N to check · ⏎ check them" (N = rows with a review stop that are ticked and not yet checked: the number of Enters left; owner 2026-12-06).
2. Each Enter moves the cursor to the next ticked row with an unchecked guess (in list order, wrapping once from the cursor) and the footer
   says what's guessed on it ("this one: <what>"). Enter on that row marks the whole row checked and moves to the next one.
   Typing on the row (the existing row edit) fixes it; a row edit that changes the guessed part also marks the row checked.
3. When every guess is checked, the footer says "✓ Guesses checked · ⏎ add N" and Enter adds, as today.
4. ⌘Enter adds straight away, as today (without checking). Rows waiting on an unknown (page questions) are never added, as today.
5. Unticked rows don't count and aren't visited. Ticking a row with a guess adds it to the count; unticking removes it.
6. Esc, click-away and ⇧⌘E behave as today. Checking a guess is not an edit (doesn't trigger the "discard edits?" warning).

## What is a review stop (owner 2026-12-06: only guesses that affect *when*)
- AM/PM guessed (a bare hour where Speedate picked AM or PM).
- The end of a repeating class guessed (`Repeat.endConfidence == .guess`, e.g. the 10-week default).
- A "before class" deadline that fell back to an all-day guess (no class schedule on the page).
Wordings (owner OK 2026-12-06): repeat end → "this one: repeats until Fri Mar 12 (end date guessed)"; before class → "this one: all day (class time not on the page)".
NOT stops (stay italic as today, never visited): titles, places, default lengths (e.g. "1 hour, assumed"), a repeat's guessed start
(that's a page question already), anything in quick-add.
If the code can't currently tell an AM/PM guess apart from a default length, add the smallest field needed on the draft (SpeedateCore) to
record it where the time is read; don't change what any existing case expects.

## Where it goes
- Logic in SpeedateCore `Checklist` (Checklist.swift): which rows have stops, checked state, Enter stepping, footer text pieces as plain
  values the app can show. Unit-testable; no AppKit.
- Drawing in the app's `ChecklistController` (footer line and the "this row" marker): show what Checklist exposes. Keep it minimal.
  Codex's sandbox can't build the app: keep the app change small and plain; Claude builds and runs the self-check.

## Tests first (round 1)
New unit test file Packages/SpeedateCore/Tests/SpeedateCoreTests/GuessReviewTests.swift, built from drafts (no pictures), covering at least:
- 5 rows, 2 with an AM/PM guess → count 2, first Enter goes to the first, second Enter checks it and goes to the second, third Enter checks
  it, then footer "✓ Guesses checked · ⏎ add 5", next Enter returns the add outcome with all 5.
- 4 rows with guesses → no review (Enter adds as today).
- 5 rows, guesses only on title/place/default length → no review.
- Repeating class with guessed end → a stop; with a guessed start only → not a stop.
- "before class" all-day guess → a stop.
- ⌘Enter with unchecked guesses → adds all ticked rows straight away.
- Unticking a row with a guess lowers the count; ticking it again raises it; unticked rows are skipped by Enter.
- Typing a fix on the current guessed row (e.g. "7pm") marks it checked.
- Checking a guess doesn't set `hasEdits`.
- Rows waiting on a page question: not stops, and never added.
- Footer texts exactly as in the design (count line, "this one: …" line, done line).
Also add one capture case to tests/capture-cases.txt only if a new field is needed to mark AM/PM guesses (to lock which captured rows get it).
Report the list of test names with one line each. Don't implement in this round.

## Done when (round 2)
- The approved tests pass unchanged; scripts/check.sh passes in the sandbox (unit tests + phrase table).
- Existing tests and cases unchanged (no expected result edited).
- README: one short line under the checklist keys about checking guesses in big lists.
- docs/spec.md: the popup keys section gains the review keys.

## Files Codex may change
Packages/SpeedateCore/Sources/SpeedateCore/ (Checklist.swift and, only if needed, EventDraft.swift / DateFinder.swift / CaptureExtractor.swift for
the AM/PM guess field), the new test file, Speedate/ChecklistController.swift, Speedate/SelfCheck.swift (one self-check of the footer text
for a 5-row list, using the existing test helpers), README.md, docs/spec.md; tests/capture-cases.txt only as above (round 1).

## Must not touch
Approved (staged) tests, CLAUDE.md, docs/brief.md, docs/delegation-log.md, docs/tasks/, .claude/, tests/private-fixtures/, tests/syllabi/.

## Stop and ask (don't guess) if
- any existing case or test would have to change;
- something the owner would see isn't settled by the design above (e.g. footer wording for a case not shown).
