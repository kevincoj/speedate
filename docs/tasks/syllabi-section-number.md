# Syllabi 08 and 24: replace a real section number

## Goal
The owner-made syllabi 08 and 24 pair the course code (which may stay) with a real section number, the old section label. Replace that section number
with the made-up "DIS 2C" everywhere in those two folders, pictures included, so the syllabus check reads the same results with the new label.

## Complete list of what to change (Claude's list; change nothing else)
- tests/syllabi/08-three-course-study-list/image.png: the text the discussion label line (read at about x 260, y 389, line height 22 px) → "DIS 2C • Discussion".
- tests/syllabi/08-three-course-study-list/expected.json line 71: the old section label → "DIS 2C" (and any other the old section label in that file).
- tests/syllabi/24-section-code-traps/image.png: the course line ending in the section label (about x 242, y 201, h 20) → "... / DIS 2C", and
  the room list line (about x 242, y 269, h 24) → "..., 2C".
- tests/syllabi/24-section-code-traps/expected.json lines 4, 21, 29 and description.txt line 1: the old section label → "DIS 2C", the old label → "2C" in the room list.

## How
Edit the PNGs in place with a small Swift script (CoreGraphics/CoreText, run from evidence/; don't commit the script): cover exactly the old
text's box with the background colour sampled next to it, and draw the new text in the same font, size, weight and colour as the surrounding
text (match by measuring the old glyphs; the pages were drawn with the system font). Keep the image size and everything else pixel-identical.
Save before/after crops of each changed area to evidence/syllabi-edit/.

## Done when
- No old label left in either folder's text files; the pictures show "2C" in those three places (crops saved).
- scripts/check.sh passes in the sandbox. Claude runs the syllabus check (text recognition) and the final scan.

## Files Codex may change
The five files named above. Must not touch anything else (CLAUDE.md, docs/, other syllabi, tests/private-fixtures/).

## Stop and ask if
the replacement can't be drawn to match the surrounding text.
