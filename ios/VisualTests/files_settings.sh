#!/bin/bash
# Capture each synthetic state twice, auditing the second candidate render without filters.
# Use --preferences for the read-only and editable Account controls alone.
set -euo pipefail
cd "$(dirname "$0")/../.."
before=f935cf995026a559c33ca9590d2bf8a6e800c9d9
before_count=8
after_count=20
if [[ $# == 1 && $1 == --preferences ]]; then
    before=8db8e4069fa153f7e56fc23f0ccae715be6e1de2
    before_count=4
    after_count=4
elif [[ $# != 0 ]]; then
    echo 'Usage: files_settings.sh [--preferences]' >&2
    exit 2
fi
out=$(mktemp -d)
echo "File formats and settings results in $out"
xcodebuild -version | tee "$out/xcode.txt"
grep -Fxq 'Build version 27C47' "$out/xcode.txt"
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 27.3
xcrun simctl list runtimes | grep '24C64' | grep 'SimRuntime.iOS-27-3'
id=$(xcrun simctl create FilesSettings com.apple.CoreSimulator.SimDeviceType.iPhone-14 \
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
    ref=$before
    count=$before_count
    if [[ $version == after ]]; then ref=$(git rev-parse HEAD); count=$after_count; fi
    echo "$ref" > "$out/$version.head"
    source_dir=$(python3 -B ios/VisualTests/files_settings.py "$ref" "$@")
    for pass in first repeat; do
        method=testScreenshots
        if [[ $version == after && $pass == repeat ]]; then method=testAccessibility; fi
        dest="$out/$version-$pass"
        xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" -scheme WorkoutGuy \
            -destination "id=$id" -configuration Debug -derivedDataPath "$out/$version-build" \
            -parallel-testing-enabled NO "-only-testing:WorkoutGuyUITests/FilesSettingsVisualTests/$method" \
            -resultBundlePath "$dest.xcresult" CODE_SIGNING_ALLOWED=NO > "$dest.log" 2>&1 || result=1
        xcrun xcresulttool export attachments --path "$dest.xcresult" --output-path "$dest"
        python3 -B ios/VisualTests/files_settings.py collect "$dest" "$dest-png"
        test "$(find "$dest-png" -name 'files-*.png' | wc -l)" -eq "$count"
    done
    diff -qr "$out/$version-first-png" "$out/$version-repeat-png" || result=1
done
exit "$result"
