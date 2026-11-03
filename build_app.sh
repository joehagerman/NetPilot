#!/usr/bin/env bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR/swift_src"

echo "[*] Building universal release binaries..."
swift build -c release --arch arm64 --arch x86_64

APP_DIR="$DIR/build/NetPilot.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS" "$RESOURCES"
cp .build/release/NetPilotApp "$MACOS/NetPilot"
chmod +x "$MACOS/NetPilot"

if [ -f "$DIR/Resources/AppIcon.icns" ]; then
    cp "$DIR/Resources/AppIcon.icns" "$RESOURCES/"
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
    <string>3.2.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>LSUIElement</key>
    <false/>
</dict>
</plist>
PLIST

xattr -cr "$APP_DIR"
codesign --force --deep -s - "$APP_DIR"
echo "[✓] NetPilot.app built successfully at $APP_DIR"
