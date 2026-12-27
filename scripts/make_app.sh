#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

echo "Building MiBudsMenuBar (Release)..."
swift build -c release

APP_DIR="build/MiBudsMenuBar.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

BIN_PATH="$(swift build -c release --show-bin-path)"
cp "$BIN_PATH/MiBudsMenuBar" "$APP_DIR/Contents/MacOS/MiBudsMenuBar"
cp Info.plist "$APP_DIR/Contents/Info.plist"

if [ -d "$BIN_PATH/MiBudsMenuBar_MiBudsMenuBar.bundle" ]; then
    cp -R "$BIN_PATH/MiBudsMenuBar_MiBudsMenuBar.bundle" "$APP_DIR/Contents/Resources/"
fi
cp Sources/MiBudsMenuBar/Resources/device_catalog.json "$APP_DIR/Contents/Resources/device_catalog.json"

echo "Signing ad-hoc with Bluetooth-only Sandbox entitlements (no network)..."
codesign --force --sign - --entitlements MiBudsMenuBar.entitlements "$APP_DIR"

echo "Done! App bundle created at: $APP_DIR"
echo "You can drag it into /Applications or run: open $APP_DIR"
