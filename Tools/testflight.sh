#!/bin/zsh
# Builds the app as it is on main and sends it to TestFlight, for our own testers only.
# --check: builds it the same way, unsigned, and sends nothing.
set -euo pipefail
cd "${0:A:h}/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
local=Config/Local.xcconfig

archive() {
    xcodebuild archive -quiet -project Sizeup.xcodeproj -scheme Sizeup -configuration Release -destination generic/platform=iOS \
        -archivePath "$work/Sizeup.xcarchive" -derivedDataPath "$work/build" -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO
    app="$work/Sizeup.xcarchive/Products/Applications/Sizeup.app"
}

if [[ ${1:-} == --check ]]; then
    archive
    [[ -f "$app/Assets.car" && $(plutil -extract ITSAppUsesNonExemptEncryption raw "$app/Info.plist") == false ]]
    plutil -extract CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName raw "$app/Info.plist" >/dev/null
    echo "It builds for a phone. Nothing was sent."
    exit
fi

set_to() { [[ -f $local ]] && sed -nE "s/^$1 *= *([^ ]+) *$/\1/p" $local | tail -1 }
for name in SIZEUP_HUB_HOST SIZEUP_DOOR_ID SIZEUP_DOOR_SECRET SIZEUP_BUNDLE_ID DEVELOPMENT_TEAM SIZEUP_KEY_ID SIZEUP_KEY_ISSUER; do
    [[ -n $(set_to $name) ]] || { echo "$local has no $name. Config/App.xcconfig shows how." >&2; exit 1 }
done
key=~/.appstoreconnect/private_keys/AuthKey_$(set_to SIZEUP_KEY_ID).p8
[[ -f $key ]] || { echo "The key file isn't at $key" >&2; exit 1 }
# What testers get can always be found again.
[[ -z $(git status --porcelain) ]] || { echo "There are changes that aren't committed." >&2; exit 1 }
# (On GitHub main may have moved on since the run began: being on it is enough there.)
on_main() { [[ $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] || { [[ -n ${GITHUB_ACTIONS:-} ]] && git merge-base --is-ancestor HEAD origin/main } }
git fetch -q origin main && on_main || { echo "This isn't what is on main." >&2; exit 1 }

access=(-allowProvisioningUpdates -authenticationKeyPath "$key" -authenticationKeyID "$(set_to SIZEUP_KEY_ID)" -authenticationKeyIssuerID "$(set_to SIZEUP_KEY_ISSUER)")
archive
# (Xcode signs an archive for development, which takes a phone registered with Apple. So it is built unsigned, given the
# app's rights here, and signed once, for TestFlight.)
sed "s/\$(SIZEUP_HUB_HOST)/$(set_to SIZEUP_HUB_HOST)/" Config/Sizeup.entitlements > "$work/rights"
plutil -replace aps-environment -string production "$work/rights"
codesign --force --sign - --entitlements "$work/rights" "$app"
# (App Store Connect gives each build its number)
cat > "$work/options.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>export</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>$(set_to DEVELOPMENT_TEAM)</string>
<key>testFlightInternalTestingOnly</key><true/>
</dict></plist>
PLIST
export_to() { xcodebuild -exportArchive -archivePath "$work/Sizeup.xcarchive" -exportOptionsPlist "$work/options.plist" -exportPath "$work/$1" $access }
export_to look
# A right that was lost on the way would show only on a phone: alerts that never come, a sign-in that doesn't return.
ditto -x -k "$work/look/Sizeup.ipa" "$work/look"
codesign -d --entitlements - --xml "$work/look/Payload/Sizeup.app" 2>/dev/null > "$work/signed"
for right in $(plutil -convert json -o - "$work/rights" | jq -r 'keys[]'); do
    [[ $(plutil -convert json -o - "$work/signed" | jq -c --arg r $right '.[$r]') == $(plutil -convert json -o - "$work/rights" | jq -c --arg r $right '.[$r]') ]] ||
        { echo "The signed app lacks $right. Nothing was sent." >&2; exit 1 }
done
plutil -replace destination -string upload "$work/options.plist"
export_to sent
echo "Sent: $(git log -1 --format='%h %s'). It shows in TestFlight once Apple has processed it."
