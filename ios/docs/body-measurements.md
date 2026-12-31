# Offline body weight and body fat

In Progress, scroll below Muscles and choose **Log**, or choose **Log weight**
on the Workout tab. Select a local calendar
day and enter weight (1–1,500 lb or kg), body fat (1–80%), or both. Future
days are unavailable. Changing days reloads that day’s saved values. An
existing day keeps its stored unit. Save replaces both fields, so clearing
one removes it. Cancel leaves the database untouched.

Recent entries show the original units. Tap one to edit, or delete and use
Undo within five seconds. Undo is temporary. After expiry or relaunch,
re-entering the day creates a newer value under the same ID. The list starts
with seven entries and can expand. The display unit only affects this view
and the initial unit for a new day. It leaves account settings alone.

The chart plots each weigh-in’s trailing seven-calendar-day average. Tap
the line or use the earlier and later buttons. The latest weight and fat
can come from different days. Conversion precedes averaging. The signed
change compares the latest average with the last average at least 30 days
earlier. The native and web calculations use local midnight with half a
day of tolerance across daylight saving changes.

The standard app still opens only its anonymous local owner. Body entries
belong to that owner’s account record set, outside space history and program
exports. Full backups contain these private values, including deletion
records. Protect those files. Restore includes them only with account data
selected. Backgrounding hides the native measurement views. This does not
prevent screenshots.

With the synthetic account provider, personal and client roles can edit the
signed-in owner’s journal. A trainer viewing a client sees no personal
journal. A separate read-only client view would need explicit sharing.
Changing grants clears tab state. A sync refresh can keep an unexpired Undo
only for the exact deletion on the same connection and in the same space.
Live sign-in stays disabled. HealthKit and circumference tracking are outside
this feature.

## Focused checks

From the repository root, use the pinned Node version. The web test writes
to disposable IndexedDB via the actual account functions and calculates
both units with bodyTrend and trendChange. Swift applies the input actions
to an independent SQLite store and compares the resulting times, weights,
averages, latest body fat and changes. Set WRITE_BODY_CASES=1 on the Vitest
command only to regenerate the fixture and inspect its diff.

~~~sh
nvm use
pnpm exec vitest run scripts/ios-library/body-progress.test.ts src/domain/body.test.ts src/db/account.test.ts
swift test --package-path ios/WorkoutKit --filter 'Body|WeeklyProgress|Muscle'
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/BodyMeasurementTests -only-testing:WorkoutGuyUITests/WeeklyProgressTests -only-testing:WorkoutGuyUITests/MuscleMapTests -only-testing:WorkoutGuyUITests/GuideTests/testProgressGuideReturnsToExpandedExercise
~~~

## Review gallery

Use the [navigation simulator settings](navigation.md) and a committed
candidate. The export overlays seed isolated stores from the same synthetic
body.json on aa8b7c6 and HEAD. The baseline ends at exercise history.
The candidate scrolls to Body weight. Each pass covers empty and populated
journals in both appearances at default and Accessibility 1. The candidate
also runs unfiltered accessibility audits. Before each audit, XCTest checks
that the heading and Log control are hittable and fully between the fixed
header and tabs. It attaches the settled frame. The script checks those
eight frames against both candidate capture passes. The Playwright capture runs a
local app with external requests blocked and the same clock and inputs.
Both platforms use 390 × 844 points at 3× in America/New_York.

~~~sh
BODY_PROGRESS=1 bash ios/VisualTests/navigation.sh
# Set out to the results directory printed above.
for side in before HEAD; do
  python3 -B ios/VisualTests/gallery.py --body "$out/$side-2-png" --references "$out/$side-1-png"
done
NAVIGATION_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/body.config.ts
python3 -B ios/VisualTests/gallery.py --body "$out/HEAD-1-png" --before "$out/before-1-png" --web "$out/web" --gallery "$out/body.html"
~~~

Both candidate passes must match the eight approved Xcode 26.3 / iOS 26.3.1
images in `ios/VisualTests/BodyReferences`. Compare a new toolchain's
captures with `python3 ios/VisualTests/gallery.py --body "$out/HEAD-1-png"`.
Review any differences before replacing references. The [weekly Progress gate](weekly-progress.md)
continues to use the four approved navigation images and twelve weekly
references. The body gallery does not update them.

For Xcode 27.3 (27C47) and iOS 27.3 (24C64) on iPhone 14, use the separate
[iOS 27.3 references](../VisualTests/References-iOS-27.3/manifest.json).
The December 27 update covers the Progress heading in all eight body
images. The 16 weekly images retain the approval from #195.
Set BODY_PNG and WEEKLY_PNG to the respective capture directories.
Run both comparisons for each capture pass.

~~~sh
refs=ios/VisualTests/References-iOS-27.3
python3 -B ios/VisualTests/gallery.py --body "$BODY_PNG" --references "$refs/body"
python3 -B ios/VisualTests/gallery.py --weekly "$WEEKLY_PNG" --references "$refs/weekly"
~~~

The weekly directory includes the four Progress overview images. The default
comparison paths still use the original iOS 26.3.1 references.
