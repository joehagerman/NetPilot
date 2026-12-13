#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SWIFT_DIR="$ROOT_DIR/swift_src"
BUILD_DIR="$ROOT_DIR/build"
VERSION="${VERSION:-4.0.0}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-Developer ID Application: Joseph Hagerman (89T293W2TW)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-notary-profile}"

APP_BUNDLE="$BUILD_DIR/NetPilot.app"
DMG_PATH="$BUILD_DIR/NetPilot-v${VERSION}-macOS.dmg"
ZIP_PATH="$BUILD_DIR/NetPilot-v${VERSION}-macOS.zip"

echo "[*] Building arm64 release binaries (NetPilotApp, netpilot, netpilot-mcp)..."
cd "$SWIFT_DIR"
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

echo "[*] Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE" "$DMG_PATH" "$ZIP_PATH"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/NetPilotApp" "$APP_BUNDLE/Contents/MacOS/NetPilot"
cp "$BIN_DIR/netpilot" "$APP_BUNDLE/Contents/MacOS/netpilot-cli"
cp "$BIN_DIR/netpilot-mcp" "$APP_BUNDLE/Contents/MacOS/netpilot-mcp"

cat << "PLIST" > "$APP_BUNDLE/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>NetPilot</string>
    <key>CFBundleIdentifier</key>
    <string>computer.netpilot.app</string>
    <key>CFBundleName</key>
    <string>NetPilot</string>
    <key>CFBundleDisplayName</key>
    <string>NetPilot</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>4.0.0</string>
    <key>CFBundleVersion</key>
    <string>400</string>
    <key>LSArchitecturePriority</key>
    <array>
        <string>arm64</string>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>NetPilot uses location access to read the active Wi-Fi SSID and nearby network details on macOS.</string>
    <key>LSUIElement</key>
    <false/>
</dict>
</plist>
PLIST
cp "$ROOT_DIR/optimization_library.json" "$APP_BUNDLE/Contents/Resources/optimization_library.json"
cp "$ROOT_DIR/afm_prompts.json" "$APP_BUNDLE/Contents/Resources/afm_prompts.json"
if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

STAGING_APP="/tmp/NetPilot-release-staging.app"
rm -rf "$STAGING_APP"
ditto --norsrc "$APP_BUNDLE" "$STAGING_APP"
xattr -cr "$STAGING_APP"

echo "[*] Signing nested binaries inside-out with: $SIGNING_IDENTITY"
codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$STAGING_APP/Contents/MacOS/netpilot-cli"
codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$STAGING_APP/Contents/MacOS/netpilot-mcp"

echo "[*] Signing $STAGING_APP with hardened runtime + entitlements..."
codesign --force --options runtime --timestamp \
  --entitlements "$SWIFT_DIR/NetPilot.entitlements" \
  --sign "$SIGNING_IDENTITY" "$STAGING_APP"

rm -rf "$APP_BUNDLE"
ditto --norsrc "$STAGING_APP" "$APP_BUNDLE"
xattr -cr "$APP_BUNDLE"

echo "[*] Creating and signing DMG: $DMG_PATH..."
hdiutil create -volname "NetPilot" -srcfolder "$STAGING_APP" -ov -format UDZO "$DMG_PATH"
codesign --force --timestamp --sign "$SIGNING_IDENTITY" "$DMG_PATH"

echo "[*] Submitting $DMG_PATH for Apple notarization (profile: $NOTARY_PROFILE)..."
SUBMIT_OUT="$(xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1)" || {
  echo "$SUBMIT_OUT"
  SUB_ID="$(echo "$SUBMIT_OUT" | awk '/id:/{print $2; exit}')"
  if [ -n "${SUB_ID:-}" ]; then
    echo "[!] Fetching notarization log for $SUB_ID..."
    xcrun notarytool log "$SUB_ID" --keychain-profile "$NOTARY_PROFILE" || true
  fi
  exit 1
}
echo "$SUBMIT_OUT"

echo "[*] Stapling notarization ticket to DMG and App..."
xcrun stapler staple "$DMG_PATH"
xcrun stapler staple "$APP_BUNDLE"

echo "[*] Creating notarized ZIP archive: $ZIP_PATH..."
ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "[*] Running final verification checks..."
codesign --verify --strict --verbose=2 "$APP_BUNDLE/Contents/MacOS/netpilot-cli"
codesign --verify --strict --verbose=2 "$APP_BUNDLE/Contents/MacOS/netpilot-mcp"
codesign --verify --strict --verbose=2 "$APP_BUNDLE"
xcrun stapler validate "$APP_BUNDLE"
xcrun stapler validate "$DMG_PATH"
spctl --assess --type execute -vv "$APP_BUNDLE"
spctl --assess --type open --context context:primary-signature -vv "$DMG_PATH"

echo "[✓] Release artifacts ready:"
echo "    - $DMG_PATH"
echo "    - $ZIP_PATH"
