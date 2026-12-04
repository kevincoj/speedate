#!/bin/zsh
# Real native editing UI, fictional events, no calendar access or saves.
# Keep keyboard/mouse idle while recording; do not run app checks concurrently.
set -e
cd "$(dirname "$0")/.."
out="$PWD/evidence/editing-demo/final"
mkdir -p "$out"
xcodebuild -project Speedate.xcodeproj -scheme Speedate -derivedDataPath build/DerivedData build -quiet
open -n -W --stdout "$out/run.log" --stderr "$out/run.log" \
  build/DerivedData/Build/Products/Debug/Speedate.app --args --demo "$out" --editing-demo
cat "$out/report.txt"
grep -q '^RESULT every scene came out as written' "$out/report.txt"
