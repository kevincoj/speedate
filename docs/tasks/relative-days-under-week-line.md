# Relative days in a capture with a week-number line

## Goal (owner's bug 2026-12-06)
Capture of: "week 3 friday review session / dinner tmr / dinner 2 days from now / dinner in 3 days / dinner in a week" (no timestamp,
no term) gave 4 rows: "dinner tmr" was titled "Review session", "dinner 2 days from now" was lost, and every row asked "which week?".
Wanted: 5 rows. Only the week-number row ("week 3 friday") asks which week; relative days (tomorrow/tmr, N days from now, in N days,
in a week) count from now as guesses, like the existing "No timestamp: relative dates are guesses" case. Each line keeps its own title.

## Tests first (round 1)
- Already approved and staged: capture case "Relative days under a week-number line: …" (tests/capture-cases.txt; Claude confirmed it
  fails with real recognition: 4 events, all asking, event 2 titled Review session, "2 days from now" missing).
- Add to tests/parser-cases.txt strict section (table now Mon Nov 30 2026 9 PM): "dinner 2 days from now" → Dinner, all-day Wed Dec 2
  (guess as the table writes relative days); "lunch 3 days from now at noon" → Lunch, Thu Dec 3 12:00 PM–1:00 PM; "dinner in a week" →
  Dinner, all-day Mon Dec 7; "dinner tmr" → Dinner, all-day Tue Dec 1. Use the table's existing notation for guesses.
- Unit test only if needed to pin the "relative rows don't wait for the week answer" rule in CaptureExtractor.settleDates.

## Done when (round 2)
Approved tests pass; nothing else changes; check.sh passes in the sandbox. Claude runs the capture cases and syllabi.

## Files Codex may change
Packages/SpeedateCore/Sources/SpeedateCore/ (DateFinder.swift, CaptureExtractor.swift, QuickAddParser.swift, PageQuestions.swift),
tests/parser-cases.txt (round 1), new test files.

## Must not touch
Approved (staged) tests, CLAUDE.md, docs/brief.md, docs/delegation-log.md, docs/tasks/, .claude/, tests/private-fixtures/, tests/syllabi/.

## Stop and ask if
an existing case or syllabus expectation would have to change.
