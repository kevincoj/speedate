#!/bin/zsh
# Runs every check: the parser unit tests, then the phrase table (tests/parser-cases.txt) as a readable report.
set -u
SCRIPTS="${0:A:h}"
cd "$SCRIPTS/../Packages/SpeedateCore" || exit 2

echo "== Unit tests"
if swift test 2>&1 | tee /tmp/speedate-test-$$.log | grep -E "error:|Executed [0-9]+ tests" | tail -n 20; then :; fi
grep -q "with 0 failures" /tmp/speedate-test-$$.log && ! grep -q "error:" /tmp/speedate-test-$$.log
tests_ok=$?
rm -f /tmp/speedate-test-$$.log

echo
echo "== Phrase table"
swift run -q parsecheck "$@"
table_ok=$?

echo
echo "== Capture: stand-in screenshots read with real text recognition (and tests/private-fixtures/ if present)"
(cd "$SCRIPTS/../Packages/SpeedateCore" && swift run -q capturecheck) | grep -vE "^ PASS "
capture_ok=${pipestatus[1]}

echo
echo "== Made-up syllabi (tests/syllabi): fails only if one that was fully right slips (report: evidence/syllabus-report.txt)"
swift run -q syllabuscheck --quiet
syllabi_ok=$?

echo
echo "== App self-check (opens Settings for a moment)"
"$SCRIPTS/check-app.sh"
app_ok=$?

echo
if [[ $tests_ok -eq 0 && $table_ok -eq 0 && $capture_ok -eq 0 && $syllabi_ok -eq 0 && $app_ok -eq 0 ]]; then echo "ALL CHECKS PASSED"; else echo "CHECKS FAILED"; exit 1; fi
