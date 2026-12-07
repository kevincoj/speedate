# One "count from" question for relative dates on a page (owner OK 2026-12-06)

## Goal
Today, on a 4+ row capture with no timestamp, rows with relative dates ("tomorrow", "tmr", "in 3 days", "2 days from now", "next week",
"in a week", "the day after tomorrow") wait, each labelled "tomorrow · which week?", and the owner must type a day on each.
Change: such a page gets ONE page question, like the week and year questions: "Relative dates count from: Today (Sun Dec 6)",
pre-filled with today; Enter accepts; typing another day ("Nov 30") answers it instead. The answer dates every relative row at once
(counted from that day; tomorrow from Nov 30 = Dec 1). Changing the answer moves them all again.

## What the owner will notice
- The checklist's question line for this page, in the same style and keys as the week question (⏎ accept, ⇧Tab/click to change).
- Relative rows show their phrase while waiting ("tomorrow · counts from the date above") instead of "which week?".
- After answering, they are ordinary rows (tickable, addable), dated from the answer.
Unchanged: pages with a timestamp ("Sent: …") don't ask (relative dates count from it, sure). Captures under 4 rows count from now as
guesses. Quick-add is unchanged. A page with both week numbers and relative dates asks both questions, independently.

## Tests first (round 1)
Use the existing notation (questions:/suggests:/answer:/unknown:). New question name in cases: `from`; answers `answer: from Mon Nov 30 2026`.
1. tests/capture-cases.txt, the case "Relative days under a week-number line: each line its own event" (staged, approved): Claude allows
   you to extend ONLY its expect block: questions: week, from; suggests: from Sun Dec 6 2026; then `answer: from Sun Dec 6 2026` →
   rows 2–5 Dinner on Mon Dec 7 7:00 PM–8:00 PM (meal default as "dinner tomorrow"), Tue Dec 8, Wed Dec 9, Sun Dec 13 (match what quick-add
   gives "dinner 2 days from now" etc.), unknown: 1 only.
2. The existing "Accuracy: relative dates on a list wait" case: now asks `questions: from`, suggests today; add an answer step with an
   older day (e.g. `answer: from Mon Nov 30 2026`) and the four rows dated from it. (This is the owner's approved rule change.)
3. Unit tests (new file RelativeFromQuestionTests.swift) on Checklist: the question exists only when relative rows wait; its suggested
   answer is today; accepting dates all relative rows; re-answering moves them; a row the owner already typed a day on keeps its day;
   the week answer doesn't date relative rows and vice versa; the waiting label.
Report the list in plain words, don't implement.

## Done when (round 2)
Approved tests pass; no other case or syllabus changes; check.sh passes in the sandbox. Claude runs picture checks and the app check.

## Files Codex may change
Packages/SpeedateCore/Sources/SpeedateCore/ (PageQuestions.swift, CaptureExtractor.swift, Checklist.swift, DateFinder.swift if needed),
Packages/SpeedateCore/Sources/SpeedateCases/ (case notation), Speedate/ChecklistController.swift (QuestionView for the new question),
Speedate/SelfCheck.swift (only if the self-check covers question views), new test files, docs/spec.md (one line).

## Must not touch
Approved (staged) tests except the two case blocks named above, CLAUDE.md, docs/brief.md, docs/delegation-log.md, docs/tasks/, .claude/,
tests/private-fixtures/, tests/syllabi/.

## Stop and ask if
any other existing case or syllabus expectation would change; the wording or keys would differ from the week question's.
