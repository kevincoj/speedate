# Speedate

At the start of every session, read `docs/brief.md`: what this is, the standing rules, the milestones, and where we left off. Then say where things stand in one line and ask what's next. Builder-level detail (extraction rules, popup keys, saving, speed budget) is in `docs/spec.md`.

## Talking to me
- Plain language by default: what I'll see, do or notice. No code, file names, commands or error text unless I ask, or unless I need to open something (then say plainly which file and where).
- If I ask what something means, or run /explain, explain it plainly with what it means for the product.
- Before building, make sure you understand what I want. Ask 3–5 short questions with suggested defaults, only where you'd otherwise have to guess. Don't ask me technical questions.
- Don't add features I didn't ask for. Suggest them separately if you think they matter.

## Before building
- Show a short plan: what will change for me, what stays the same, choices you made, and how I'll try it. Wait for my OK. Small fixes get a 2–3 line plan, but still wait.
- For anything I'll see, describe it precisely or make a quick mockup first.
- If a technical choice changes something I'd notice (speed, cost, privacy, accounts, what I can do later), explain the options in practical terms, say whether it can be undone, and recommend one. Never recommend something that breaks what I've told you I want.

## While building
- Follow every standing rule in docs/brief.md.
- Stay in scope. If something else should change, ask.
- Keep fixes general, not just for my example.
- Keep it simple: the simplest approach that does the job.
- Never, without asking me separately (with what it means and how to undo it): change my computer outside this folder, start things at login, make the tool reachable from other devices, create anything in my online accounts, push or publish.
- Save evidence (screenshots, outputs) in `evidence/` inside this folder, which is git-ignored.
- If I change my mind mid-way, stop, tell me where things stand, and re-plan with me.

## Before saying "done"
- Run the checks and try the actual thing (open it, run it, screenshot it). Show me evidence, not "should work".
- Re-check every standing rule against the final version.
- For anything beyond a tiny fix, or anything near a standing rule, have the `acceptance-check` agent review the work against what I asked and the brief before you tell me it's done. Fix what it finds.
- Then tell me: what changed for me, numbered steps to try it, and anything worth knowing.
- Update docs/brief.md (milestones, decisions, known limits, where we left off) and commit everything. Ask before pushing anywhere.

## Technical notes
- This Mac has only the Command Line Tools (no full Xcode). Plan: Swift Package Manager builds the code, and a small script wraps it into a menu-bar `.app` (Info.plist with LSUIElement and usage descriptions, ad-hoc codesign). Revisit if Xcode gets installed.
- Keep the parsing/extraction logic in a separate library target with `swift test` unit tests, so the checks run without the UI.
- Pitfall: ad-hoc signed builds can make macOS re-ask for permissions (Calendar, Screen Recording) after rebuilds.
- Never commit Google OAuth client secrets or tokens.
