# Exercise history, charts and personal records · #121

Open Progress and use the clock beside the muscle map to jump to exercise
history. Search by name or an exact library alias. Choose a logging method
or period to limit the list, chart, records and sessions. The training-day
count above the filters always covers the last four weeks. A day with several
workouts counts once. A day with only warm-ups does not count.

Tap an exercise for the chart and session cards. Tap or scrub the graph,
use Earlier and Later, or adjust it with VoiceOver. Two sessions with the
same timestamp remain individually selectable. You can also consult history
from a running workout or a program, day or goal editor without saving the
draft first. From Progress, open a completed set to [correct or clear the
result](workout-corrections.md#correct-a-set-from-progress). You can undo the
change for five seconds.

## How sets count

- The local space owns its history. For each plan, the most recently updated
  live log wins, with the larger UTF-16 identifier breaking ties. Apply that
  rule before removing skips. Include retired exercises from live programs,
  exclude templates and deleted programs, and keep each exercise and week
  together. Use the library's normalized history key across programs.
- Session rows retain the original weights and counting conventions. For
  charts and records, convert each weight to the latest exercise's unit and
  round it to a tenth before comparing sets. The heaviest set wins, with
  reps breaking a tie. The chart's volume is the sum of weight times reps.
- Personal records use work sets, including drops. Warm-ups remain visible in
  the session. An estimated one-rep max uses the Epley estimate for two to
  twelve reps and the actual weight for a single. Higher reps have no
  estimate. The first occurrence keeps the date of a tied record.
- Timed holds use the longest duration. For circuits, compare completed rounds
  first and extra reps second. Extra reps stay with their round count. A
  longer interval can be charted without treating it as a record.
- The live announcement compares a newly committed work set with earlier
  local days. A first result, skipped set, correction or failed save produces
  no announcement. Nothing about the announcement is written to SQLite. Undo
  and recovery continue to use the saved workout and log rows.

## Focused checks

From the repository root on Gaius, use a fresh replay directory. Vitest reads
the Swift export and recomputes its series and records from the original
rows using the web repository's filtering and calculation functions. The
cross-runtime test skips when no directory is provided.

~~~sh
export EXERCISE_PROGRESS_REPLAY_DIR=$(mktemp -d)
ios/scripts/verify.sh --filter 'ExerciseProgressTests|testExerciseRecords' \
    -only-testing:WorkoutKitTests/WorkoutStoreTests/testExerciseRecordsOnlyCompareEarlierDaysAndWinningLogs \
    -only-testing:WorkoutKitTests/WorkoutStoreTests/testExerciseRecordsWarmupDropAndUndoRecomputeFromLiveRows \
    -only-testing:WorkoutGuyUITests/ExerciseProgressUITests
pnpm exec vitest run --dir ios ios/scripts/exercise-progress.test.ts
unset EXERCISE_PROGRESS_REPLAY_DIR
~~~

## Visual checks · #123

The disposable app uses synthetic data with a fixed clock and time zone.
Compare the exercise list, estimated max, volume, timed hold, rounds, a long
exercise name and a warm-up-only session. Each has Midnight and Paper
captures at default and larger text sizes. The earlier app shows the prior
inline history. The iPhone sheet adds explicit navigation buttons, metric
and date filters and access to older logging methods on a shared history.

~~~sh
bash ios/VisualTests/exercise_history.sh
# Set out to the directory printed by that script.
EXERCISE_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/exercise.config.ts
python3 -B ios/VisualTests/gallery.py --exercise "$out/after-first-png" \
    --before "$out/before-first-png" --web "$out/web" --gallery "$out/history.html"
~~~

Use the pinned iPhone 14 simulator, iOS 27.3 and Xcode 27.3. Compare both
capture passes byte for byte and run unfiltered accessibility audits.
Review the [combined gallery](offline-training.md) before approving new images. Check VoiceOver,
scrolling while scrubbing, focus return and live announcements on a phone
before release.
