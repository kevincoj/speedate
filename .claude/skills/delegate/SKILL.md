---
name: delegate
description: Hand a bounded, written-down task (a feature from a spec, test fixes, fixtures, docs) to Codex via codex exec, approve its tests, then review and sign off. Use when the owner runs /delegate or when work can be specified with a written "done" check.
---

# /delegate

Codex does the grinding; Claude plans, approves tests, reviews and owns git. Keep Claude's own token use small: read reports, not logs.

1. **Check first:** `git status` is clean or holds only your own staged work; nobody else (Codex session, other branch) is mid-flight. One agent at a time: don't touch the repo while Codex runs.
2. **Spec:** write `docs/tasks/<task>.md` (`docs/tasks/TEMPLATE.md`): goal, what the owner will notice, test cases to write first (or "none, checks only"), the exact done check, files Codex may change, files it must not touch (tests once approved, expected results, CLAUDE.md, docs/brief.md, the log), decisions already made, decisions Codex must stop and ask about.
   For "find everything" tasks (privacy scrubs, renames): the spec holds Claude's complete list of what to find, and Claude runs the final scan after Codex. Never quote private values in the spec (it gets committed): use placeholders, values in evidence/.
3. **Round 1, tests:** `scripts/delegate.sh docs/tasks/<task>.md tests <effort>`. Effort: `low` for trivial runs, `medium` default, `high` for features. Read only its report. Approve the list (short read of the test diff), or re-run with notes (4th argument: a notes file). Then `git add` the approved test files: staged = frozen.
4. **Round 2, build:** `scripts/delegate.sh docs/tasks/<task>.md build <effort>`. If the report lists open questions, answer them (or ask the owner), then re-run build with a notes file.
5. **First-pass review:** `scripts/delegate.sh docs/tasks/<task>.md review medium` (fresh `codex exec review` of the uncommitted changes). Send real findings back as a build round with notes.
6. **Sign-off (this is the acceptance check):** `git diff --cached --stat` + `git diff --stat`; `git diff --name-only` must not list any approved (staged) test file: reject if it does. Spot-check the riskiest parts of the diff only. Run `scripts/check-private.sh --all` (Codex can't see the private list, so it can pick a real date by coincidence) and `scripts/check.sh` yourself (all parts; Codex's sandbox can't run text recognition or the app). Check the standing rules that the change comes near. If the diff is large, run the acceptance-check agent with `model: sonnet` instead of reading it yourself. Accept, fix, or reject (`git restore`/`git checkout` the unaccepted files).
7. **Log:** add a row to `docs/delegation-log.md` (task, first attempt passed?, what Claude fixed, wall time, Codex tokens from the script's header line, Claude's rough share). Commit (Claude only; Codex never commits). Ask before pushing.

Codex can't: use the network or accounts, record the demo, run apple-check/Google checks, or read the owner's screenshots for copying. Those stay with Claude.
