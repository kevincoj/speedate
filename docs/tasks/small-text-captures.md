# Small-text captures read reliably; odd mixed ranges are guesses; review footer only when there was something to check

## Goal (owner OK 2026-12-06)
1. Small text: a capture of small text (e.g. a terminal at 1× with ~10 px lines) loses spaces ("Jan 112027", "Jan 1520279-10am"), so rows
   lose their date or time, differently each capture. Reading the same picture enlarged 3× fixes it (Claude measured: 3× best; 2× splits a
   line, 4–5× read worse). When the text is small, read the capture enlarged 3× (high-quality scaling) and use that reading. Normal-size
   captures are unchanged (no extra work).
2. Mixed ranges: "9–18" (a 12-hour-looking start ≤ 12, an end > 12, no minutes on either, no am/pm) is marked AM/PM guessed (a guess, and a
   review stop in big lists). The times themselves stay as read (9:00 AM–6:00 PM).
3. Review footer: "✓ Guesses checked · ⏎ add N" (and the "⚠ N to check" lines) appear only when the list had at least one review stop since it
   opened; never with N = 0 addable rows. Otherwise the usual footer.

## Decide "small" (Claude's call)
In TextReader (accurate level), after the normal read: if the lines' median text height is under 16 px (measure as CLAUDE.md says: width per
character, not box height, converted to an equivalent height), read again at 3× and use the second reading. Keep DayCells working on the
reading that's used. Report the extra time for the small case in the report as an estimate; Claude measures for real.

## Tests first (round 1)
- tests/capture-cases.txt: a made-up small-text stand-in of these five lines (light text on a dark background, monospace, ~10 px lines at 1×),
  expecting all five events as in the owner's run (Review session Mon Jan 11 2027 7 PM guess; Art talk Tue Jan 12 2027 7 PM sure;
  Film screening Wed Jan 13 2027 19:00 sure; Workshop Thu Jan 14 2027 9–10 AM guess; Study group Fri Jan 15 2027 9–10 AM sure).
  If the stand-in drawing can't do small/dark text yet, add the smallest case option needed (e.g. `size:` / `dark:` lines in the case) to
  capturecheck's StandIn drawing. Claude runs capturecheck (text recognition can't run in your sandbox).
- tests/parser-cases.txt strict section: "workshop thu 9-18" → Workshop, Thu Dec 3 9:00 AM–6:00 PM (guess); and one that stays sure:
  "workshop thu 9am-6pm" → (sure). Use the table's existing notation; "now" is the table's fixed Mon Nov 30 2026 9 PM.
- Unit tests (new file SmallTextAndFooterTests.swift): footer shows the usual text when a 5-row list has no stops; with all rows already added
  or waiting, never "add 0"; after checking stops, done line shows the right N.
Report the list, don't implement.

## Done when (round 2)
Approved tests pass; existing cases unchanged; scripts/check.sh passes in the sandbox. Claude runs capture checks, the owner's private capture
and timing.

## Files Codex may change
Packages/SpeedateCore/Sources/SpeedateCore/ (TextReader.swift, DateFinder.swift, Checklist.swift, StandIn/capturecheck drawing if needed),
Packages/SpeedateCore/Sources/capturecheck/, the test files above, docs/spec.md (one line each).

## Must not touch
Approved tests (staged), CLAUDE.md, docs/brief.md, docs/delegation-log.md, docs/tasks/, .claude/, tests/private-fixtures/, tests/syllabi/.

## Stop and ask if
an existing case or test would change (list them).
