# Replace a real section label and a real deadline (current files)

## Goal
Two real values from the owner's course pages are still in current files: a section label (call it OLD-SECTION; Claude's list below gives
every place) and a deadline (OLD-DEADLINE: a Saturday early in December at 8 AM; places below). Replace them with made-up values that keep
every test's meaning: OLD-SECTION → "DIS 3A" (keeps the "digit + A could look like am" trap), OLD-DEADLINE → Saturday December 12 2026, 9:00 AM
(same weekday; one hour later). The course codes stay as they are.

## Complete list (Claude's; change exactly these, report anything else you notice instead of changing it)
Section label (the exact string is in evidence/delegation/section-old.txt; it appears as "DIS " + digit + "A"):
- Comments: Packages/SpeedateCore/Sources/SpeedateCore/CaptureExtractor.swift:1931; DateFinder.swift:130, 401, 405.
- docs/brief.md:80 (Codex may edit this one line only).
- tests/capture-cases.txt: 403, 411, 490, 493, 712, 719, 1344, 1504. tests/parser-cases.txt: 129, 134, 136, 137.
- tests/syllabi/07-lecture-discussion-lab: expected.json:65 + image.png ("Discussion / <section>", read at about x 164, y 355, h 22).
- tests/syllabi/16-lms-december-deadline: description.txt:1, expected.json:4, :29 + image.png (line "<code> • LEC 1 • <section>", about x 242, y 201, h 20).
- tests/syllabi/30-dense-mixed-syllabus: expected.json:121 + image.png ("Discussion • <section>", about x 152, y 369, h 18).
- tests/syllabi/08-three-course-study-list and 24-section-code-traps: they now say "DIS 2C" / "204, 2C" (edited earlier today): change to
  "DIS 3A" / "204, 3A" in their text files and pictures, for the same trap.
Deadline:
- CaptureExtractor.swift:600 and :1004 comments (OLD-DEADLINE) → Dec 12 9:00 AM.
- tests/parser-cases.txt:136 (OLD-DEADLINE typed short → "dec 12 9am"; expected "Sat Dec 12 9:00 AM–10:00 AM").
- tests/syllabi/16-lms-december-deadline: image.png "Due Date:" line with OLD-DEADLINE (about x 242, y 269, h 25)
  → "Due Date: Saturday, December 12, 2026 9:00 AM", and the matching expected values in its expected.json (date/time fields, any spelling).

## How
Pictures: same method as docs/tasks/syllabi-section-number.md (cover the old text's box with the sampled background, draw the new text in
the matching font/size/colour; everything else pixel-identical; before/after crops in evidence/syllabi-edit/). Text: plain edits.
A capture case or phrase row's expected result changes only as the new values require.

## Done when
- `git grep -n "DIS 1A\|DIS 2C\|204, 2C"` finds nothing; OLD-DEADLINE remains in no spelling in current files.
- scripts/check.sh passes in the sandbox. Claude runs text recognition (syllabus check + capture cases) and the final scan.

## Must not touch
CLAUDE.md, docs/ except brief.md line 80, .claude/, tests/private-fixtures/, other syllabi, any other line.
