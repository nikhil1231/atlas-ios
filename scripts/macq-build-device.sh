#!/bin/bash
# A signed Debug build for the iPhone, left in $MACQ_OUT/app (for `macq submit --install`).
# Same pattern as ~/infra/skills/ios-on-mac/smoke-app/build-device.sh; the team comes from Config/*.xcconfig.
set -euo pipefail
cd "$(dirname "$0")/.."
kc="$HOME/Library/Keychains/macq.keychain-db"
[ -f "$kc" ] || kc=
signing=()
[ -n "$kc" ] && signing+=("OTHER_CODE_SIGN_FLAGS=--keychain $kc")
dd="$MACQ_CACHE/DerivedData/AtlasDevice"
build=$(date +%Y%m%d%H%M)  # a new build number every time, so the install can be checked
xcodebuild build -project Atlas.xcodeproj -scheme Atlas -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$dd" \
  CURRENT_PROJECT_VERSION="$build" ${signing[@]+"${signing[@]}"} 2>&1 | tail -60
mkdir -p "$MACQ_OUT/app"
cp -R "$dd/Build/Products/Debug-iphoneos/Atlas.app" "$MACQ_OUT/app/"
echo "built Atlas.app build $build"
