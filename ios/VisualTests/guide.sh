#!/bin/bash
# Run from a committed candidate on Gaius. No signing or baseline promotion.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
echo "Guide results in $out"
xcodebuild -version | tee "$out/xcode.txt"
grep -Fxq 'Build version 17C529' "$out/xcode.txt"
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 26.2
xcrun simctl list runtimes | tee "$out/runtimes.txt"
grep '23D8133' "$out/runtimes.txt" | grep -q 'SimRuntime.iOS-26-3'
git rev-parse HEAD > "$out/candidate.txt"
udid=$(xcrun simctl create Guide com.apple.CoreSimulator.SimDeviceType.iPhone-14 \
  com.apple.CoreSimulator.SimRuntime.iOS-26-3)
trap 'xcrun simctl delete "$udid"' EXIT
xcrun simctl bootstatus "$udid" -b
xcrun simctl status_bar "$udid" override --time 09:41 --batteryState charged --batteryLevel 100 \
  --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --dataNetwork wifi
xcrun simctl ui "$udid" content_size large
xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" increase_contrast disabled

run_guide_test() {
  xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" \
    -scheme WorkoutGuy -destination "id=$udid" -configuration Debug \
    -derivedDataPath "$out/$version-build" -parallel-testing-enabled NO \
    "-only-testing:WorkoutGuyUITests/GuideVisualTests/$1" \
    -resultBundlePath "$out/$2.xcresult" CODE_SIGNING_ALLOWED=NO
}

for version in before HEAD; do
  source_dir=$(python3 -B ios/VisualTests/guide.py "$version")
  echo "$source_dir" | tee "$out/$version-source.txt"
  for pass in 1 2; do
    run_guide_test testScreenshots "$version-$pass"
    xcrun xcresulttool export attachments --path "$out/$version-$pass.xcresult" \
      --output-path "$out/$version-$pass"
    python3 -B ios/VisualTests/collect.py "$out/$version-$pass" "$out/$version-$pass-png"
  done
done
run_guide_test testAccessibility audit
for version in before HEAD; do
  python3 -B ios/VisualTests/gallery.py --guides "$out/$version-2-png" --references "$out/$version-1-png"
done
python3 -B ios/VisualTests/gallery.py --guides "$out/HEAD-1-png"
