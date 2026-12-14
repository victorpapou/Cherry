#!/bin/sh
# Builds and publishes a Yatt release to GitHub Releases, and regenerates the
# appcast Sparkle reads from:
#
#   https://github.com/victorpapou/yatt/releases/latest/download/appcast.xml
#
#   scripts/release.sh 0.2.2
#
# Prerequisites (one time):
#   - `./scripts/fetch_sparkle_tools.sh`
#   - the EdDSA private key in the login Keychain (`tools/sparkle/bin/generate_keys`)
#   - `gh auth login` (or GH_TOKEN)
#
# No Developer ID certificate is used: the app is ad-hoc signed, and update
# archives are authenticated by Sparkle's EdDSA signature. First install is
# still opened manually from the dmg (right click -> Open).
set -e
cd "$(dirname "$0")/.."

VERSION="${1:-}"
if [ -z "$VERSION" ]; then
  echo "usage: scripts/release.sh <version>   e.g. 0.2.2" >&2
  exit 1
fi
BUILD="$(echo "$VERSION" | awk -F. '{ printf "%d", ($1 + 0) * 10000 + ($2 + 0) * 100 + ($3 + 0) }')"
ZIP="dist/Yatt-${VERSION}.zip"
DMG="dist/Yatt-${VERSION}.dmg"
UPDATES="dist/updates"
TOOLS="${SPARKLE_TOOLS:-tools/sparkle}"

if [ ! -x "$TOOLS/bin/generate_appcast" ]; then
  ./scripts/fetch_sparkle_tools.sh
fi

if ! gh auth status >/dev/null 2>&1; then
  echo "error: gh is not authenticated; run 'gh auth login' or set GH_TOKEN" >&2
  exit 1
fi

echo "==> build ${VERSION} (CFBundleVersion ${BUILD})"
YATT_VERSION="$VERSION" YATT_BUILD="$BUILD" ./scripts/make_app.sh
./scripts/make_dmg.sh "$VERSION"

# Sparkle updates download and replace the .app. A zip is the small, reliable
# archive for that; the dmg stays the first-install download.
echo "==> zip for Sparkle"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent dist/Yatt.app "$ZIP"

# The feed served from `releases/latest/download/appcast.xml` only needs the
# newest item. Keeping only this zip also avoids delta updates that would point
# at archives from older releases.
echo "==> appcast"
rm -rf "$UPDATES"
mkdir -p "$UPDATES"
cp "$ZIP" "$UPDATES/"
"$TOOLS/bin/generate_appcast" \
  --download-url-prefix "https://github.com/victorpapou/yatt/releases/download/v${VERSION}/" \
  "$UPDATES"
cp "$UPDATES/appcast.xml" dist/appcast.xml

echo "==> verify archive signature"
SIGNATURE="$(python3 - "$UPDATES/appcast.xml" <<'PY'
import sys
import xml.etree.ElementTree as ET

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
root = ET.parse(sys.argv[1]).getroot()
enclosure = root.find(".//enclosure")
if enclosure is None or not enclosure.get(SPARKLE + "edSignature"):
    raise SystemExit("appcast has no edSignature")
print(enclosure.get(SPARKLE + "edSignature"))
PY
)"
"$TOOLS/bin/sign_update" --verify "$ZIP" "$SIGNATURE"

echo "==> GitHub release v${VERSION}"
gh release create "v${VERSION}" \
  "$ZIP" \
  "$DMG" \
  "dist/appcast.xml" \
  --title "Yatt ${VERSION}" \
  --notes "${RELEASE_NOTES:-Yatt ${VERSION}}"

echo "==> published"
echo "    app:     https://github.com/victorpapou/yatt/releases/latest/download/appcast.xml"
echo "    dmg:     https://github.com/victorpapou/yatt/releases/download/v${VERSION}/Yatt-${VERSION}.dmg"
echo "    zip:     https://github.com/victorpapou/yatt/releases/download/v${VERSION}/Yatt-${VERSION}.zip"
