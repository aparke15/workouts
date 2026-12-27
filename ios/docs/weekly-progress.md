# Offline weekly Progress

The chart starts on the current Sunday week. Tap a column, drag across it,
use the week arrows or adjust the chart with VoiceOver. Changing the measure
keeps the selected week. The tiles always show this week. The Muscles section
has its own week selection. Both sections refresh on day change, significant
time change and foreground entry. The clock button jumps to exercise history.

The SQLite history read uses the shown space. Finished workouts count by end
time and contribute active milliseconds, rounded to minutes after summing.
The streak counts consecutive weeks with a workout, including weeks outside
the chart. An empty current week does not break it. Sets count by their own
log dates. A newer skip can win, warm-ups do not count and zero actuals do.
A deleted program hides its history. Archived exercises and missing exercise
rows do not erase sets. Muscle credit still needs exercise data.

## Focused verification

From the repository root, use the pinned Node version and pnpm. The Vitest
case invokes liveTraining, latestPerPlan, weeklySummary and weekStreak.
The Swift test reads the same records and compares every bucket and streak.
To intentionally refresh the fixture use WRITE_WEEKLY_CASES=1 on the Vitest
command and review the diff.

~~~sh
nvm use
pnpm exec vitest run scripts/ios-library/weekly-progress.test.ts scripts/ios-library/muscle-map.test.ts src/domain/stats.test.ts
swift test --package-path ios/WorkoutKit --filter 'WeeklyProgress|Muscle'
ios/scripts/verify.sh -only-testing:WorkoutKitTests/WorkoutStoreTests/testWeeklyProgressArchivedExerciseAndDeletedProgramAcrossReopen -only-testing:WorkoutGuyUITests/WeeklyProgressTests -only-testing:WorkoutGuyUITests/MuscleMapTests -only-testing:WorkoutGuyUITests/NavigationTests/testWorkoutDraftAndCalendarSelectionSurviveTabChanges -only-testing:WorkoutGuyUITests/GuideTests/testProgressGuideReturnsToExpandedExercise
~~~

## Review captures

Use the [navigation pins](navigation.md) on Gaius and a committed candidate.
The script exports 435df34 and HEAD into disposable directories, runs each
16-state matrix twice and performs the unfiltered candidate accessibility
audit. The Progress and squat fixtures finish a real synthetic one-off with
three sets of 20 kg × 12. Squat scrolls to the muscle section to check both
figures. Duration shows 1h 15m this week beside 3h last week. The optional
label above the current bar must fit its own column. Selected adds eleven earlier weeks of synthetic
history at the reader boundary in both exports. The chart chooses Time two
weeks back (three workouts, nine sets, 1h 15m). The old screen has no chart.
The local Playwright capture writes equivalent rows to disposable IndexedDB
and picks the same column with a pointer. It uses Chromium at 390 × 844,
3× scale, America/New_York, sync off and external requests blocked.

~~~sh
WEEKLY_PROGRESS=1 bash ios/VisualTests/navigation.sh
# Use the results directory printed by that command as $out.
for side in before HEAD; do
  python3 -B ios/VisualTests/gallery.py --weekly "$out/$side-2-png" --references "$out/$side-1-png"
done
WEEKLY_PROGRESS=1 NAVIGATION_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/navigation.config.ts
python3 -B ios/VisualTests/gallery.py --weekly "$out/HEAD-1-png" --before "$out/before-1-png" --web "$out/web" --gallery "$out/weekly.html"
~~~

Both candidate passes are checked against the four shared Progress images
in NavigationReferences and the twelve additional images in WeeklyReferences.
Use `python3 ios/VisualTests/gallery.py --weekly "$out/HEAD-1-png"` to repeat
the check. Review changes and obtain approval before replacing references.
In the evidence branch
the corresponding folders are ios/VisualTests/WeeklyEvidence/before, after
and web. Browser large text uses the navigation harness's 165% root size.
Manual VoiceOver, physical device and real midnight checks remain separate.
