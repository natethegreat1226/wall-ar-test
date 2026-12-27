#!/bin/bash
# Downloads XcodeGen, which makes the Xcode project from project.yml.
set -e
version=2.49.1
folder=${RUNNER_TEMP:-/tmp}
curl -sSLf -o "$folder/xcodegen.zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip"
unzip -qo "$folder/xcodegen.zip" -d "$folder"
"$folder/xcodegen/bin/xcodegen" generate
