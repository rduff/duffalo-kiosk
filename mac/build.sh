#!/bin/bash
# Builds "Duffalo Kiosk.app" in mac/build/.
#
#   ./build.sh            a universal (Apple silicon + Intel) build, signed ad hoc, for this Mac
#   ./build.sh --release  the same, signed with a Developer ID for others to run
#                         (SIGN_IDENTITY overrides which); release.sh then notarizes it
#
# The page's files are copied in from the repo root, so the app always shows the same page
# as the Node server.
set -euo pipefail

cd "$(dirname "$0")"
REPO=$(cd .. && pwd)
VERSION=${VERSION:-$(node -p "require('$REPO/package.json').version" 2>/dev/null || echo 0.1.0)}
BUILD=${BUILD:-$(git -C "$REPO" rev-list --count HEAD 2>/dev/null || echo 1)}
APP="build/Duffalo Kiosk.app"

RELEASE=0
[ "${1:-}" = "--release" ] && RELEASE=1

echo "==> compiling $VERSION ($BUILD)"
swift build -c release --arch arm64 --arch x86_64
BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/DuffaloKiosk

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Web/images"
cp "$BIN" "$APP/Contents/MacOS/DuffaloKiosk"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Info.plist > "$APP/Contents/Info.plist"
for f in index.html styles.css favicon.ico quotes.json; do cp "$REPO/$f" "$APP/Contents/Resources/Web/"; done
cp -R "$REPO/images/icons" "$APP/Contents/Resources/Web/images/icons"
cp Icon/AppIcon.icns "$APP/Contents/Resources/"

if [ $RELEASE = 1 ]; then
  IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}
  [ -n "$IDENTITY" ] || { echo "no Developer ID Application identity in the keychain" >&2; exit 1; }
  echo "==> signing with $IDENTITY"
  codesign --force --timestamp --options runtime --entitlements DuffaloKiosk.entitlements --sign "$IDENTITY" "$APP"
else
  echo "==> signing ad hoc (this Mac only)"
  codesign --force --entitlements DuffaloKiosk.entitlements --sign - "$APP"
fi
codesign --verify --strict "$APP"
echo "==> built $(pwd)/$APP"
