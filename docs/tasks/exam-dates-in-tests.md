# Current tests: move exam-word cases off three dates

## Goal
A few current made-up test cases put an exam word (midterm, final, exam, quiz) on one of three dates given in the git-ignored
evidence/delegation notes (any spelling, numeric constructors too). Move each such case to another made-up date with the same weekday
(shift by whole weeks), changing its input and its expected result together so it tests the same thing.
If a case's meaning depends on its distance from "now" (e.g. "next week", "this Monday", past vs future, which year), keep that meaning:
pick a shift that keeps it, or change the case's own "now" prefix too.

## Tests first
These ARE test edits: no implementation changes. tests/parser-cases.txt, tests/capture-cases.txt, unit tests under Packages/SpeedateCore/Tests,
Speedate/SelfCheck.swift, Speedate/Demo.swift, docs (README.md, docs/spec.md): only lines pairing those dates with an exam word.

## Done when
- no current line pairs one of those dates (any spelling or numeric form) with an exam word (midterm/final/exam/quiz).
- scripts/check.sh passes in the sandbox (unit tests + phrase table). Claude runs the capture and app checks.

## Files Codex may change
The files listed above; only those lines (and their expected results).

## Must not touch
CLAUDE.md, docs/brief.md, docs/delegation-log.md, docs/tasks/, .claude/, tests/private-fixtures/, tests/syllabi/.

## Stop and ask if
a case can't keep its meaning on another date.
