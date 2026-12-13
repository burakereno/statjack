#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
if [[ -n "${APP_VERSION:-}" ]]; then
    [[ "$APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "${APP_BUILD_NUMBER:-}" =~ ^[0-9]+$ ]]
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" StatJack/Info.plist
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $APP_BUILD_NUMBER" StatJack/Info.plist
    /usr/libexec/PlistBuddy -c "Add :StatJackDistribution bool true" StatJack/Info.plist
fi
xcodebuild -project StatJack.xcodeproj -scheme StatJack -configuration Release \
  -destination 'platform=macOS,arch=arm64' build CODE_SIGNING_ALLOWED=NO \
  SYMROOT="$PWD/build" ARCHS=arm64
app="build/Release/StatJack.app"
xcrun swiftc -O -target arm64-apple-macos14.0 scripts/update-swap/main.swift \
  -o "$app/Contents/MacOS/StatJackSwap"
if [[ -z "${APP_VERSION:-}" ]]; then
    codesign --force --sign - "$app/Contents/MacOS/StatJackSwap"
    codesign --force --sign - "$app"
fi
