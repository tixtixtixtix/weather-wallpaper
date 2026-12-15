#!/bin/sh
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
SRC_DIR="$ROOT/Design/SettingsIcons"
OUT_ROOT="$ROOT/Sources/WeatherWallpaper/Resources/Assets.xcassets/SettingsIcons"

if [ ! -x "$ICTOOL" ]; then
  echo "error: Apple Icon Composer ictool not found at $ICTOOL" >&2
  exit 1
fi

mkdir -p "$OUT_ROOT"
cat > "$OUT_ROOT/Contents.json" <<'EOF'
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
EOF

for icon in SettingsGeneral SettingsWeather SettingsPlayback SettingsSky SettingsNotchHaze SettingsDesktopWidget SettingsWidgetRain SettingsAbout; do
  bundle="$SRC_DIR/$icon.icon"
  if [ ! -d "$bundle" ]; then
    echo "error: missing icon bundle $bundle (run python3 Scripts/generate-settings-icons.py first)" >&2
    exit 1
  fi

  imageset="$OUT_ROOT/$icon.imageset"
  mkdir -p "$imageset"

  "$ICTOOL" "$bundle" \
    --export-image \
    --output-file "$imageset/$icon@1x.png" \
    --platform macOS \
    --rendition Default \
    --width 64 \
    --height 64 \
    --scale 1

  "$ICTOOL" "$bundle" \
    --export-image \
    --output-file "$imageset/$icon@2x.png" \
    --platform macOS \
    --rendition Default \
    --width 128 \
    --height 128 \
    --scale 2

  cat > "$imageset/Contents.json" <<EOF
{
  "images" : [
    {
      "filename" : "$icon@1x.png",
      "idiom" : "mac",
      "scale" : "1x"
    },
    {
      "filename" : "$icon@2x.png",
      "idiom" : "mac",
      "scale" : "2x"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
EOF

  echo "Rendered $icon -> $imageset"
done
