#!/bin/sh
# Packs the release-built Cherry executable into a real .app bundle.
#
#   scripts/make_app.sh                       # dev build (the daily one)
#   scripts/make_app.sh --install             # and put it in /Applications
#   scripts/make_app.sh --production 0.2.7    # release app + dmg
#
# Two modes (owner 2026-12-17). Dev (the default, also `--dev`): the version
# comes from the last git tag and the bundle is stamped `CHERRYDevBuild` — the
# app shows its DEV mark instead of the update arrow. Production
# (`--production`, needs an explicit version): no dev mark, and the dmg is
# built after the app. Zip, appcast and the GitHub release stay in
# `scripts/release.sh` / `scripts/ship.sh`, which call this with --production.
#
# Versioning:
#   CHERRY_VERSION=0.2.2 CHERRY_BUILD=20202 scripts/make_app.sh
# `CHERRY_BUILD` defaults to the semver as a monotonic integer: 0.2.2 -> 20202.
# Sparkle compares CFBundleVersion as a version, so every release must raise it.
#
# Result: dist/Cherry.app (arm64, release). The bundle is
# required for UNUserNotificationCenter (menu-bar notifications, phase 4c),
# for a stable bundle id, and for Sparkle auto-updates.
set -e
cd "$(dirname "$0")/.."

APP_NAME="Cherry"
BIN_NAME="Cherry"   # SwiftPM product name
BUNDLE_ID="com.viktor.cherry"
# Two modes: dev (the default) and production. `--production` needs an
# explicit version — a release must never silently take the last git tag's
# version, which is what a dev build does.
MODE="dev"
VERSION_ARG=""
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --production) MODE="production" ;;
    --dev) MODE="dev" ;;
    --install) INSTALL=1 ;;
    *) VERSION_ARG="$arg" ;;
  esac
done

if [ "$MODE" = "production" ]; then
  VERSION="${CHERRY_VERSION:-${YATT_VERSION:-${VERSION_ARG:-}}}"
  if [ -z "$VERSION" ]; then
    echo "error: --production needs a version: scripts/make_app.sh --production 0.2.7" >&2
    exit 1
  fi
  DEV_PLIST="<key>CHERRYDevBuild</key>
	<false/>"
else
  VERSION="${VERSION_ARG:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')}"
  DEV_PLIST="<key>CHERRYDevBuild</key>
	<true/>"
fi
VERSION="${VERSION:-0.2.1}"
# The dev mark rides with the mode (owner 2026-12-17): the app swaps the
# update arrow for a small «DEV» only over a dev build.
BUILD="${CHERRY_BUILD:-${YATT_BUILD:-$(echo "$VERSION" | awk -F. '{ printf "%d", ($1 + 0) * 10000 + ($2 + 0) * 100 + ($3 + 0) }')}}"
APP="dist/${APP_NAME}.app"

# Sparkle (https://sparkle-project.org). The EdDSA public key is safe to
# commit; the private key lives in the developer's login Keychain and is used
# only by `generate_appcast` / `sign_update` from `scripts/release.sh`.
SPARKLE_PUBLIC_KEY="8JWXpTfocFcQXdZdkd2Bjzsc8LPc8+VMfdSXmlW1WDI="
SPARKLE_FEED_URL="https://github.com/victorpapou/Cherry/releases/latest/download/appcast.xml"
SPARKLE_FRAMEWORK="swift/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"

if [ ! -d "$SPARKLE_FRAMEWORK" ]; then
  echo "==> resolving Sparkle"
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
    swift package --package-path swift resolve
fi

echo "==> swift build -c release (${VERSION}, build ${BUILD})"
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  swift build --package-path swift -c release \
  -Xlinker -dead_strip

BIN="swift/.build/release/${BIN_NAME}"

echo "==> assembling ${APP}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key>
	<string>${APP_NAME}</string>
	<key>CFBundleDisplayName</key>
	<string>${APP_NAME}</string>
	<key>CFBundleIdentifier</key>
	<string>${BUNDLE_ID}</string>
	<key>CFBundleExecutable</key>
	<string>${APP_NAME}</string>
	<key>CFBundleIconFile</key>
	<string>Cherry</string>
	<key>CFBundleIconName</key>
	<string>Cherry</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${BUILD}</string>
	<key>LSMinimumSystemVersion</key>
	<string>26.0</string>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.productivity</string>
	<key>SUFeedURL</key>
	<string>${SPARKLE_FEED_URL}</string>
	<key>SUPublicEDKey</key>
	<string>${SPARKLE_PUBLIC_KEY}</string>
	${DEV_PLIST}
	<key>SUEnableAutomaticChecks</key>
	<true/>
	<key>SUScheduledCheckInterval</key>
	<integer>86400</integer>
</dict>
</plist>
PLIST

cp assets/Cherry.icns assets/Assets.car assets/AppIconLight.png assets/AppIconDark.png assets/AppIconYellow.png assets/AppIconBasket.png "$APP/Contents/Resources/"

# Our own SF Symbols (the drag handle) live in CherryUI's resource bundle.
cp -R swift/.build/release/Cherry_CherryUI.bundle "$APP/Contents/Resources/"

# Preserve the framework's symlinks: a followed symlink breaks its signature.
ditto "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/Sparkle.framework"

echo "==> stripping local symbols"
cp "$BIN" "$APP/Contents/MacOS/${APP_NAME}"
strip -x "$APP/Contents/MacOS/${APP_NAME}"

# A stable identity: TCC ties granted permissions to the designated
# requirement, and an ad-hoc one is the build's cdhash, so every update lost
# them. The free «Apple Development» certificate keeps it constant (not
# notarized; Sparkle still authenticates updates by EdDSA). Production
# refuses to fall back to ad-hoc.
if [ -n "${CHERRY_SIGN_IDENTITY:-}" ]; then
  IDENTITY="$CHERRY_SIGN_IDENTITY"
elif [ -n "${YATT_SIGN_IDENTITY:-}" ]; then
  IDENTITY="$YATT_SIGN_IDENTITY"
else
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null |
    sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)"
fi
IDENTITY="${IDENTITY:--}"
if [ "$IDENTITY" = "-" ] && [ "$MODE" = "production" ]; then
  echo "error: no Apple Development certificate; a release must not be ad-hoc signed" >&2
  exit 1
fi
echo "==> signing ($IDENTITY)"
# Inside-out: the XPC services and helpers first, then the framework and app.
# `--deep` on the app repeats this for safety, but signing nested code first
# keeps the framework's own seal valid.
SPARKLE_B="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
if [ -d "$SPARKLE_B" ]; then
  for xpc in "$SPARKLE_B/XPCServices/"*.xpc; do
    [ -e "$xpc" ] && codesign --force --sign "$IDENTITY" "$xpc"
  done
  [ -e "$SPARKLE_B/Autoupdate" ] && codesign --force --sign "$IDENTITY" "$SPARKLE_B/Autoupdate"
  [ -e "$SPARKLE_B/Updater.app" ] && codesign --force --deep --sign "$IDENTITY" "$SPARKLE_B/Updater.app"
  codesign --force --sign "$IDENTITY" "$APP/Contents/Frameworks/Sparkle.framework"
fi
codesign --force --deep --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"

echo "==> sizes"
du -sh "$APP" | awk '{print "app:  " $1}'
ls -lh "$APP/Contents/MacOS/${APP_NAME}" | awk '{print "bin:  " $5}'

if [ "$INSTALL" = "1" ]; then
  echo "==> installing /Applications/${APP_NAME}.app"
  pkill -x "$APP_NAME" || true
  pkill -x Yatt || true
  sleep 1
  rm -rf "/Applications/Yatt.app"   # the app was called Yatt before the rename
  rm -rf "/Applications/${APP_NAME}.app"
  ditto "$APP" "/Applications/${APP_NAME}.app"
  open "/Applications/${APP_NAME}.app"
fi

# Production ships a first-install dmg next to the app (owner 2026-12-17);
# the zip, appcast and the GitHub release are release.sh's work.
if [ "$MODE" = "production" ]; then
  ./scripts/make_dmg.sh "$VERSION"
fi
