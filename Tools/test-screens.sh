#!/bin/sh
# The screen tests, in the app's own simulated iPhone. They bring their own hub: nothing else has to run.
#   Tools/test-screens.sh [a test's name ...]
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
name="sizeup iPhone"
udid() { xcrun simctl list devices available 2>/dev/null | sed -n "s/^ *$name.*(\([0-9A-F-]\{36\}\)).*/\1/p" | head -1; }
[ -n "$(udid)" ] || xcrun simctl create "$name" "iPhone 17 Pro" >/dev/null
phone=$(udid)
for test in "$@"; do set -- "$@" "-only-testing:ScreenTests/ScreenTests/$test"; shift; done
exec xcodebuild test -quiet -project Sizeup.xcodeproj -scheme Sizeup -destination "id=$phone" -derivedDataPath .build/xcode \
    -skipPackagePluginValidation "$@"
