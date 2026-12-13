#!/bin/zsh
set -eu
cd "${0:A:h}"
output="${1:-$PWD/build/Auto Mic Mute.dmg}"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/image" "${output:h}"
./build.sh "$stage/image/Auto Mic Mute.app"
ln -s /Applications "$stage/image/Applications"
hdiutil create -quiet -volname "Auto Mic Mute" -fs HFS+ -format UDZO -srcfolder "$stage/image" "$stage/installer.dmg"
if [[ "${SIGN_IDENTITY:--}" != "-" ]]; then
  codesign --sign "$SIGN_IDENTITY" "$stage/installer.dmg"
fi
hdiutil verify -quiet "$stage/installer.dmg"
mv "$stage/installer.dmg" "$output"
