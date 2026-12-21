#!/bin/bash
# Capture each synthetic correction state twice, auditing the second render without filters.
# New screens only: there is no earlier revision to compare. Approved references stay untouched.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
echo "Workout correction results in $out"
xcodebuild -version | tee "$out/xcode.txt"
grep -Fxq 'Build version 27C47' "$out/xcode.txt"
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 27.3
xcrun simctl list runtimes | grep '24C64' | grep 'SimRuntime.iOS-27-3'
id=$(xcrun simctl create WorkoutCorrections com.apple.CoreSimulator.SimDeviceType.iPhone-14 \
    com.apple.CoreSimulator.SimRuntime.iOS-27-3)
trap 'xcrun simctl delete "$id"' EXIT
xcrun simctl bootstatus "$id" -b
xcrun simctl status_bar "$id" override --time 09:41 --batteryState charged --batteryLevel 100 \
    --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --dataNetwork wifi
xcrun simctl ui "$id" content_size large
xcrun simctl ui "$id" appearance light
xcrun simctl ui "$id" increase_contrast disabled
result=0
ref=$(git rev-parse HEAD)
echo "$ref" > "$out/after.head"
source_dir=$(python3 -B ios/VisualTests/workout_correction.py "$ref")
for pass in first repeat; do
    method=testScreenshots
    if [[ $pass == repeat ]]; then method=testAccessibility; fi
    dest="$out/after-$pass"
    xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" -scheme WorkoutGuy \
        -destination "id=$id" -configuration Debug -derivedDataPath "$out/after-build" \
        -parallel-testing-enabled NO "-only-testing:WorkoutGuyUITests/WorkoutCorrectionVisualTests/$method" \
        -resultBundlePath "$dest.xcresult" CODE_SIGNING_ALLOWED=NO > "$dest.log" 2>&1 || result=1
    xcrun xcresulttool export attachments --path "$dest.xcresult" --output-path "$dest"
    python3 -B ios/VisualTests/collect.py "$dest" "$dest-png"
    test "$(find "$dest-png" -name 'correction-*.png' | wc -l)" -eq 24
done
diff -qr "$out/after-first-png" "$out/after-repeat-png" || result=1
exit "$result"
