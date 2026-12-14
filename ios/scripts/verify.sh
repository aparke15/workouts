#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

xcode-select -p
xcodebuild -version
swift --version
xcrun simctl list devices available

udid=$(xcrun simctl list devices available -j | /usr/bin/python3 -c '
import json, os, re, sys

override = os.environ.get("SIMULATOR_UDID")
matches = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for device in devices:
        if override:
            match = device["udid"] == override
        else:
            match = device["name"] == "iPhone 17" and re.fullmatch(
                r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-26-3(?:-\d+)?", runtime
            )
        if match:
            matches.append(device["udid"])
if len(matches) != 1:
    target = override or "iPhone 17 on iOS 26.3.x"
    sys.exit(f"Found {len(matches)} available simulators for {target}. Set SIMULATOR_UDID to one available device.")
print(matches[0])
')
echo "Simulator UDID: $udid"
swift test --package-path ios/WorkoutKit
# Wait for SpringBoard before XCTest tries to launch the runner on a cold boot.
xcrun simctl bootstatus "$udid" -b
result_bundle="${RESULT_BUNDLE:-$(mktemp -d)/WorkoutGuy.xcresult}"
echo "Result bundle: $result_bundle"
xcodebuild test -project ios/WorkoutGuy.xcodeproj -scheme WorkoutGuy \
    -destination "id=$udid" -resultBundlePath "$result_bundle" \
    CODE_SIGNING_ALLOWED=NO
