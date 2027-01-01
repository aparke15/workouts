# #123 · iPhone set controls

This slice covers the active SetEntry card. The surrounding list uses the theme’s
contrast colors on Pause, No rest, the week header and the open-set label. Workout order
is a heading row so it scales with the sets beneath it.
Navigation, interval entry, program editors and the data model stay on their existing paths.
Timed sets share the header and Log/Skip actions and keep their TimedInput.

## Design and intentional web differences

- Midnight and Paper follow the local SwiftUI color scheme. The semantic
  colors come from src/index.css (default and paper) and src/domain/theme.ts.
  There is no account setting or theme chooser in this slice.
- WorkoutButtonStyle follows src/ui/components/ui.tsx. It centers the label
  inside the painted bounds and raises the small target from 40 to at least 44 pt. The fill button uses a 45 pt minimum
  to keep its measured frame above 44 pt on fractional coordinates.
  System text styles scale with Dynamic Type. The card uses 16 pt padding
  and corners, a 2 pt active border and 12 pt control corners.
- The web logger uses 64 px steppers and a full-width completion action.
  Here the field and main actions have 48 pt minimum height, and step
  buttons have at least 44 pt each way. Log and Skip share one row at
  standard sizes to keep them in reach. At accessibility sizes they stack.
  At Accessibility 2 and above the numeric field gets a full line above
  its two step buttons so long decimal values can grow.
  The goal has its own line to keep Log steady across superset changes.
- The iPhone keeps an empty draft until the person types or taps a fill.
  Use copies the displayed suggestion, including a drop suggestion. Blank
  uses the existing fallback. Plus and minus step from the effective value.
  The fields preserve decimal drafts and select existing text once on
  entering focus. Another tap places the caret. Keyboard Done stays in
  WorkoutView (`keyboardDone()`). Saving, pause, retry and repeat-tap guards remain in place.
- Stable identifiers are actual.weight, actual.reps, each followed where
  appropriate by .fill, .decrease or .increase, plus workout.setType,
  workout.swap, workout.log and workout.skip. IntervalEntry still has its
  own buttons. Preserve its label queries until that screen is migrated.

## Keeping Log set on screen

`PinnedLog` in `SetLog.swift` holds **Log set** below the list, for sets
and interval sets. The rule:

- Accessibility text sizes always pin it. The row may not exist yet at
  these sizes, because the list builds rows as they come into view.
- Other sizes compare the bottom of the row with the bottom of the screen
  while the list is at the top. If it doesn't fit, **Log set** is pinned
  until the workout closes, so it doesn't move between sets.
- From iOS 26 on, every size pins it while a number is being edited. The
  keyboard and its **Done** button cover the row then. The page scrolls until
  the pinned button covers its own row, so the numbers in between stay in
  reach: weight, reps, **Log set**. If they don't fit, only the edited one does.
- With the keyboard open in landscape there's no room for both the bar and
  the field, so the bar hides until **Done**.

Typed values live in `SetDraft` and `IntervalResultDraft`, owned by
WorkoutView. The pinned button can then save them when the fields have
scrolled away. A draft lasts as long as its set is the next one.
`LogReachTests` checks the button's frame at the largest text size.

## Done above the keyboard

`keyboardDone()` in `EntryFields.swift` shows **Done** while the on-screen
keyboard is open for a field in a list or form. Use it instead of
`ToolbarItem(placement: .keyboard)`, on the list or form itself and outside
its other bottom bars.

On iOS 18 it is the system's bar. From iOS 26 on, that bar is clear: the page
shows through, the edited field can end up under **Done**, and the bar takes
the taps around it. There, the modifier adds a bar of its own to the page, so
the page ends above it. The pinned **Log set** button sits on top of that bar.

iOS scrolls only the text of an edited field into view. The bar keeps 24
points clear above it for the field's box and its − and + buttons. If the page
has another bar in between, that bar has to do it: pass `room: 0`.

iOS doesn't scroll when a field with several lines grows or its cursor moves
to another line. The modifier does, on iOS 18 too. It follows the cursor's
line, because a long note can be taller than the space above the keyboard.

## Verification on Gaius

Run from a committed checkout. Use the pinned Xcode 26.3 (17C529), Swift
6.2.4, SDK 26.2 and simulator runtime 26.3.1 (23D8133). The standard suite
uses iPhone 17. It retains the original 68 UI methods, adds three controls
tests and excludes the separate visual overlay.

```sh
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/ControlsTests \
  -only-testing:WorkoutGuyUITests/TrainingTests/testOfflineRoundRetryReopenAndUndo
ios/scripts/verify.sh
```

The interaction tests measure label ink and control frames, exercise
first-focus replacement, caret insertion, refocus, quick fills, decimal
reps and clearing back to a suggestion. Keep the existing 1 pt double-tap
position assertions and offline launch guard.

## Visual overlay

Use a disposable iPhone 14 with a 390 × 844 pt portrait display at 3×.
Verify the available device type and runtime build with simctl first.
The visual runner rejects images outside 1170 × 2532. Keep the same
simulator settings, English US locale and software keyboard across runs.
Run serially. No network service or signed-in data is required.

The preparation script requires Python 3.12+ or a build with tarfile data filters.
It exports a local commit to a fresh temporary
directory. It overlays the same fixture and two visual methods on both
versions. It disables UIKit and SwiftUI animations in that export, sets
the appearance and system text size, hides the fading scroll indicator
on the workout list and gives the home title a test-only
scroll gesture for the large actions screenshot. It leaves this checkout
and the Xcode project untouched. Use the candidate script for both exports.
The before revision is 42141276eabbbd7725d044a28df6a4ec4868120f.

```sh
set -eu
xcodebuild -version
xcrun simctl list runtimes
xcrun simctl list devicetypes
out=$(mktemp -d)
echo "$out"
udid=$(xcrun simctl create Controls com.apple.CoreSimulator.SimDeviceType.iPhone-14 \
  com.apple.CoreSimulator.SimRuntime.iOS-26-3)
trap 'xcrun simctl delete "$udid"' EXIT
xcrun simctl bootstatus "$udid" -b
xcrun simctl status_bar "$udid" override --time 09:41 --batteryState charged --batteryLevel 100 \
  --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --dataNetwork wifi
xcrun simctl ui "$udid" content_size large
xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" increase_contrast disabled
for version in before HEAD; do
  source_dir=$(python3 ios/VisualTests/prepare.py "$version")
  echo "$source_dir"
  for pass in 1 2; do
    xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" \
      -scheme WorkoutGuy -destination "id=$udid" -configuration Debug \
      -derivedDataPath "$out/$version-build" -parallel-testing-enabled NO \
      -only-testing:WorkoutGuyUITests/ControlsVisualTests/testScreenshots \
      -resultBundlePath "$out/$version-$pass.xcresult" CODE_SIGNING_ALLOWED=NO
    xcrun xcresulttool export attachments --path "$out/$version-$pass.xcresult" \
      --output-path "$out/$version-$pass"
  done
done
# source_dir now points at the candidate. Keep audit failures separate.
xcodebuild test -project "$source_dir/ios/WorkoutGuy.xcodeproj" \
  -scheme WorkoutGuy -destination "id=$udid" -configuration Debug \
  -derivedDataPath "$out/HEAD-build" -parallel-testing-enabled NO \
  -only-testing:WorkoutGuyUITests/ControlsVisualTests/testAccessibility \
  -resultBundlePath "$out/audit.xcresult" CODE_SIGNING_ALLOWED=NO
```

Each state starts a fresh UUID-scoped offline one-off workout at
1800000000000 ms in America/New_York. The fixture requests Accessibility 1
through UIKit for large captures so XCTest can still vary Dynamic Type.
After keyboard scrolling, XCTest reported Dynamic Type and clipping issues
without matching elements. The matrix now backgrounds and reactivates the
same workout, checks the typed values and requires a byte-identical frame
before capturing or auditing it. All audit types run without an issue filter.
This covers the foregrounded screen. Check live scrolling with VoiceOver
separately. Attachments contain the original PNG data. No workout is logged. Use these inputs for web comparisons.

| State | Exercise | Drafts |
| --- | --- | --- |
| empty | Press | Empty, 20 kg and 12 reps suggested |
| typical | Press | 42.5 kg and 8 reps |
| long | Slow tempo glute bridge with controlled lowering and overhead reach | Reps only, 1234.5 |

The expected attachment names follow
`controls-{empty,typical,long}-{dark,light}-{default,large}`.
Default is Dynamic Type Large. Large is Accessibility 1 and adds an
`-actions` capture for each state. Expect 18 named images per revision.
Use the attachment export manifest to recover names. Require two stable
runs, complete pairs, clean accessibility audits and review of native
before/after diffs alongside web references. Treat changed pixels as
pending human review. Do not auto-approve or overwrite references.
Record the revision, runtime, toolchain and exceptions with the gallery.
Check VoiceOver order, keyboard dismissal and caret movement on a phone
before release. The simulator audit covers the visible screen, including
surrounding controls that predate this slice.

## Desktop comparison and approval

From the root with Playwright Chromium and Python 3 with Pillow installed,
use a fresh output directory. The web capture uses the local Vite app with
sync disabled. A 165% root size approximates larger text for web review.
Only the native images participate in the snapshot gate.

```sh
out=$(mktemp -d)
CONTROLS_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/playwright.config.ts
python3 ios/VisualTests/gallery.py "$after" --before "$before" --web "$out/web" --gallery "$out/review.html"
python3 ios/VisualTests/gallery.py "$after"
```

Set `before` and `after` to the two Gaius export directories containing the
18 named PNGs each. The gallery is self-contained and always available for
review even when snapshots change. The last command separately fails on
missing, extra or changed images against `ios/VisualTests/References`.
Only promote Gaius captures after visual approval. Include the simulator
manifest, comparison result and approval reason with each reference change.
