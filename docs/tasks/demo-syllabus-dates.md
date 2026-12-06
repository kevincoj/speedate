# Demo syllabus: new made-up dates (pilot)

## Goal
Move the README demo's scene 1 syllabus ("Exams and deadlines" table) to new made-up dates, and update every check that names the old ones, so a re-recording shows and verifies the new dates.

## What the owner will notice
In the demo's scene 1 the table, the checklist and the Google Calendar ending show the new dates. Titles, times and rooms are unchanged. Nothing else changes.

## The change (decided)
| Row | Old | New |
|---|---|---|
| Midterm 1 | Wed Oct 21, 9:00–9:50 AM | Thu Oct 15, 9:00–9:50 AM |
| Midterm 2 | Wed Nov 18, 9:00–9:50 AM | Thu Nov 12, 9:00–9:50 AM |
| Project | Due Fri Dec 4, 11:59 PM | Due Wed Dec 2, 11:59 PM |
| Final exam | Tue Dec 8, 3:00–6:00 PM | Wed Dec 9, 3:00–6:00 PM |
"Now" in the demo stays Tue Oct 6 2026 6:00 PM. Rooms stay "Pine Hall 120".

## Tests first (round 1)
Update the capture case "=== Demo scene 1" in tests/capture-cases.txt (its text lines and its expected events) to the new dates. Nothing else in that file.
The capture check can't run in your sandbox (text recognition is blocked): just make the edit and report it; Claude runs it.

## Done when (round 2)
- Speedate/Demo.swift: the drawn table rows (scene 1 stage), the expected rows checked in scene 1, and comments that name the old range ("Oct 21 → Dec 8") use the new dates. Search the whole file for every old date string of scene 1 (Oct 21, Nov 18, Dec 4, Dec 8) and change only scene-1 ones. Other scenes (Oct 7, Oct 12–16, Jan 2027) are untouched.
- Also update any other non-test file that describes scene 1's dates (README.md, docs/spec.md, scripts/visuals/compose.swift comments): only if it names these exact demo dates.
- scripts/check.sh passes in the sandbox (unit tests + phrase table). The app build can't run in the sandbox; make sure the Swift edits are plain string changes.
- Calendar shot: the Schedule view starts at agenda/2026/10/1, so all four still fit; don't change it.

## Files Codex may change
Speedate/Demo.swift, README.md, docs/spec.md, scripts/visuals/compose.swift (comments/strings only), and in round 1 only tests/capture-cases.txt.

## Must not touch
Approved (staged) tests and expected results (after round 1), CLAUDE.md, docs/brief.md, docs/delegation-log.md, docs/tasks/, .claude/, tests/private-fixtures/, demo/, site/.

## Stop and ask (don't guess) if
- an old date appears somewhere that would change what another scene shows, or
- the Google Calendar crop rectangles or timings would need to change.
