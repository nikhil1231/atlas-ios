#!/bin/bash
# Unit tests in the iOS Simulator, on the Mac, through ~/infra/bin/macq on the box.
set -euo pipefail
cd "$(dirname "$0")/.."
dd="$MACQ_CACHE/DerivedData/Atlas"
device=$(xcrun simctl list devices available -j | /usr/bin/python3 -c 'import json,sys; ds=json.load(sys.stdin)["devices"]; print(next(d["udid"] for g in ds.values() for d in g if "iPhone" in d["name"]))')
xcodebuild test -project Atlas.xcodeproj -scheme Atlas -destination "platform=iOS Simulator,id=$device" \
  -parallel-testing-enabled NO -derivedDataPath "$dd" -resultBundlePath "$MACQ_OUT/tests.xcresult" \
  CODE_SIGNING_ALLOWED=NO 2>&1 | tail -150
