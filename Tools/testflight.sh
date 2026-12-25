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
        -archivePath "$work/Sizeup.xcarchive" -derivedDataPath "$work/build" -skipPackagePluginValidation "$@"
}

if [[ ${1:-} == --check ]]; then
    archive CODE_SIGNING_ALLOWED=NO
    app="$work/Sizeup.xcarchive/Products/Applications/Sizeup.app"
    [[ -f "$app/Assets.car" && $(plutil -extract ITSAppUsesNonExemptEncryption raw "$app/Info.plist") == false ]]
    plutil -extract CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName raw "$app/Info.plist" >/dev/null
    echo "It builds for a phone. Nothing was sent."
    exit
fi

set_to() { [[ -f $local ]] && sed -nE "s/^$1 *= *([^ ]+) *$/\1/p" $local | tail -1 }
for name in SIZEUP_HUB_HOST SIZEUP_BUNDLE_ID DEVELOPMENT_TEAM SIZEUP_KEY_ID SIZEUP_KEY_ISSUER; do
    [[ -n $(set_to $name) ]] || { echo "$local has no $name. Config/App.xcconfig shows how." >&2; exit 1 }
done
key=~/.appstoreconnect/private_keys/AuthKey_$(set_to SIZEUP_KEY_ID).p8
[[ -f $key ]] || { echo "The key file isn't at $key" >&2; exit 1 }
# What testers get can always be found again.
[[ -z $(git status --porcelain) ]] || { echo "There are changes that aren't committed." >&2; exit 1 }
git fetch -q origin main && [[ $(git rev-parse HEAD) == $(git rev-parse origin/main) ]] || { echo "This isn't what is on main." >&2; exit 1 }

access=(-allowProvisioningUpdates -authenticationKeyPath "$key" -authenticationKeyID "$(set_to SIZEUP_KEY_ID)" -authenticationKeyIssuerID "$(set_to SIZEUP_KEY_ISSUER)")
archive $access
# (App Store Connect gives each build its number)
cat > "$work/options.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>testFlightInternalTestingOnly</key><true/>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$work/Sizeup.xcarchive" -exportOptionsPlist "$work/options.plist" -exportPath "$work/out" $access
echo "Sent: $(git log -1 --format='%h %s'). It shows in TestFlight once Apple has processed it."
