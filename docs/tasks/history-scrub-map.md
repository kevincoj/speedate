# History scrub: replacement map and scrub tool

## Goal
Older versions of files (and 3 commit messages) in this repo's git history still contain real values from the owner's private screenshots
(course codes, rooms, exam dates/times, a topic). The current files are clean: they use made-up values. Build the replacement map and a
scrub tool that Claude will run over every commit with `git filter-branch` (Claude does all git operations).

## Input
- evidence/history-scan.txt: one line per offending string found in historical file versions: count, the string (Python repr), some files.
- Commit messages with hits: b3218f, 82c474, 6e35c7 (short SHAs from `git log --all`).
- Do NOT open evidence/private-tokens*.txt, tests/private-fixtures/, or anything in ~ outside this folder. Work only from the strings in
  evidence/history-scan.txt and the repo's own history (`git log -p`, `git log -S`, `git show`: read-only git commands are fine).

## What to make (both in evidence/, which is git-ignored; never put these strings in a tracked file)
1. evidence/history-map.tsv: `real<TAB>made-up`, one pair per line, longest first. Cover every string in the scan and every case variant
   that occurs in history (every capitalisation of the same code). Prefer exactly the replacement the current files already use: find the commit
   that removed each string (`git log -S'<string>' --all -p`, especially the privacy-fix commits f8637cb, 57f71f5, 88a9026) and take the
   value that replaced it. Where none exists, invent a made-up value of the same shape. Dates keep their weekday right (shift by whole
   weeks), and a date and its weekday-with-number spellings (day-month, weekday + month day, full month name) map consistently.
   Times: a different made-up time of the same form. No made-up value may itself contain any real string (no chains), and none may be
   one of the real values found in the scan.
2. evidence/history-scrub.py (python3, stdlib only):
   - `history-scrub.py --tree <dir>`: rewrites every text file under <dir> in place (skip .git, binary files and tests/private-fixtures/),
     applying the map (longest first, exact case per pair). Used as `git filter-branch --tree-filter`.
   - `history-scrub.py --message`: reads a commit message on stdin, writes it scrubbed to stdout (for --msg-filter).
   - `history-scrub.py --verify [rev-range]`: reads every blob reachable from the range (default `--all`) via `git rev-list --objects`
     and `git cat-file`, applies the map in memory, and reports any string from evidence/history-scan.txt (case-insensitive) still present
     after the map, plus the same for commit messages. Prints "VERIFY OK" or the leftovers (string + path), exit 1 on leftovers.
   - `history-scrub.py --head-unchanged`: applies the map in memory to every file of HEAD's tree; prints the files that would change
     (must be none: HEAD is already clean) and exit 1 if any.

## Done when
- `python3 evidence/history-scrub.py --verify` prints VERIFY OK.
- `python3 evidence/history-scrub.py --head-unchanged` reports no changes.
- No tracked file changed (`git status --short` shows nothing new outside evidence/).

## Files Codex may change
Only evidence/history-map.tsv and evidence/history-scrub.py (new). Nothing tracked.

## Stop and ask (don't guess) if
- a scanned string looks generic rather than the owner's data (e.g. a subject name or a lecture topic): list it with where it
  appears and whether you mapped it, under Open questions;
- a replacement would change what an old test expected in a way you can't keep consistent.
