#!/usr/bin/env bash
# Build, package, hash, sign, and verify a Universal macOS release of Weather Wallpaper.
#
# Usage:
#   Scripts/release.sh                      # Builds Release via xcodebuild, then packages & signs into dist/
#   Scripts/release.sh /path/to/App.app     # Packages & signs an existing built Weather Wallpaper.app into dist/
#
# Environment:
#   WEATHER_WALLPAPER_SIGNING_KEY  Optional path to Ed25519 private key (default: ~/.config/weather-wallpaper/release-ed25519.key)

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
KEY_PATH="${WEATHER_WALLPAPER_SIGNING_KEY:-$HOME/.config/weather-wallpaper/release-ed25519.key}"

if [[ $# -ge 1 ]]; then
  APP_PATH="$1"
else
  echo "Building Universal Release Weather Wallpaper.app..."
  xcodebuild -project "$ROOT_DIR/WeatherWallpaper.xcodeproj" \
    -scheme WeatherWallpaper \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    build
  BUILD_DIR="$(xcodebuild -project "$ROOT_DIR/WeatherWallpaper.xcodeproj" \
    -scheme WeatherWallpaper \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -showBuildSettings | awk -F ' = ' '/TARGET_BUILD_DIR = / { print $2; exit }')"
  APP_PATH="$BUILD_DIR/Weather Wallpaper.app"
fi

if [[ ! -d "$APP_PATH" ]]; then
  echo "error: App bundle not found at $APP_PATH" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Contents/Info.plist")"
if [[ "$BUNDLE_ID" != "com.weatherwallpaper.mac" ]]; then
  echo "error: Unexpected CFBundleIdentifier '$BUNDLE_ID'" >&2
  exit 1
fi

codesign --verify --deep --strict "$APP_PATH"

mkdir -p "$DIST_DIR"
ARCHIVE_NAME="WeatherWallpaper-${VERSION}.zip"
ARCHIVE_PATH="$DIST_DIR/$ARCHIVE_NAME"
SIG_PATH="$DIST_DIR/${ARCHIVE_NAME}.sig"
CHECKSUMS_PATH="$DIST_DIR/SHA256SUMS.txt"

rm -f "$ARCHIVE_PATH" "$SIG_PATH" "$CHECKSUMS_PATH"
ditto -c -k --keepParent --norsrc "$APP_PATH" "$ARCHIVE_PATH"

(cd "$DIST_DIR" && shasum -a 256 "$ARCHIVE_NAME" > SHA256SUMS.txt)

swift "$ROOT_DIR/Scripts/sign-release.swift" sign "$ARCHIVE_PATH" \
  --key-path "$KEY_PATH" \
  --output "$SIG_PATH"

EMBEDDED_PUBKEY="$(sed -nE 's/.*embeddedEd25519PublicKeyBase64: String\? = "([^"]+)".*/\1/p' \
  "$ROOT_DIR/Sources/WeatherWallpaper/Services/Updater/UpdatePolicy.swift" | head -n 1)"

if [[ -z "$EMBEDDED_PUBKEY" ]]; then
  echo "error: UpdatePolicy.embeddedEd25519PublicKeyBase64 is not set!" >&2
  exit 1
fi

swift "$ROOT_DIR/Scripts/sign-release.swift" verify "$ARCHIVE_PATH" "$SIG_PATH" --public-key "$EMBEDDED_PUBKEY"

echo ""
echo "Release artifacts ready in $DIST_DIR:"
ls -lh "$ARCHIVE_PATH" "$SIG_PATH" "$CHECKSUMS_PATH"
cat "$CHECKSUMS_PATH"
