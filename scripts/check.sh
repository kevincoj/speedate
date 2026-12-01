#!/bin/zsh
# Runs every check: the parser unit tests, then the phrase table (tests/parser-cases.txt) as a readable report.
set -u
cd "$(dirname "$0")/../Packages/SpeedateCore" || exit 2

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
if [[ $tests_ok -eq 0 && $table_ok -eq 0 ]]; then echo "ALL CHECKS PASSED"; else echo "CHECKS FAILED"; exit 1; fi
