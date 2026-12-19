#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DEV="${DEVELOPER_DIR:-$(xcode-select -p)}"
ICTOOL="$(dirname "$DEV")/Applications/Icon Composer.app/Contents/Executables/ictool"

[[ -d "$ROOT/AppIcon.icon" ]] || { echo "缺少 AppIcon.icon" >&2; exit 1; }
[[ -x "$ICTOOL" ]] || { echo "缺少 Icon Composer 的 ictool：$ICTOOL" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/automation-commands-icon.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

xcrun actool --compile "$TMP" --platform macosx \
  --minimum-deployment-target 27.2 --output-format human-readable-text \
  --output-partial-info-plist "$TMP/partial-info.plist" \
  --app-icon AppIcon "$ROOT/AppIcon.icon"
cp "$TMP/Assets.car" "$ROOT/AppIcon.car"
cp "$TMP/AppIcon.icns" "$ROOT/AppIcon.icns"

"$ICTOOL" "$ROOT/AppIcon.icon" --export-image --output-file "$TMP/icon-1024.png" \
  --platform macOS --rendition Default --width 1024 --height 1024 --scale 1 \
  --design-generation 27 >/dev/null
sips -Z 512 "$TMP/icon-1024.png" --out "$ROOT/icon.png" >/dev/null

echo "已重建 AppIcon.car、AppIcon.icns、icon.png"
