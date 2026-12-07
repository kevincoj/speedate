# Table rows with a cell wrapped onto two lines (owner's bug 2026-12-06)

## Goal
On a study-list table, a Location cell that wraps onto two lines (first line slightly above the row's other cells, second line below)
splits the row: the row loses its time ("no time"), and a fake row appears made of the time plus the Units/Instructor cells
(titled like "5.0 <instructor>"), or a row titled "Enrolled Not Applicable <room words>" that asks "which week?". Rows whose cells fit
on one line are right. Wanted: a wrapped cell's lines belong to the row they sit beside; the row keeps its days, time, the whole room
("<line 1> <line 2>") and its title; no extra rows.

## What the owner will notice
Their study list (private fixture tests/private-fixtures/studylist-wrapped-room.png, which Claude runs) gives all 11 events right,
whatever part of the page is dragged over.

## Round 1 (tests): a stand-in that can draw a wrapped cell, and the case
- Add the smallest stand-in option needed so a capture case can draw a table row whose one cell has two lines, laid out like a web
  table: the row's other cells vertically centred on the row, the wrapped cell's two lines stacked (first line's top above the
  others' top, second line's bottom below their bottom), ~1.25 line spacing. Pick a simple, documented syntax (e.g. a cell written
  `Pine Science / 4100B` with a ` / ` meaning a line break inside the cell, only in rows of a `|` table, only when the case sets
  `wrap: cells`), so no existing case changes.
- New capture case (all names made up, no real course codes, rooms or instructor names): a study list with two courses, each with a
  "Final Exam:" line and a "Check back on <date> (Monday of 9th week) …" line, a Section | Status | Waitlist Status | Days | Time |
  Location | Units | Instructor table; one lecture row MW 5pm-6:50pm with a wrapped Location (e.g. "Pine Science / 4100B") and Units
  "5.0", Instructor "Lin, R."; one discussion row T 11am-11:50am with a wrapped Location (e.g. "Harbor Life Sciences / Building 2210");
  plus one-line rows. Expect every row right (repeat column as the existing study-list case), no extra rows.
Change nothing in CaptureExtractor this round. Claude runs real recognition to confirm the case fails like the owner's page.

## Done when (round 2)
The approved case passes; all existing cases and syllabi unchanged; check.sh passes in the sandbox. Claude runs capture checks,
syllabi and the private fixture.

## Files Codex may change
Packages/SpeedateCore/Sources/SpeedateCases/ (StandIn, CaptureCases), tests/capture-cases.txt (round 1 only),
Packages/SpeedateCore/Sources/SpeedateCore/CaptureExtractor.swift (round 2), new unit test files, docs/spec.md (one line).

## Must not touch
Approved (staged) tests, CLAUDE.md, docs/brief.md, docs/delegation-log.md, docs/tasks/, .claude/, tests/private-fixtures/, tests/syllabi/.

## Stop and ask if
an existing case or syllabus expectation would change.
