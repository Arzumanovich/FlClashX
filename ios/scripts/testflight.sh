#!/usr/bin/env bash
# Signs the Runner.app from `flutter build ios --no-codesign` for the App Store
# and uploads it to TestFlight.
#
#   ios/scripts/testflight.sh build/ios/iphoneos/Runner.app
#
# Environment (in CI these come from repository secrets and variables):
#   IOS_TEAM_ID              Apple team, e.g. 326ZXBX5D9
#   FLCLASH_BUNDLE_ID        app bundle id; the extension is <id>.PacketTunnel
#   FLCLASH_APP_GROUP        App Group (default group.<bundle id>)
#   IOS_DIST_CERT_P12        base64 of the Apple Distribution certificate (.p12)
#   IOS_DIST_CERT_PASSWORD   its password
#   IOS_PROFILE_APP          base64 of the App Store profile for the app
#   IOS_PROFILE_TUNNEL       base64 of the App Store profile for the extension
#   ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8 (base64)   App Store Connect API key
#   UPLOAD=0                 sign and export only, skip the upload
set -euo pipefail

app_in=${1:?path to Runner.app}
: "${IOS_TEAM_ID:?}" "${FLCLASH_BUNDLE_ID:?}"
group=${FLCLASH_APP_GROUP:-group.$FLCLASH_BUNDLE_ID}
ext_id="$FLCLASH_BUNDLE_ID.PacketTunnel"
work=${RUNNER_TEMP:-$(mktemp -d)}/testflight
rm -rf "$work" && mkdir -p "$work"

# --- certificate in a throwaway keychain ------------------------------------
keychain="$work/signing.keychain-db"
kc_pass=$(uuidgen)
security create-keychain -p "$kc_pass" "$keychain"
trap 'security delete-keychain "$keychain" 2>/dev/null || true; rm -f "$work/dist.p12" "$work"/AuthKey_*.p8' EXIT
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$kc_pass" "$keychain"
echo "$IOS_DIST_CERT_P12" | base64 --decode > "$work/dist.p12"
security import "$work/dist.p12" -k "$keychain" -P "$IOS_DIST_CERT_PASSWORD" \
  -T /usr/bin/codesign -T /usr/bin/security -T /usr/bin/xcodebuild
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kc_pass" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" $(security list-keychains -d user | tr -d '"')
security find-identity -v -p codesigning "$keychain"

# --- provisioning profiles ---------------------------------------------------
install_profile() { # base64 → prints the profile's name
  local file="$work/$1.mobileprovision" uuid name
  echo "$2" | base64 --decode > "$file"
  security cms -D -i "$file" > "$work/$1.plist"
  uuid=$(/usr/libexec/PlistBuddy -c 'Print UUID' "$work/$1.plist")
  name=$(/usr/libexec/PlistBuddy -c 'Print Name' "$work/$1.plist")
  for dir in "$HOME/Library/MobileDevice/Provisioning Profiles" \
             "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
    mkdir -p "$dir" && cp "$file" "$dir/$uuid.mobileprovision"
  done
  echo "$name"
}
app_profile=$(install_profile app "$IOS_PROFILE_APP")
tunnel_profile=$(install_profile tunnel "$IOS_PROFILE_TUNNEL")
echo "Profiles: $app_profile / $tunnel_profile"

# --- archive -----------------------------------------------------------------
# The bundles carry their entitlements in an ad-hoc signature; the export
# re-signs them with the distribution certificate and the profiles.
archive="$work/FlClashX.xcarchive"
app="$archive/Products/Applications/Runner.app"
mkdir -p "$(dirname "$app")"
cp -R "$app_in" "$app"
ext="$app/PlugIns/PacketTunnel.appex"
test -d "$ext"

cat > "$work/entitlements.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.developer.networking.networkextension</key><array><string>packet-tunnel-provider</string></array>
  <key>com.apple.security.application-groups</key><array><string>$group</string></array>
</dict></plist>
EOF

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Info.plist"; }
test "$(plist CFBundleIdentifier)" = "$FLCLASH_BUNDLE_ID"
# The extension's Info.plist does not follow --build-number; App Store
# Connect wants its versions equal to the app's.
for key in CFBundleShortVersionString CFBundleVersion; do
  /usr/libexec/PlistBuddy -c "Set :$key $(plist $key)" "$ext/Info.plist"
done
for fw in "$app"/Frameworks/*.framework "$app"/Frameworks/*.dylib; do
  [ -e "$fw" ] && codesign -f -s - "$fw"
done
codesign -f -s - --entitlements "$work/entitlements.plist" "$ext"
codesign -f -s - --entitlements "$work/entitlements.plist" "$app"

version=$(plist CFBundleShortVersionString)
build=$(plist CFBundleVersion)
echo "Version $version ($build)"
cat > "$archive/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>ApplicationProperties</key><dict>
    <key>ApplicationPath</key><string>Applications/Runner.app</string>
    <key>CFBundleIdentifier</key><string>$FLCLASH_BUNDLE_ID</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build</string>
    <key>SigningIdentity</key><string>Apple Distribution</string>
    <key>Team</key><string>$IOS_TEAM_ID</string>
    <key>Architectures</key><array><string>arm64</string></array>
  </dict>
  <key>ArchiveVersion</key><integer>2</integer>
  <key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
  <key>Name</key><string>FlClashX</string>
  <key>SchemeName</key><string>Runner</string>
</dict></plist>
EOF

# --- export (and upload) -----------------------------------------------------
destination=upload
[ "${UPLOAD:-1}" = 0 ] && destination=export
cat > "$work/export.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$destination</string>
  <key>teamID</key><string>$IOS_TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>provisioningProfiles</key><dict>
    <key>$FLCLASH_BUNDLE_ID</key><string>$app_profile</string>
    <key>$ext_id</key><string>$tunnel_profile</string>
  </dict>
  <key>uploadSymbols</key><false/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
EOF

auth=()
if [ "$destination" = upload ]; then
  : "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_KEY_P8:?}"
  echo "$ASC_KEY_P8" | base64 --decode > "$work/AuthKey_$ASC_KEY_ID.p8"
  auth=(-authenticationKeyPath "$work/AuthKey_$ASC_KEY_ID.p8"
        -authenticationKeyID "$ASC_KEY_ID"
        -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

xcodebuild -exportArchive -archivePath "$archive" -exportPath "$work/out" \
  -exportOptionsPlist "$work/export.plist" ${auth[@]+"${auth[@]}"}

ls -la "$work/out" 2>/dev/null || true
