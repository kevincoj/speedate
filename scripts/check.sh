#!/bin/zsh
# Runs every check: unit tests, the phrase table, capture cases, made-up syllabi, and the app self-check.
# Default: quiet, prints only what failed plus one summary line (full output of each part in evidence/check-logs/).
# --verbose: prints everything, as before. Other arguments go to the phrase table (parsecheck).
set -u
SCRIPTS="${0:A:h}"
ROOT="$SCRIPTS/.."
VERBOSE=0
args=()
for a in "$@"; do [[ "$a" == "--verbose" ]] && VERBOSE=1 || args+=("$a"); done
LOGS="$ROOT/evidence/check-logs"; mkdir -p "$LOGS"
cd "$ROOT/Packages/SpeedateCore" || exit 2
SPM=(${=SPEEDATE_SWIFTPM_FLAGS:-})   # set by scripts/delegate.sh: keeps SwiftPM caches inside this folder

failed=()
# run <name> <log file> <command...>: runs it, keeps its output in the log, prints it in verbose mode.
run() {
  local name=$1 log=$2; shift 2
  [[ $VERBOSE -eq 1 ]] && { echo; echo "== $name"; }
  "$@" > "$log" 2>&1
  local ok=$?
  if [[ $VERBOSE -eq 1 ]]; then
    case $name in
      "Unit tests") grep -E "error:|Executed [0-9]+ tests" "$log" | tail -n 20 ;;
      "Capture cases") grep -vE "^ PASS " "$log" ;;
      *) cat "$log" ;;
    esac
  fi
  if [[ $ok -ne 0 ]]; then
    failed+=("$name")
    if [[ $VERBOSE -eq 0 ]]; then
      echo "FAILED: $name (full output: ${log#$ROOT/})"
      # Capture cases: the fast-reader section isn't counted, so show only what follows it.
      { [[ $name == "Capture cases" ]] && sed -n '/accurate text recognition$/,$p' "$log" || cat "$log"; } \
        | grep -iE "FAIL|DIFF|error:|slipped|wrong|missing|✗" | grep -vE "^ PASS |with 0 failures" | head -n 40 | sed 's/^/  /'
    fi
  fi
}

unit_tests_checked() { local out; out=$(swift test "${SPM[@]}" 2>&1); print -r -- "$out"; print -r -- "$out" | grep -q "with 0 failures" && ! print -r -- "$out" | grep -q "error:"; }

run "Unit tests" "$LOGS/unit-tests.log" unit_tests_checked
run "Phrase table" "$LOGS/phrase-table.log" swift run "${SPM[@]}" -q parsecheck "${args[@]}"
skipped=""
if [[ -n "${SPEEDATE_IN_CODEX:-}" ]]; then
  # Codex's sandbox blocks the macOS services text recognition and the app build/launch need; Claude runs these after.
  skipped=" · skipped in the Codex sandbox: Capture cases, Made-up syllabi, App self-check"
else
  run "Capture cases" "$LOGS/capture.log" swift run "${SPM[@]}" -q capturecheck
  run "Made-up syllabi" "$LOGS/syllabi.log" swift run "${SPM[@]}" -q syllabuscheck --quiet
  run "App self-check" "$LOGS/app.log" "$SCRIPTS/check-app.sh"
fi

[[ $VERBOSE -eq 1 ]] && echo
if [[ ${#failed} -eq 0 ]]; then echo "ALL CHECKS PASSED$skipped"; else echo "CHECKS FAILED: ${(j:, :)failed}$skipped"; exit 1; fi
