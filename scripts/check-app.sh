#!/bin/zsh
# Builds the app and runs its self-check (opens Settings for a moment, measures it, quits).
cd "$(dirname "$0")/.." || exit 2
xcodebuild -project Speedate.xcodeproj -scheme Speedate -configuration Debug -derivedDataPath build/DerivedData \
  -allowProvisioningUpdates ${=SPEEDATE_XCODEBUILD_FLAGS:-} build > build/last-build.log 2>&1 || { echo "App build FAILED (see build/last-build.log)"; exit 1; }
"build/DerivedData/Build/Products/Debug/Speedate.app/Contents/MacOS/Speedate" --self-check
