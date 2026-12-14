#!/bin/sh
# Fetches the pinned Sparkle distribution tools (generate_keys,
# generate_appcast, sign_update, BinaryDelta) into tools/sparkle.
#
#   scripts/fetch_sparkle_tools.sh
#
# The tools are not committed; the private EdDSA key never leaves the
# developer's login Keychain.
set -e
cd "$(dirname "$0")/.."

VERSION="${SPARKLE_VERSION:-2.11.0}"
DEST="tools/sparkle"
TARBALL="Sparkle-${VERSION}.tar.xz"
URL="https://github.com/sparkle-project/Sparkle/releases/download/${VERSION}/${TARBALL}"

if [ -x "$DEST/bin/generate_appcast" ]; then
  echo "==> Sparkle tools already in $DEST"
  exit 0
fi

echo "==> downloading Sparkle ${VERSION} tools"
mkdir -p "$DEST"
curl -fsSL "$URL" -o "$DEST/$TARBALL"
tar -xJf "$DEST/$TARBALL" -C "$DEST" --strip-components=1 \
  bin LICENSE CHANGELOG SampleAppcast.xml
rm -f "$DEST/$TARBALL"

test -x "$DEST/bin/generate_appcast"
test -x "$DEST/bin/generate_keys"
test -x "$DEST/bin/sign_update"
echo "==> tools in $DEST/bin"
