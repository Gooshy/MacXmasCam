#!/bin/zsh
# Build XmasCam, install it to /Applications (required for camera extensions) and launch it.
#
#   ./build.sh            full build, signed with the team in Config/Local.xcconfig
#                         (needs that Apple ID added in Xcode → Settings → Accounts)
#   ./build.sh --preview  ad-hoc signed, no account needed: preview window works, virtual camera won't install
set -euo pipefail
cd "$(dirname "$0")"

if [[ "${1:-}" != "--preview" && ! -f Config/Local.xcconfig ]]; then
  echo "Missing Config/Local.xcconfig: copy Config/Local.xcconfig.example and set your Team ID and bundle prefix." >&2
  exit 1
fi
command -v xcodegen >/dev/null || { echo "XcodeGen not found: brew install xcodegen" >&2; exit 1; }

xcodegen generate --quiet

# A fresh build number each time so macOS replaces the installed extension.
BUILD_NUMBER=$(date +%s)
# The extension's version only changes when its code does, so it isn't reinstalled on every build.
EXTENSION_VERSION=$(cat XmasCamExtension/*.swift | cksum | cut -d' ' -f1)
EXTRA=()
if [[ "${1:-}" == "--preview" ]]; then
  EXTRA=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=
         CODE_SIGN_ENTITLEMENTS= ENABLE_HARDENED_RUNTIME=NO)
else
  EXTRA=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration -destination "platform=macOS,arch=arm64")
fi

xcodebuild -project XmasCam.xcodeproj -scheme XmasCam -configuration Release \
  -derivedDataPath build CURRENT_PROJECT_VERSION="$BUILD_NUMBER" XMASCAM_EXTENSION_VERSION="$EXTENSION_VERSION" "${EXTRA[@]}" build -quiet

pkill -x XmasCam 2>/dev/null || true
for _ in {1..50}; do pgrep -x XmasCam >/dev/null || break; sleep 0.1; done
rm -rf /Applications/XmasCam.app
ditto build/Build/Products/Release/XmasCam.app /Applications/XmasCam.app
# A freshly copied app can take a moment to register with Launch Services.
for _ in {1..10}; do open /Applications/XmasCam.app 2>/dev/null && break; sleep 0.5; done
echo "Installed /Applications/XmasCam.app (build $BUILD_NUMBER)"
