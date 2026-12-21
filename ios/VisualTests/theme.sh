#!/bin/bash
# Capture the twelve theme states twice, auditing the second render without filters.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
echo "Theme results in $out"
xcodebuild -version | tee "$out/xcode.txt"
grep -Fxq 'Build version 27C47' "$out/xcode.txt"
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 27.3
xcrun simctl list runtimes | grep '24C64' | grep 'SimRuntime.iOS-27-3'
id=$(xcrun simctl create Themes com.apple.CoreSimulator.SimDeviceType.iPhone-14 \
    com.apple.CoreSimulator.SimRuntime.iOS-27-3)
trap 'xcrun simctl delete "$id"' EXIT
xcrun simctl bootstatus "$id" -b
xcrun simctl status_bar "$id" override --time 09:41 --batteryState charged --batteryLevel 100 \
    --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --dataNetwork wifi
xcrun simctl ui "$id" content_size large
# System follows this light appearance. Every other state chooses its own.
xcrun simctl ui "$id" appearance light
xcrun simctl ui "$id" increase_contrast disabled
result=0
git rev-parse HEAD > "$out/head"
source_dir=$(python3 -B ios/VisualTests/theme.py prepare HEAD)
for pass in first repeat; do
    method=testScreenshots
    if [[ $pass == repeat ]]; then method=testAccessibility; fi
    dest="$out/$pass"
    xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" -scheme WorkoutGuy \
        -destination "id=$id" -configuration Debug -derivedDataPath "$out/build" \
        -parallel-testing-enabled NO "-only-testing:WorkoutGuyUITests/ThemeVisualTests/$method" \
        -resultBundlePath "$dest.xcresult" CODE_SIGNING_ALLOWED=NO > "$dest.log" 2>&1 || result=1
    xcrun xcresulttool export attachments --path "$dest.xcresult" --output-path "$dest"
    python3 -B ios/VisualTests/theme.py collect "$dest" "$dest-png"
done
diff -qr "$out/first-png" "$out/repeat-png" || result=1
exit "$result"
