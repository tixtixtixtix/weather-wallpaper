#!/usr/bin/env bash
# Build, package, EdDSA-sign, and update the multi-channel signed Sparkle 2 appcast for a Universal macOS release.
#
# Usage:
#   Scripts/release.sh                      # Builds Release via xcodebuild, then packages & signs into dist/
#   Scripts/release.sh /path/to/App.app     # Packages & signs an existing built Weather Wallpaper.app into dist/
#
# Environment:
#   WEATHER_WALLPAPER_SIGNING_KEY  Optional path to Ed25519 private key (default: ~/.config/weather-wallpaper/release-ed25519.key)
#   SPARKLE_CHANNEL                Optional Sparkle channel (e.g. "beta" for prereleases; auto-set if version contains "-")
#   SPARKLE_NOTES_FILE             Optional Markdown release notes file embedded inline in the signed appcast

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
REPO_APPCAST="$ROOT_DIR/appcast.xml"
KEY_PATH="${WEATHER_WALLPAPER_SIGNING_KEY:-$HOME/.config/weather-wallpaper/release-ed25519.key}"

if [[ $# -ge 1 ]]; then
  APP_PATH="$1"
else
  echo "Building Universal Release Weather Wallpaper.app..."
  /usr/bin/xcodebuild -project "$ROOT_DIR/WeatherWallpaper.xcodeproj" \
    -scheme WeatherWallpaper \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    build
  BUILD_DIR="$(/usr/bin/xcodebuild -project "$ROOT_DIR/WeatherWallpaper.xcodeproj" \
    -scheme WeatherWallpaper \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -showBuildSettings | /usr/bin/awk -F ' = ' '/TARGET_BUILD_DIR = / { print $2; exit }')"
  APP_PATH="$BUILD_DIR/Weather Wallpaper.app"
fi

if [[ ! -d "$APP_PATH" ]]; then
  echo "error: App bundle not found at $APP_PATH" >&2
  exit 1
fi

INFO_PLIST="$APP_PATH/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"
BUILD_NUMBER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO_PLIST")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO_PLIST")"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO_PLIST")"
PUBLIC_ED_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$INFO_PLIST")"

if [[ "$BUNDLE_ID" != "com.weatherwallpaper.mac" ]]; then
  echo "error: Unexpected CFBundleIdentifier '$BUNDLE_ID'" >&2
  exit 1
fi

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "error: Invalid CFBundleShortVersionString '$VERSION' (expected strict SemVer)" >&2
  exit 1
fi

if [[ ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
  echo "error: Invalid CFBundleVersion '$BUILD_NUMBER' (expected digits only)" >&2
  exit 1
fi

if [[ ! "$MIN_OS" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "error: Invalid LSMinimumSystemVersion '$MIN_OS'" >&2
  exit 1
fi

if [[ -z "$PUBLIC_ED_KEY" ]]; then
  echo "error: SUPublicEDKey is missing from $INFO_PLIST" >&2
  exit 1
fi

/usr/bin/codesign --verify --deep --strict "$APP_PATH"

ENTITLEMENTS_XML="$(/usr/bin/codesign -d --entitlements - --xml "$APP_PATH" 2>/dev/null || true)"
if [[ -n "$ENTITLEMENTS_XML" ]]; then
  GET_TASK_ALLOW="$(printf '%s' "$ENTITLEMENTS_XML" | /usr/bin/plutil -extract 'com\.apple\.security\.get-task-allow' raw - 2>/dev/null || true)"
  if [[ "$GET_TASK_ALLOW" == "true" ]]; then
    echo "error: Refusing to package/sign a bundle with com.apple.security.get-task-allow=true" >&2
    exit 1
  fi
fi

mkdir -p "$DIST_DIR"
ARCHIVE_NAME="WeatherWallpaper-${VERSION}.zip"
ARCHIVE_PATH="$DIST_DIR/$ARCHIVE_NAME"
APPCAST_PATH="$DIST_DIR/appcast.xml"
CHECKSUMS_PATH="$DIST_DIR/SHA256SUMS.txt"

rm -f "$ARCHIVE_PATH" "$APPCAST_PATH" "$CHECKSUMS_PATH"
/usr/bin/ditto -c -k --keepParent --norsrc "$APP_PATH" "$ARCHIVE_PATH"

(cd "$DIST_DIR" && /usr/bin/shasum -a 256 "$ARCHIVE_NAME" > SHA256SUMS.txt)

EXTRA_ARGS=()
CHANNEL="${SPARKLE_CHANNEL:-}"
if [[ -z "$CHANNEL" && "$VERSION" == *-* ]]; then
  CHANNEL="beta"
fi
if [[ -n "$CHANNEL" ]]; then
  if [[ ! "$CHANNEL" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "error: Invalid SPARKLE_CHANNEL '$CHANNEL'" >&2
    exit 1
  fi
  EXTRA_ARGS+=(--channel "$CHANNEL")
fi
if [[ -n "${SPARKLE_NOTES_FILE:-}" ]]; then
  EXTRA_ARGS+=(--notes-file "$SPARKLE_NOTES_FILE")
fi
if [[ -f "$REPO_APPCAST" ]]; then
  EXTRA_ARGS+=(--merge "$REPO_APPCAST")
fi

/usr/bin/swift "$ROOT_DIR/Scripts/sign-release.swift" appcast "$ARCHIVE_PATH" \
  --short-version "$VERSION" \
  --build "$BUILD_NUMBER" \
  --min-os "$MIN_OS" \
  "${EXTRA_ARGS[@]}" \
  --key-path "$KEY_PATH" \
  --verify-public-key "$PUBLIC_ED_KEY" \
  --output "$APPCAST_PATH"

/usr/bin/swift "$ROOT_DIR/Scripts/sign-release.swift" verify-appcast "$APPCAST_PATH" \
  --public-key "$PUBLIC_ED_KEY"

cp "$APPCAST_PATH" "$REPO_APPCAST"

echo ""
echo "Sparkle release artifacts ready:"
ls -lh "$ARCHIVE_PATH" "$APPCAST_PATH" "$CHECKSUMS_PATH" "$REPO_APPCAST"
cat "$CHECKSUMS_PATH"
echo ""
echo "Next steps:"
echo "  1. Upload $ARCHIVE_PATH to GitHub Release v${VERSION} (mark as Pre-release if on the beta channel)."
echo "  2. Commit and push the updated appcast.xml to main."
