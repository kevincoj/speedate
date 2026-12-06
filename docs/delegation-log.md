# Delegation log

One row per handoff to Codex (`/delegate`). Used to judge whether delegating is worth it.
Codex tokens: from `scripts/delegate.sh`'s header line (input incl. cached / output), summed over its rounds; review runs don't report tokens. Claude: rough share of this session spent on the task.

| Date | Task | Rounds (effort) | First attempt passed? | What Claude fixed | Wall time | Codex tokens | Claude (rough) |
|---|---|---|---|---|---|---|---|
| 2026-12-06 | Setup smoke test (no changes) | build ×4 (low) | No: sandbox blocked build caches, then text recognition/app | Kept caches in the folder; capture/syllabi/app checks run on Claude's side | ~2 min of runs | 121k in (92k cached) / 0.4k out, last run | small |
| 2026-12-06 | Pilot: demo syllabus to new made-up dates (Oct 15 / Nov 12 / Dec 2 / Dec 9) + demo checks | tests, build, review (low/low/medium), build again (low) | Yes for the asked change (tests + Demo.swift right first time). The recording then found a stale check from earlier work (deadline saved as "Due: Project"): one more Codex round | Nothing in Codex's code. Review found a runner bug (failed Codex runs reported success): Claude fixed it | ~2.5 min of Codex runs; ~6 min of recording (Claude) | ~383k in (339k cached) / 2.5k out | moderate (setup, recording, sign-off) |
| 2026-12-06 | History scrub: replacement list + tool for every past version (run by Claude with git filter-branch) | build ×5 (high) | No: stopped twice on questions (a generic phrase; the owner's own syllabus examples), then two passes widened by Claude after its own scans (exam dates beside times; dates written as numbers) | Re-added one dropped pair; ran the rewrite and independent scans | ~26 min of Codex runs | ~3.1M in (2.9M cached) / 45k out | moderate (scans, rewrite, checks) |
| 2026-12-06 | Current tests: exam-word cases moved off the real exam dates | build (medium) | Mostly: one picked date was itself a real date (privacy check caught it at commit) | Changed that one date | ~1 min | 228k in (201k cached) / 1.8k out | small |
