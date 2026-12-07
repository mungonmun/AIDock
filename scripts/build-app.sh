#!/bin/bash
# Builds the AIDock.app bundle: compile, render the icon, package, copy translations, sign.
# Usage: scripts/build-app.sh [debug|release]   (default: release)
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
APP="build/AIDock.app"

swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/AIDock"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AIDock"
cp Support/Info.plist "$APP/Contents/Info.plist"

# Translations: English is the base language (keys are English text), Turkish in tr.lproj.
cp -R Support/Localization/*.lproj "$APP/Contents/Resources/"

# Icon shown in the Dock while the app is not running: rendered by the app itself.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
"$BIN" --render-icon "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# Signing + Hardened Runtime. Entitlements: Apple Events (browser tab), calendar.
# Default: the fixed "AIDock Local Signing" certificate if present (keeps the Accessibility grant
# across builds), otherwise ad-hoc. Another identity:
#   CODESIGN_IDENTITY="Developer ID Application: ..." scripts/build-app.sh
if [ -z "${CODESIGN_IDENTITY:-}" ]; then
    if security find-identity -v -p codesigning | grep -q "AIDock Local Signing"; then
        CODESIGN_IDENTITY="AIDock Local Signing"
    else
        CODESIGN_IDENTITY="-"
    fi
fi
codesign --force --options runtime --entitlements Support/AIDock.entitlements \
    --sign "$CODESIGN_IDENTITY" "$APP"

echo "Built: $APP"
