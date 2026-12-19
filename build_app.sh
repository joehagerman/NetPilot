#!/usr/bin/env bash
set -euo pipefail
export COPYFILE_DISABLE=1

HOST_ARCH="$(uname -m)"
if [ "$HOST_ARCH" != "arm64" ]; then
    echo "[!] NetPilot requires Apple Silicon (arm64 / M-series). Detected: $HOST_ARCH" >&2
    exit 1
fi

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR/swift_src"

echo "[*] Building arm64 release binaries (NetPilotApp, netpilot, netpilot-mcp)..."
swift build -c release --arch arm64

APP_DIR="$DIR/build/NetPilot.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS" "$RESOURCES"
cp .build/release/NetPilotApp "$MACOS/NetPilot"
cp .build/release/netpilot-mcp "$MACOS/netpilot-mcp"
chmod +x "$MACOS/NetPilot" "$MACOS/netpilot-mcp"

cp .build/release/netpilot "$DIR/build/netpilot"
cp .build/release/netpilot-mcp "$DIR/build/netpilot-mcp"
chmod +x "$DIR/build/netpilot" "$DIR/build/netpilot-mcp"

if [ -f "$DIR/Resources/AppIcon.icns" ]; then
    cp "$DIR/Resources/AppIcon.icns" "$RESOURCES/"
fi
if [ -f "$DIR/afm_prompts.json" ]; then
    cp "$DIR/afm_prompts.json" "$RESOURCES/"
fi
if [ -f "$DIR/optimization_library.json" ]; then
    cp "$DIR/optimization_library.json" "$RESOURCES/"
fi

cat << "PLIST" > "$CONTENTS/Info.plist"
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
    <key>NSLocationUsageDescription</key>
    <string>NetPilot uses Location Services to display your active Wi-Fi network name (SSID) and scan nearby Wi-Fi networks on macOS.</string>
    <key>NSLocationWhenInUseUsageDescription</key>
    <string>NetPilot uses Location Services to display your active Wi-Fi network name (SSID) and scan nearby Wi-Fi networks on macOS.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>NetPilot checks local gateway reachability and LAN responsiveness to diagnose connection issues on your Mac.</string>
    <key>LSUIElement</key>
    <false/>
</dict>
</plist>
PLIST

find "$APP_DIR" -name "._*" -delete
xattr -cr "$APP_DIR"

SIGN_ID="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
    SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | grep "Apple Development" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
fi
if [ -z "$SIGN_ID" ]; then
    SIGN_ID="-"
    echo "[!] WARNING: No 'Apple Development' signing identity found; falling back to ad-hoc '-' signature." >&2
    echo "[!] Ad-hoc signatures reset macOS TCC Location Services permissions on every rebuild." >&2
fi

STAGED_APP="/tmp/NetPilot-staging.app"
rm -rf "$STAGED_APP"
ditto --norsrc "$APP_DIR" "$STAGED_APP"
xattr -cr "$STAGED_APP"

echo "[*] Signing NetPilot.app in clean staging dir with identity: $SIGN_ID"
if [ "$SIGN_ID" = "-" ]; then
    codesign --force --entitlements "$DIR/swift_src/NetPilot.entitlements" -s - "$STAGED_APP/Contents/MacOS/netpilot-mcp"
    codesign --force --entitlements "$DIR/swift_src/NetPilot.entitlements" -s - "$STAGED_APP"
else
    codesign --force --options runtime --entitlements "$DIR/swift_src/NetPilot.entitlements" -s "$SIGN_ID" "$STAGED_APP/Contents/MacOS/netpilot-mcp"
    codesign --force --options runtime --entitlements "$DIR/swift_src/NetPilot.entitlements" -s "$SIGN_ID" "$STAGED_APP"
fi

codesign --verify --strict "$STAGED_APP"
codesign --verify --strict "$STAGED_APP/Contents/MacOS/netpilot-mcp"
rm -rf "$APP_DIR"
ditto --norsrc "$STAGED_APP" "$APP_DIR"
rm -rf "$STAGED_APP"

for BIN_NAME in netpilot netpilot-mcp; do
    STAGED_BIN="/tmp/${BIN_NAME}-staging"
    rm -f "$STAGED_BIN"
    cp "$DIR/build/$BIN_NAME" "$STAGED_BIN"
    xattr -c "$STAGED_BIN"
    if [ "$SIGN_ID" = "-" ]; then
        codesign --force --entitlements "$DIR/swift_src/NetPilot.entitlements" -s - "$STAGED_BIN"
    else
        codesign --force --options runtime --entitlements "$DIR/swift_src/NetPilot.entitlements" -s "$SIGN_ID" "$STAGED_BIN"
    fi
    codesign --verify --strict "$STAGED_BIN"
    rm -f "$DIR/build/$BIN_NAME"
    ditto --norsrc "$STAGED_BIN" "$DIR/build/$BIN_NAME"
    rm -f "$STAGED_BIN"
done

echo "[✓] NetPilot.app, netpilot, and netpilot-mcp built and verified at $DIR/build/"
