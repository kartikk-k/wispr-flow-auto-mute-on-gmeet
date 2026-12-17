#!/bin/zsh
set -eu
cd "${0:A:h}"
app="${1:-$PWD/build/Auto Mic Mute.app}"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Info.plist "$contents/Info.plist"
cp Resources/meet.js "$contents/Resources/"
swiftc -O -target "$(uname -m)-apple-macos14.4" Sources/*.swift -o "$contents/MacOS/AutoMicMute"
if [[ "${SIGN_IDENTITY:--}" == "-" ]]; then
  codesign --force --sign - "$app"
else
  codesign --force --options runtime --entitlements Release.entitlements --sign "$SIGN_IDENTITY" "$app"
fi
codesign --verify --strict "$app"
