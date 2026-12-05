#!/bin/sh
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
SRC_DIR="$ROOT/Design/AppIcons"
OUT_ROOT="$ROOT/Sources/WeatherWallpaper/Resources/Assets.xcassets/AppIcons"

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

count=0
for bundle in "$SRC_DIR"/*.icon; do
  if [ ! -d "$bundle" ]; then
    echo "error: no .icon bundles found in $SRC_DIR (run python3 Scripts/generate-app-icons.py first)" >&2
    exit 1
  fi

  icon="$(basename "$bundle" .icon)"
  imageset="$OUT_ROOT/$icon.imageset"
  mkdir -p "$imageset"

  "$ICTOOL" "$bundle" \
    --export-image \
    --output-file "$imageset/$icon@1x.png" \
    --platform macOS \
    --rendition Default \
    --width 192 \
    --height 192 \
    --scale 1

  "$ICTOOL" "$bundle" \
    --export-image \
    --output-file "$imageset/$icon@2x.png" \
    --platform macOS \
    --rendition Default \
    --width 192 \
    --height 192 \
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

  count=$((count + 1))
  echo "Rendered [$count] $icon"
done

echo "Rendered $count app icons into $OUT_ROOT"
