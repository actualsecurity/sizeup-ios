#!/bin/sh
# Builds the app and opens it in its own simulated iPhone, reading a hub on this Mac (README, "Run it").
#   Tools/run.sh [hub port, default 8090]
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
name="sizeup iPhone"
udid() { xcrun simctl list devices available 2>/dev/null | sed -n "s/^ *$name.*(\([0-9A-F-]\{36\}\)).*/\1/p" | head -1; }
[ -n "$(udid)" ] || xcrun simctl create "$name" "iPhone 17 Pro" >/dev/null
phone=$(udid)
curl -sf -m 3 "http://127.0.0.1:${1:-8090}/healthz" >/dev/null || echo "no hub on port ${1:-8090} yet: the app will say so (README, \"Run it\")"
xcodebuild -quiet -project Sizeup.xcodeproj -scheme Sizeup -destination "id=$phone" -derivedDataPath .build/xcode \
    -skipPackagePluginValidation build
xcrun simctl bootstatus "$phone" -b >/dev/null
# the window the simulated phones are in: Device Hub since Xcode 27, Simulator before
open "$DEVELOPER_DIR/../Applications/DeviceHub.app" 2>/dev/null || open "$DEVELOPER_DIR/Applications/Simulator.app"
app=.build/xcode/Build/Products/Debug-iphonesimulator/Sizeup.app
xcrun simctl install "$phone" "$app"
SIMCTL_CHILD_SIZEUP_HUB="http://127.0.0.1:${1:-8090}" xcrun simctl launch --terminate-running-process "$phone" "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
