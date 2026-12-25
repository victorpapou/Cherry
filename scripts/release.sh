#!/bin/sh
# Builds and publishes a Cherry release to GitHub Releases, and regenerates the
# appcast Sparkle reads from:
#
#   https://github.com/victorpapou/Cherry/releases/latest/download/appcast.xml
#
#   scripts/release.sh 0.2.2
#
# Prerequisites (one time):
#   - `./scripts/fetch_sparkle_tools.sh`
#   - the EdDSA private key in the login Keychain (`tools/sparkle/bin/generate_keys`)
#   - `gh auth login` (or GH_TOKEN)
#
# CI (.github/workflows/release.yml): instead of the Keychain, set
# SPARKLE_EDDSA_KEY — the base64 private EdDSA key; the signing tools read it
# from the standard input via `--ed-key-file -`.
#
# No Developer ID certificate is used: the app is signed with the owner's
# «Apple Development» certificate (see make_app.sh), so releases are built on
# the owner's Mac only. Update archives are authenticated by Sparkle's EdDSA
# signature. First install is still opened manually from the dmg.
set -e
cd "$(dirname "$0")/.."

VERSION="${1:-}"
if [ -z "$VERSION" ]; then
  echo "usage: scripts/release.sh <version>   e.g. 0.2.2" >&2
  exit 1
fi
BUILD="$(echo "$VERSION" | awk -F. '{ printf "%d", ($1 + 0) * 10000 + ($2 + 0) * 100 + ($3 + 0) }')"
ZIP="dist/Cherry-${VERSION}.zip"
DMG="dist/Cherry-${VERSION}.dmg"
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
CHERRY_VERSION="$VERSION" CHERRY_BUILD="$BUILD" ./scripts/make_app.sh --production

# Sparkle updates download and replace the .app. A zip is the small, reliable
# archive for that; the dmg stays the first-install download.
echo "==> zip for Sparkle"
rm -f "$ZIP"
# The app inside the update archive is still named Yatt.app, and must stay so:
# an installed Yatt looks for that name (or its old bundle id) and rejects the
# update otherwise. The app renames itself to Cherry.app at launch (OldBundle).
rm -rf dist/zip-stage && mkdir -p dist/zip-stage
ditto dist/Cherry.app dist/zip-stage/Yatt.app
ditto -c -k --sequesterRsrc --keepParent dist/zip-stage/Yatt.app "$ZIP"
rm -rf dist/zip-stage

# The feed served from `releases/latest/download/appcast.xml` only needs the
# newest item. Keeping only this zip also avoids delta updates that would point
# at archives from older releases.
# The EdDSA private key: the login Keychain locally, or the SPARKLE_EDDSA_KEY
# secret on CI — the tools read the secret from the standard input
# (`--ed-key-file -`). Both signers (generate_appcast and sign_update --verify)
# derive the public key from it, so the pipe feeds both.
EDDSA_KEY_ARGS=""
EDDSA_KEY_STDIN=""
if [ -n "${SPARKLE_EDDSA_KEY:-}" ]; then
  echo "==> EdDSA key from SPARKLE_EDDSA_KEY"
  EDDSA_KEY_ARGS="--ed-key-file -"
  EDDSA_KEY_STDIN="$SPARKLE_EDDSA_KEY"
else
  echo "==> EdDSA key from the login Keychain"
fi

echo "==> appcast"
rm -rf "$UPDATES"
mkdir -p "$UPDATES"
cp "$ZIP" "$UPDATES/"
printf '%s\n' "$EDDSA_KEY_STDIN" | "$TOOLS/bin/generate_appcast" \
  $EDDSA_KEY_ARGS \
  --download-url-prefix "https://github.com/victorpapou/Cherry/releases/download/v${VERSION}/" \
  "$UPDATES"
# Critical release / minimum version: scripts/update_policy (or the env).
python3 -I scripts/update_policy.py "$UPDATES/appcast.xml" scripts/update_policy "$VERSION"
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
printf '%s\n' "$EDDSA_KEY_STDIN" | "$TOOLS/bin/sign_update" \
  $EDDSA_KEY_ARGS --verify "$ZIP" "$SIGNATURE"

echo "==> GitHub release v${VERSION}"
gh release create "v${VERSION}" \
  "$ZIP" \
  "$DMG" \
  "dist/appcast.xml" \
  --title "Cherry ${VERSION}" \
  --notes "${RELEASE_NOTES:-Cherry ${VERSION}}"

echo "==> published"
echo "    app:     https://github.com/victorpapou/Cherry/releases/latest/download/appcast.xml"
echo "    dmg:     https://github.com/victorpapou/Cherry/releases/download/v${VERSION}/Cherry-${VERSION}.dmg"
echo "    zip:     https://github.com/victorpapou/Cherry/releases/download/v${VERSION}/Cherry-${VERSION}.zip"
