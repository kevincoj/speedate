#!/bin/zsh
# Signs the README demo into its own throwaway Google account (once). Opens Google's sign-in in the demo-only Chrome
# window (its data in demo/chrome-profile, git-ignored; your everyday Chrome isn't touched). The sign-in is kept in its
# own Keychain entry (dev.speedate.google-oauth.demo); Speedate's normal sign-in is never read or changed.
# Refuses the account Speedate normally uses. `--sign-out` removes the demo sign-in; `--reset` also wipes the demo
# Chrome window's data (its web sign-in) and starts the sign-in again.
set -e
cd "$(dirname "$0")/.."
flag=--demo-sign-in
[[ "$1" == "--sign-out" ]] && flag=--demo-sign-out
if [[ "$1" == "--reset" ]]; then
  if pgrep -f "user-data-dir=$PWD/demo/chrome-profile" >/dev/null; then
    echo "Quit the demo Chrome window first (⌘Q in that window), then run this again."; exit 1
  fi
  rm -rf demo/chrome-profile
  echo "Demo Chrome window data wiped."
fi
xcodebuild -project Speedate.xcodeproj -scheme Speedate -derivedDataPath build/DerivedData build -quiet
mkdir -p demo
rm -f demo/sign-in.txt
open -n -W --stdout "$PWD/demo/sign-in.log" --stderr "$PWD/demo/sign-in.log" \
  build/DerivedData/Build/Products/Debug/Speedate.app --args $flag "$PWD/demo"
cat demo/sign-in.txt
grep -q "^OK" demo/sign-in.txt
