#!/bin/bash
# Capture each synthetic state twice, auditing the second candidate render without filters.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
echo "Program editing results in $out"
xcodebuild -version | tee "$out/xcode.txt"
grep -Fxq 'Build version 27C47' "$out/xcode.txt"
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 27.3
xcrun simctl list runtimes | grep '24C64' | grep 'SimRuntime.iOS-27-3'
id=$(xcrun simctl create ProgramEditing com.apple.CoreSimulator.SimDeviceType.iPhone-14 \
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
    ref=605d1baa0955347202addb867330bc0034a82fdf
    if [[ $version == after ]]; then ref=$(git rev-parse HEAD); fi
    echo "$ref" > "$out/$version.head"
    source_dir=$(python3 -B ios/VisualTests/program_edit.py "$ref")
    for pass in first repeat; do
        method=testScreenshots
        if [[ $version == after && $pass == repeat ]]; then method=testAccessibility; fi
        dest="$out/$version-$pass"
        xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" -scheme WorkoutGuy \
            -destination "id=$id" -configuration Debug -derivedDataPath "$out/$version-build" \
            -parallel-testing-enabled NO "-only-testing:WorkoutGuyUITests/ProgramEditingVisualTests/$method" \
            -resultBundlePath "$dest.xcresult" CODE_SIGNING_ALLOWED=NO > "$dest.log" 2>&1 || result=1
        xcrun xcresulttool export attachments --path "$dest.xcresult" --output-path "$dest"
        python3 -B ios/VisualTests/collect.py "$dest" "$dest-png"
        test "$(find "$dest-png" -name 'program-*.png' | wc -l)" -eq 24
    done
    diff -qr "$out/$version-first-png" "$out/$version-repeat-png" || result=1
done
exit "$result"
