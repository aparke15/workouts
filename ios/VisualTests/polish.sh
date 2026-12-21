#!/bin/bash
# Capture the final UI polish states (#123) on iPhone 14 under a light and a
# dark simulator, then audit them without filters. Seven themes, five
# screens and two text sizes make 70 captures for each appearance.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
echo "Polish results in $out"
xcodebuild -version | tee "$out/xcode.txt"
grep -Fxq 'Build version 27C47' "$out/xcode.txt"
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 27.3
xcrun simctl list runtimes | grep '24C64' | grep 'SimRuntime.iOS-27-3'
id=$(xcrun simctl create Polish com.apple.CoreSimulator.SimDeviceType.iPhone-14 \
    com.apple.CoreSimulator.SimRuntime.iOS-27-3)
trap 'xcrun simctl delete "$id"' EXIT
xcrun simctl bootstatus "$id" -b
xcrun simctl status_bar "$id" override --time 09:41 --batteryState charged --batteryLevel 100 \
    --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --dataNetwork wifi
xcrun simctl ui "$id" content_size large
xcrun simctl ui "$id" increase_contrast disabled
result=0
git rev-parse HEAD > "$out/head"
source_dir=$(python3 -B ios/VisualTests/polish.py prepare HEAD)
run() {
    # run NAME APPEARANCE METHOD
    xcrun simctl ui "$id" appearance "$2"
    TEST_RUNNER_POLISH_APPEARANCE="$2" xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" \
        -scheme WorkoutGuy -destination "id=$id" -configuration Debug -derivedDataPath "$out/build" \
        -parallel-testing-enabled NO "-only-testing:WorkoutGuyUITests/PolishVisualTests/$3" \
        -resultBundlePath "$out/$1.xcresult" CODE_SIGNING_ALLOWED=NO > "$out/$1.log" 2>&1 || result=1
    xcrun xcresulttool export attachments --path "$out/$1.xcresult" --output-path "$out/$1"
    python3 -B ios/VisualTests/polish.py collect "$out/$1" "$out/$1-png" --appearance "$2"
}
run light light testScreenshots
run dark dark testScreenshots
# The audit pass repeats the light captures, which must not change.
run audit light testAccessibility
diff -qr "$out/light-png" "$out/audit-png" || result=1
python3 -B ios/VisualTests/polish.py appearances "$out/light-png" "$out/dark-png" || result=1
exit "$result"
