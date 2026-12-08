#!/bin/sh
# Generates the Xcode project and opens it with Global.xcconfig applied to all targets.
# Quit Xcode first: the setting only reaches a freshly started Xcode.
set -e
cd "$(dirname "$0")"
command -v xcodegen >/dev/null || { echo "Install XcodeGen first: brew install xcodegen"; exit 1; }
xcodegen generate
XCODE_XCCONFIG_FILE="$PWD/Global.xcconfig" "$(xcode-select -p)/../MacOS/Xcode" "$PWD/Intonator.xcodeproj" >/dev/null 2>&1 &
