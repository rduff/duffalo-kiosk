#!/bin/bash
# Builds a release for others to download: mac/build/Duffalo-Kiosk-<version>.dmg, signed with
# your Developer ID and notarized by Apple, so it opens without warnings on any Mac.
#
#   ./release.sh
#
# Once, beforehand, store your notarization credentials in the keychain (an app-specific
# password from account.apple.com, and your team ID from developer.apple.com):
#
#   xcrun notarytool store-credentials duffalo-kiosk --apple-id you@example.com --team-id TEAMID
#
# NOTARY_PROFILE names a different keychain profile; the version comes from package.json.
set -euo pipefail

cd "$(dirname "$0")"
PROFILE=${NOTARY_PROFILE:-duffalo-kiosk}
APP="build/Duffalo Kiosk.app"

# Fail early, before a long build, if the credentials aren't there.
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || {
  echo "no notarization credentials in the keychain profile \"$PROFILE\"; see the top of this script" >&2
  exit 1
}

./build.sh --release
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
IDENTITY=$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application:.*\)$/\1/p' | head -1)
DMG="build/Duffalo-Kiosk-$VERSION.dmg"

# Sends a file to Apple and waits; stops with Apple's log if it isn't accepted.
notarize() {
  echo "==> notarizing $(basename "$1") (this takes a few minutes)"
  local result id status
  result=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json)
  id=$(echo "$result" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id", ""))')
  status=$(echo "$result" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status", ""))')
  if [ "$status" != "Accepted" ]; then
    echo "notarization ended with \"$status\"; Apple's log follows" >&2
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2
    exit 1
  fi
}

# The app first, so its own ticket is stapled to it and it opens even on a Mac that's offline.
ditto -c -k --keepParent "$APP" build/notarize.zip
notarize build/notarize.zip
rm build/notarize.zip
xcrun stapler staple "$APP"

echo "==> packaging $DMG"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Duffalo Kiosk" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
rm -rf "$STAGE"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

echo "==> checking it as Gatekeeper will"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
spctl --assess --type execute --verbose "$APP"
echo
echo "Built $DMG"
shasum -a 256 "$DMG"
