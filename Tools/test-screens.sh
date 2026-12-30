#!/bin/sh
# The screen tests, in the app's own simulated iPhone. They bring their own hub: nothing else has to run.
#   Tools/test-screens.sh [a test's name ...]
#   Tools/test-screens.sh --large-text        the largest text sizes, once before a build goes to real phones
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
name="sizeup iPhone"
udid() { xcrun simctl list devices available 2>/dev/null | sed -n "s/^ *$name.*(\([0-9A-F-]\{36\}\)).*/\1/p" | head -1; }
[ -n "$(udid)" ] || xcrun simctl create "$name" "iPhone 17 Pro" >/dev/null
phone=$(udid)
big="testVeryLargeTextIsNotCutOff testAMaydayLeavesRoomForTheCallInVeryLargeText testTheUnitsBoardInVeryLargeText testTheRigPageInVeryLargeText"
case ${1-} in
    --large-text) set -- $big ;;
    "") for test in $big; do set -- "$@" "-skip-testing:ScreenTests/ScreenTests/$test"; done; skip=yes ;;
esac
[ -n "${skip-}" ] || for test in "$@"; do set -- "$@" "-only-testing:ScreenTests/ScreenTests/$test"; shift; done
# A Live Activity left by an earlier run makes iOS start the app by itself while it is being installed, without the
# test's settings. Taking the app off the phone ends it.
app=$(sed -n 's/^SIZEUP_BUNDLE_ID *= *//p' Config/App.xcconfig Config/Local.xcconfig 2>/dev/null | tail -1)
xcrun simctl bootstatus "$phone" -b >/dev/null
xcrun simctl uninstall "$phone" "$app"
exec xcodebuild test -quiet -project Sizeup.xcodeproj -scheme Sizeup -destination "id=$phone" -derivedDataPath .build/xcode \
    -skipPackagePluginValidation "$@"
