#!/bin/zsh
# Build a copy of XmasCam you can install on any Mac: Developer ID signed, notarized and stapled.
#
#   ./release.sh
#
# One-time setup: store notarization credentials in your keychain (uses an app-specific password
# from appleid.apple.com, or an App Store Connect API key):
#
#   xcrun notarytool store-credentials XmasCam --apple-id you@example.com --team-id ABCDE12345
#
# Use a different keychain profile name with NOTARY_PROFILE=name ./release.sh
set -euo pipefail
cd "$(dirname "$0")"

[[ -f Config/Local.xcconfig ]] || { echo "Missing Config/Local.xcconfig (see README)." >&2; exit 1; }
TEAM_ID=$(sed -n 's/^DEVELOPMENT_TEAM *= *\([A-Z0-9]*\).*/\1/p' Config/Local.xcconfig)
[[ -n "$TEAM_ID" ]] || { echo "DEVELOPMENT_TEAM not set in Config/Local.xcconfig." >&2; exit 1; }
PROFILE="${NOTARY_PROFILE:-XmasCam}"

xcodegen generate --quiet
BUILD_NUMBER=$(date +%s)
EXTENSION_VERSION=$(cat XmasCamExtension/*.swift | cksum | cut -d' ' -f1)
VERSION=$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)
ARCHIVE=build/XmasCam.xcarchive
OUT=dist

echo "▸ Archiving (universal: Apple Silicon + Intel)…"
rm -rf "$ARCHIVE" "$OUT"
xcodebuild archive -project XmasCam.xcodeproj -scheme XmasCam -configuration Release \
  -destination "generic/platform=macOS" -archivePath "$ARCHIVE" -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" XMASCAM_EXTENSION_VERSION="$EXTENSION_VERSION" -quiet

echo "▸ Exporting with Developer ID…"
cat > build/ExportOptions.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$TEAM_ID</string>
</dict></plist>
EOF
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT" \
  -exportOptionsPlist build/ExportOptions.plist -allowProvisioningUpdates -quiet

APP="$OUT/XmasCam.app"
ZIP="$OUT/XmasCam-$VERSION.zip"

echo "▸ Notarizing (usually a few minutes)…"
ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$PROFILE" --wait
rm "$OUT/notarize.zip"
xcrun stapler staple "$APP"

echo "▸ Checking…"
spctl --assess --type execute --verbose "$APP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "✓ $ZIP"
