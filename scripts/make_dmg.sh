#!/bin/sh
# Builds the first-install disk image from an already assembled dist/Yatt.app.
#
#   scripts/make_dmg.sh 0.2.2
#
# The dmg is for a manual first install only. Sparkle updates use the zip;
# see scripts/release.sh.
set -e
cd "$(dirname "$0")/.."

VERSION="${1:-${YATT_VERSION:-0.2.1}}"
APP="dist/Yatt.app"
DMG="dist/Yatt-${VERSION}.dmg"
STAGE="dist/dmg-stage"

if [ ! -d "$APP" ]; then
  echo "error: $APP not found; run scripts/make_app.sh first" >&2
  exit 1
fi

echo "==> staging ${DMG}"
rm -rf "$STAGE"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Yatt.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -volname "Yatt" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "==> $DMG"
ls -lh "$DMG" | awk '{print "dmg:  " $5}'
