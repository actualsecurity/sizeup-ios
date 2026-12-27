#!/bin/zsh
# Builds the app as it is on main and sends it to TestFlight, for our own testers only.
# --check: builds it the same way, unsigned, and sends nothing.
# (temporary, to run this pull request's check: taken out before merging)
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
# app's rights here, and signed once, for TestFlight. The widget first: it is inside the app.)
widget="$app/PlugIns/SizeupWidget.appex"
rights() { sed -e "s/\$(SIZEUP_HUB_HOST)/$(set_to SIZEUP_HUB_HOST)/" -e "s/\$(SIZEUP_BUNDLE_ID)/$(set_to SIZEUP_BUNDLE_ID)/" "$1" > "$2" }
rights Config/Sizeup.entitlements "$work/rights"
rights Config/Widget.entitlements "$work/widget-rights"
plutil -replace aps-environment -string production "$work/rights"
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
# A right that was lost on the way would show only on a phone: alerts that never come, a sign-in that doesn't return.
has_rights() {  # signed bundle, the rights it was given; adds what it lacks to $lacking
    codesign -d --entitlements - --xml "$1" 2>/dev/null > "$work/signed"
    for right in $(plutil -convert json -o - "$2" | jq -r 'keys[]'); do
        [[ $(plutil -convert json -o - "$work/signed" 2>/dev/null | jq -c --arg r $right '.[$r]') == $(plutil -convert json -o - "$2" | jq -c --arg r $right '.[$r]') ]] ||
            lacking+=$right
    done
}
# Why Apple's export failed, for a log anyone can read: its error lines, with every word that isn't one of these left
# out, so that no id or name gets through.
say_errors() {
    grep -iE 'error|app(lication)?[- ]?groups?' "$work/export.log" | head -8 | perl -CSD -ne '
        BEGIN { %ok = map { $_ => 1 } qw(a account an and app application authentication automatic available be bundle
            can capability certificate cloud code com.apple.security.application-groups could create different does
            entitlement entitlements enter error expired export exportarchive failed find for found group groups
            has have identifier in include includes invalid is its missing must no not of or permission please profile
            profiles provisioning register registered requires signed signing string support supports team the this to
            unable was with your matching distribution distributing request upload) }
            $ok{"doesn\x27t"} = 1;
        s/\x{2019}/\x27/g;
        my @words = map { (my $word = lc) =~ s/^[^a-z]+|[^a-z]+$//g; $ok{$word} ? $word : "..." } split;
        (my $line = "@words") =~ s/\.\.\.( \.\.\.)+/.../g;
        print "  Apple: $line\n"'
}
# 0: signed with every right. 2: only the widget's shared folder was refused. 1: anything else. Says which in $why.
sign_and_look() {
    codesign --force --sign - --entitlements "$work/widget-rights" "$widget" && codesign --force --sign - --entitlements "$work/rights" "$app" ||
        { why="the app couldn't be signed here"; return 1 }
    rm -rf "$work/look"
    # (what Apple answers can name the team: it is kept off this log, which anyone can read)
    if ! export_to look > "$work/export.log" 2>&1; then
        why="Apple's export failed"
        say_errors || true
        # (Apple words it several ways: "App Groups capability", "Application Group with Identifier ... is not available".
        # Whatever it says, the second try must still carry every other right.)
        grep -qiE 'app(lication)?[- ]?groups?' "$work/export.log" &&
            { why="Apple's export refused the app group"; return 2 }
        return 1
    fi
    why="the signed app couldn't be opened"
    ditto -x -k "$work/look/Sizeup.ipa" "$work/look" || return 1
    lacking=()
    has_rights "$work/look/Payload/Sizeup.app" "$work/rights"
    has_rights "$work/look/Payload/Sizeup.app/PlugIns/SizeupWidget.appex" "$work/widget-rights"
    (( $#lacking )) || return 0
    lacking=(${(u)lacking})                  # (the app and its widget may lack the same one)
    why="the signed app lacks ${(j:, :)lacking}"
    [[ "$lacking" == com.apple.security.application-groups ]] && return 2
    return 1
}
kind=0; sign_and_look || kind=$?
group="with the widget's shared folder"
if (( kind == 2 )); then
    # The folder the widget reads must be set up with Apple first (README, "The Home Screen widget"). Until it is, the
    # app still goes to testers; only the widget stays empty.
    echo "::warning::Sending without the widget's shared folder ($why): the Home Screen widget will only say Open to update."
    for file in "$work/rights" "$work/widget-rights"; do plutil -remove 'com\.apple\.security\.application-groups' "$file"; done
    group="WITHOUT the widget's shared folder (the Home Screen widget only says Open to update)"
    kind=0; sign_and_look || kind=$?
fi
(( kind == 0 )) || { echo "Nothing was sent: $why." >&2; exit 1 }
plutil -replace destination -string upload "$work/options.plist"
export_to sent
echo "Sent $group: $(git log -1 --format='%h %s'). It shows in TestFlight once Apple has processed it."
