#!/bin/zsh
# Re-records the README demo with the real app: builds Speedate, runs its hidden demo mode, and leaves in demo/
# (git-ignored): speedate-demo.mp4, the two scene videos, speedate-demo.gif, frames/ (stills to review) and report.txt.
# Needs Speedate's Screen Recording and Calendar permissions (it's launched with `open` so they apply). Don't touch
# the keyboard or mouse while it runs (~25 s). It creates a throwaway "Speedate Demo" calendar On My Mac and removes it.
set -e
cd "$(dirname "$0")/.."
xcodebuild -project Speedate.xcodeproj -scheme Speedate -derivedDataPath build/DerivedData build -quiet
mkdir -p demo
rm -rf demo/frames demo/report.txt
open -n -W --stdout "$PWD/demo/run.log" --stderr "$PWD/demo/run.log" \
  build/DerivedData/Build/Products/Debug/Speedate.app --args --demo "$PWD/demo"
cat demo/report.txt
grep -q "^RESULT every scene came out as written" demo/report.txt
