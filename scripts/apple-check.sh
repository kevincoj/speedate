#!/bin/zsh
# /move, /delete and Undo against real Apple Calendar events: builds Speedate and runs its hidden check mode, which
# creates a throwaway "Speedate Check" calendar in iCloud (On My Mac if there's no iCloud), changes its own test
# events only, reads each result back, and removes the calendar (~10 s). Needs Speedate's Calendar permission (it's
# launched with `open` so it applies). Report: evidence/apple-check/report.txt.
set -e
cd "$(dirname "$0")/.."
xcodebuild -project Speedate.xcodeproj -scheme Speedate -derivedDataPath build/DerivedData build -quiet
mkdir -p evidence/apple-check
rm -f evidence/apple-check/report.txt
open -n -W --stdout "$PWD/evidence/apple-check/run.log" --stderr "$PWD/evidence/apple-check/run.log" \
  build/DerivedData/Build/Products/Debug/Speedate.app --args --apple-check "$PWD/evidence/apple-check"
cat evidence/apple-check/report.txt
grep -q "^RESULT all Apple Calendar checks passed" evidence/apple-check/report.txt
