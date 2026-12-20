#!/bin/bash
# Capture each synthetic state twice, auditing the first render without filters.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
echo "Active workout results in $out"
xcodebuild -version | tee "$out/xcode.txt"
grep -Fxq 'Build version 27C47' "$out/xcode.txt"
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 27.3
xcrun simctl list runtimes | grep '24C64' | grep 'SimRuntime.iOS-27-3'
id=$(xcrun simctl create ActiveWorkout com.apple.CoreSimulator.SimDeviceType.iPhone-14 \
    com.apple.CoreSimulator.SimRuntime.iOS-27-3)
trap 'xcrun simctl delete "$id"' EXIT
xcrun simctl bootstatus "$id" -b
xcrun simctl status_bar "$id" override --time 09:41 --batteryState charged --batteryLevel 100 \
    --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --dataNetwork wifi
xcrun simctl ui "$id" content_size large
xcrun simctl ui "$id" appearance light
xcrun simctl ui "$id" increase_contrast disabled
result=0
for version in before after; do
    ref=2871e8b8da4e045488dce2144d969bb7ab655fc2
    if [[ $version == after ]]; then ref=$(git rev-parse HEAD); fi
    echo "$ref" > "$out/$version.head"
    source_dir=$(python3 -B ios/VisualTests/active_workout.py "$ref")
    for method in testStrengthAccessibility testAccessibility testStrengthScreenshots testScreenshots; do
        dest="$out/$version-$method"
        xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" -scheme WorkoutGuy \
            -destination "id=$id" -configuration Debug -derivedDataPath "$out/$version-build" \
            -parallel-testing-enabled NO "-only-testing:WorkoutGuyUITests/ControlsVisualTests/$method" \
            -resultBundlePath "$dest.xcresult" CODE_SIGNING_ALLOWED=NO > "$dest.log" 2>&1 || result=1
        xcrun xcresulttool export attachments --path "$dest.xcresult" --output-path "$dest"
        python3 -B ios/VisualTests/collect.py "$dest" "$dest-png"
        expected=18
        if [[ $method == testStrength* ]]; then expected=8; fi
        test "$(find "$dest-png" -name 'controls-*.png' | wc -l)" -eq "$expected"
    done
    for group in test testStrength; do
        diff -qr "$out/$version-${group}Screenshots-png" "$out/$version-${group}Accessibility-png" || result=1
    done
done
exit "$result"
