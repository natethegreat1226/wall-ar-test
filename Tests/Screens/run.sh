#!/bin/bash
# Takes pictures of the app's screens in the iPhone simulator, and prints them
# in the build log as text (base64). Needs a Mac with Xcode, after "./make-project.sh".
set -e
cd "$(dirname "$0")/../.."

phone=$(xcrun simctl list devices available | grep -m1 -E "iPhone 1[67] \(" | grep -oE "[0-9A-F-]{36}")
echo "phone $phone"
xcrun simctl boot "$phone" || true

xcodebuild build -project WallARTest.xcodeproj -scheme Screens -destination "id=$phone" \
  -derivedDataPath build-screens CODE_SIGNING_ALLOWED=NO > screens.log 2>&1 \
  || { grep -E "error:" screens.log | sort -u; exit 1; }

echo "built at $(date)"
xcrun simctl bootstatus "$phone" | tail -1
echo "started at $(date)"
xcrun simctl install "$phone" build-screens/Build/Products/Debug-iphonesimulator/Screens.app

for screen in guide start surface paper "paper lens" "surface table" "surface position" "scan" "scan holding" "scan developer" "scan holding adjust" adjust "adjust photo" position developer "developer shared" recorded; do
  xcrun simctl launch --terminate-running-process "$phone" com.traceoverlay.screens $screen > /dev/null
  sleep 4
  xcrun simctl io "$phone" screenshot --type=jpeg screen.jpg > /dev/null 2>&1
  echo "SCREEN $screen"
  base64 -b 3000 -i screen.jpg | sed 's/^/PICTURE /'
done
