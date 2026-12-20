#!/bin/bash
# Run from a committed candidate on Gaius. No signing or baseline promotion.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
echo "Navigation results in $out"
xcodebuild -version | tee "$out/xcode.txt"
grep -Fxq 'Build version 17C529' "$out/xcode.txt"
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 26.2
xcrun simctl list runtimes | tee "$out/runtimes.txt"
grep '23D8133' "$out/runtimes.txt" | grep -q 'SimRuntime.iOS-26-3'
git rev-parse HEAD > "$out/candidate.txt"
udid=$(xcrun simctl create Navigation com.apple.CoreSimulator.SimDeviceType.iPhone-14 \
  com.apple.CoreSimulator.SimRuntime.iOS-26-3)
trap 'xcrun simctl delete "$udid"' EXIT
xcrun simctl bootstatus "$udid" -b
xcrun simctl status_bar "$udid" override --time 09:41 --batteryState charged --batteryLevel 100 \
  --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --dataNetwork wifi
xcrun simctl ui "$udid" content_size large
xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" increase_contrast disabled

suite=NavigationVisualTests
script=navigation.py
run_navigation_test() {
  xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" \
    -scheme WorkoutGuy -destination "id=$udid" -configuration Debug \
    -derivedDataPath "$out/$version-build" -parallel-testing-enabled NO \
    "-only-testing:WorkoutGuyUITests/$suite/$1" \
    -resultBundlePath "$out/$2.xcresult" CODE_SIGNING_ALLOWED=NO
}

baseline=${NAVIGATION_BASE:-before}
capture=testScreenshots
audit=testAccessibility
if [[ ${BODY_PROGRESS:-0} == 1 ]]; then
  baseline=before
  suite=BodyVisualTests
  script=body.py
elif [[ ${WEEKLY_PROGRESS:-0} == 1 ]]; then
  baseline=before
  suite=WeeklyVisualTests
  script=weekly.py
elif [[ ${MUSCLE_MAP:-0} == 1 ]]; then
  baseline=c82bfdb885979f20ccff8082638ccec0967f0f40
  capture=testMuscleScreenshots
  audit=testMuscleAccessibility
fi
for version in before HEAD; do
  ref=$version
  if [[ $version == before ]]; then ref=$baseline; fi
  source_dir=$(python3 -B "ios/VisualTests/$script" "$ref")
  echo "$source_dir" | tee "$out/$version-source.txt"
  for pass in 1 2; do
    run_navigation_test "$capture" "$version-$pass"
    xcrun xcresulttool export attachments --path "$out/$version-$pass.xcresult" \
      --output-path "$out/$version-$pass"
    python3 -B ios/VisualTests/collect.py "$out/$version-$pass" "$out/$version-$pass-png"
  done
done
run_navigation_test "$audit" audit
if [[ ${BODY_PROGRESS:-0} == 1 ]]; then
  xcrun xcresulttool export attachments --path "$out/audit.xcresult" \
    --output-path "$out/audit"
  python3 -B ios/VisualTests/collect.py "$out/audit" "$out/audit-png"
  for pass in 1 2; do
    python3 -B ios/VisualTests/gallery.py --body "$out/audit-png" --references "$out/HEAD-$pass-png"
    python3 -B ios/VisualTests/gallery.py --body "$out/HEAD-$pass-png"
  done
fi
if [[ ${WEEKLY_PROGRESS:-0} == 1 ]]; then
  for pass in 1 2; do
    python3 -B ios/VisualTests/gallery.py --weekly "$out/HEAD-$pass-png"
  done
fi
