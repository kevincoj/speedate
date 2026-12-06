#!/bin/zsh
# Hands one round of a written task to Codex (non-interactive) and prints only its short report.
#   scripts/delegate.sh <docs/tasks/name.md> tests|build|review [low|medium|high|xhigh] [extra-notes-file]
# tests  : Codex writes/changes the test cases the spec asks for, then stops (Claude approves them, then stages them).
# build  : Codex implements; staged (approved) test files must stay as they are; runs all checks; writes the report.
# review : a fresh `codex exec review` of the uncommitted changes (first-pass review), read-only.
# Sandbox: workspace-write (this folder only, no network), approvals never (codex exec's default), plugins off
# (so process skills like Superpowers don't load). Logs: evidence/delegation/. Codex never commits.
set -u
ROOT="${0:A:h}/.."; cd "$ROOT" || exit 2
SPEC=${1:?spec file}; ROUND=${2:?tests|build|review}; EFFORT=${3:-medium}; EXTRA=${4:-}
[[ -f "$SPEC" ]] || { echo "No spec at $SPEC"; exit 2; }
TASK=$(basename "$SPEC" .md); STAMP=$(date +%Y%m%d-%H%M%S)
OUT="evidence/delegation"; mkdir -p "$OUT"
BASE="$OUT/$TASK-$ROUND-$STAMP"
# Keep Swift's build caches inside this folder, so the sandbox needs no outside write access.
export CLANG_MODULE_CACHE_PATH="$PWD/build/codex-cache/clang"
export SPEEDATE_IN_CODEX=1
export XDG_CACHE_HOME="$PWD/build/codex-cache"
# SwiftPM/Xcode try to start their own sandbox inside Codex's, which macOS refuses; Codex's sandbox already applies.
export SPEEDATE_SWIFTPM_FLAGS="--disable-sandbox --manifest-cache local --cache-path $PWD/build/codex-cache/swiftpm"
export SPEEDATE_XCODEBUILD_FLAGS="-IDEPackageSupportDisableManifestSandbox=YES -IDEPackageSupportDisablePluginExecutionSandbox=YES -packageCachePath $PWD/build/codex-cache/xcode-packages"
COMMON=(-C "$ROOT" --disable plugins -c "model_reasoning_effort=\"$EFFORT\"" --json -o "$BASE-report.md")

brief() {
cat <<'EOF'
You are a dispatched subagent executing one specific task. Ignore process skills such as using-superpowers and brainstorming. Do not plan or ask questions; do the task and report.

## Standing rules (never break these)
- Never commit, stage, push, tag or change git history or git config. Leave all changes uncommitted; Claude reviews and commits.
- No network, no accounts: don't sign in, don't call Google/iCloud or any web service, don't run scripts/record-demo.sh, scripts/apple-check.sh, scripts/demo-sign-in.sh, --google-repeat-check or --calendar-report. Never touch a real calendar.
- Private data: never copy anything from tests/private-fixtures/ (real screenshots) or the owner's real courses, rooms, names, emails or dates into any file. Use made-up values; shifting dates keeps weekdays right (whole weeks).
- Never edit: CLAUDE.md, docs/brief.md, docs/delegation-log.md, docs/tasks/, .claude/, .git/, and (in the build round) any test or expected-result file already staged in git (`git diff --cached --name-only`): those are the approved tests.
- Stay in scope: change only the files the spec allows. If the spec doesn't settle a real decision (something the owner would notice), stop and list it under "Open questions" instead of guessing.
- Checks: scripts/check.sh (quiet; full logs in evidence/check-logs/). In this sandbox it runs the unit tests and phrase table; text recognition (capturecheck, syllabuscheck) and the app build/self-check can't run here, so Claude runs them afterwards: don't try to work around that. Save any evidence in evidence/.

EOF
echo "## The task (spec: $SPEC)"; echo; cat "$SPEC"; echo
case $ROUND in
tests) cat <<'EOF'
## This round: tests only
Write or change only the test cases / expected results the spec asks for (no implementation). Run them and confirm they fail (or pass) as the spec predicts. Then stop.
End your reply with ONLY:
Changed files: <list>
Test cases: <one line each: case, expected result, fails/passes now>
Open questions: <or "none">
EOF
;;
build) cat <<'EOF'
## This round: build
Implement the spec. The approved tests are the staged files: don't change them. Run scripts/check.sh until it passes (debug as needed); update README/docs only where the spec says.
End your reply with ONLY:
Changed files: <list>
Summary: <at most 5 lines>
Tests: <the summary line of scripts/check.sh, plus any other check the spec names and its result>
Open questions: <or "none">
EOF
;;
esac
if [[ -n "$EXTRA" ]]; then echo; echo "## Notes from Claude"; cat "$EXTRA"; fi
}

start=$(date +%s)
if [[ $ROUND == review ]]; then
  codex exec review --uncommitted --disable plugins -c "model_reasoning_effort=\"$EFFORT\"" --json -o "$BASE-report.md" > "$BASE.jsonl" 2> "$BASE.stderr"
else
  brief > "$BASE-brief.md"
  codex exec "${COMMON[@]}" -s workspace-write - < "$BASE-brief.md" > "$BASE.jsonl" 2> "$BASE.stderr"
fi
code=$?
secs=$(( $(date +%s) - start ))
tokens=$(python3 -I -c '
import json,sys
t={"input":0,"cached":0,"output":0,"reasoning":0}
for line in open(sys.argv[1]):
    try: e=json.loads(line)
    except Exception: continue
    u=e.get("usage") or (e.get("msg") or {}).get("usage") or {}
    if e.get("type")=="turn.completed" and u:
        t["input"]+=u.get("input_tokens",0); t["cached"]+=u.get("cached_input_tokens",0)
        t["output"]+=u.get("output_tokens",0); t["reasoning"]+=u.get("reasoning_output_tokens",0)
print("%d in (%d cached), %d out (%d reasoning)" % (t["input"],t["cached"],t["output"],t["reasoning"]))
' "$BASE.jsonl")
echo "== Codex $ROUND · $TASK · effort $EFFORT · exit $code · $((secs/60))m$((secs%60))s · tokens: $tokens"
echo "== log: $BASE.jsonl"
echo
cat "$BASE-report.md" 2>/dev/null || { echo "(no report)"; tail -n 20 "$BASE.stderr"; }
exit $code
