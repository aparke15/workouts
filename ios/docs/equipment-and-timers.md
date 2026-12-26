# Loading, timers and unweighted exercises

[Back to the iPhone guide](../README.md)

These sections record the scope and checks for each implementation step.
See [current coverage](../../docs/specs/iphone-personal-coverage.md) and
[the migration plan](../../docs/specs/iphone-plan.md) for follow-up work.

- [Plates and warm-ups (#121)](#plates-and-warm-ups-121)
- [Standalone timers (#121)](#standalone-timers-121)
- [In-workout intervals (#121)](#in-workout-intervals-121)
- [Timed sets (#121)](#timed-sets-121)
- [Reps-only workouts (#121)](#reps-only-workouts-121)

## Plates and warm-ups (#121)

Open **Bar and plates** from Home or Workout options. Set the barbell
weight and available pairs separately for pounds and kilograms, then tap
**Save plates**. Switching units keeps both drafts. Cancel drops both.
The defaults are 45 lb and 20 kg. Choose from the common bars or enter
0–1000. Keep 1–12 plate sizes per unit, including sizes already present
from a file. The calculator assumes unlimited pairs of each size.

The settings screen opens in the account unit (lb if unset) or the
exercise unit when entered from the logger. It saves only changed units,
merges unrelated account fields and checks the reviewed inventory in
the write transaction. A changed inventory for the same unit requires
review. A failed storage write can retry. Settings use the existing
account pending versions, sync ownership and Files records. The app
remains offline. The phone uses an explicit save where web applies each
tap immediately.

Choose a **Bar** when adding a weighted exercise. **Automatic** uses
the name and built-in library. In a workout use **Workout options → Edit
bar and weight** for the current weighted exercise, including imported
and one-off exercises. This changes the bar, unit and starting weight,
regenerates eligible goals and clears last-set undo. It leaves manual
overrides, existing logs and the numeric progression increment alone.
Changing the unit does not convert numbers. New native exercises still
start in kg with a 2.5 increment. EZ bars weigh 25 lb or 10 kg and trap
bars weigh 55 lb or 25 kg. **No bar**, per-side weight, and nonweighted
metrics hide both the plate line and ramp.

- The line follows the actual weight and the plus/minus buttons use the
  exercise increment (5 if zero). A lighter weight shows the empty bar
  warning. Tap a load to see plates per side or fill the field with a
  nearest load. Previewing a different bar is temporary. **Change plates
  in settings** opens the saved inventory. No load selection logs a set.
  The web calculator limit is 2000. Longer stacks above 16 plates per
  side use a grouped text breakdown in place of a drawing.
- Expand **Warm-up** above the logger to check off the bar, then 50%,
  70% and 85% of the first effective goal weight. With no goal, use
  the last completed working weight for this exercise. Each step rounds
  down to a loadable weight. Duplicate steps and steps at or above work
  are omitted. A work log or skip hides the ramp.
- **Go to** in Workout order changes the next exercise without logging.
  The checkmarks follow step positions for that exercise within this
  workout, including after navigation, pause and relaunch. They live
  only in the local session checkpoint, which accepts older sessions
  without ticks. Web uses tab storage. Finish or discard clears the
  checklist. Ticks never affect progression, history, rest or backups.
  The summary counts only checked steps still on screen. For example,
  check only step four at 225 lb, then reduce the starting weight to
  50 lb. The remaining bar step is unchecked, with no steps done.
  Restoring 225 lb shows the fourth check again. This corrects the web
  summary, which counts hidden checks up to the current ramp length.
- After **Use result** or a return to the pre-run interval draft, **Go
  to** asks before discarding that unlogged result. **Keep result** stays
  on the current set. **Discard and go** changes focus and removes the
  checkpoint in one write. The store checks the space, workout revision,
  source result, exercise and plan, and the exact destination set before
  each attempt, including retries. An active timer prevents navigation.
  Typed edits after a fill remain local to the displayed set until saved.

[GymFloorTests](../WorkoutKit/Tests/WorkoutKitTests/GymFloorTests.swift)
check real SQLite writes, stale inputs, rollback, ownership, pending
versions, mixed days, relaunch, logs, goals and backup round trips.
The six `testGymFloor…` [simulator journeys](../WorkoutGuyUITests/TrainingTests.swift)
exercise the first four [web scenarios](../../e2e/gym-floor.spec.ts)
with synthetic local workouts. They include failed settings save and
retry, nearest loads, changing the preview bar, a dumbbell exercise,
the kg EZ override, initial collapse, ramp changes, navigation and relaunch.
They also check interval cancellation, failed discard and retry.
[IntervalSetTests](../WorkoutKit/Tests/WorkoutKitTests/IntervalSetTests.swift)
exercise rollback across reopen, stale confirmations after a new result
or a change to either slot, and navigation between two AMRAP exercises.
Hardware VoiceOver, large-text checks and live second-phone sync remain open.

Run the [independent comparison](../scripts/gym-floor.test.ts) from the
repository root with web dependencies installed.

```sh
export GYM_REPLAY_DIR="$(mktemp -d)"
GYM_STAGE=seed pnpm exec vitest run --dir ios ios/scripts/gym-floor.test.ts
swift test --package-path ios/WorkoutKit --filter GymFloor
pnpm exec vitest run --dir ios ios/scripts/gym-floor.test.ts
```

Web runs the real account and exercise repository against synthetic
IndexedDB. Swift independently creates its own settings and edits a
weighted exercise. The comparison checks 14 equipment decisions, bar and
plate options and 132 load and ramp results. It checks the independent
exercise load fields and account rows, parses the native backup on web
and compares the original web exercise rows including IDs after a Swift
restore and re-export.

## Standalone timers (#121)

On Home, open **Timers** outside a workout. Choose Tabata, EMOM or AMRAP
to try a preset, or **Build a HIIT timer** to start with alternating
40-second work and 20-second rest blocks. Edit, label, repeat or reorder
blocks with the same editor used for workout sets. **Start timer** runs
even without a name. Name it and tap **Save timer** to keep it. **Back
to timers** drops uncommitted edits. Edit a saved timer by name or start
it directly with its play button. Reducing **Times through** to one hides
the rest between repeats but keeps its last valid duration, including
across a trial or save. An incomplete or out-of-range edit reverts to
the last valid input when the field disappears. The most recently changed timers appear
first. Confirm **Delete timer** and use **Undo delete** on the returned
list to restore the original ID with a new pending version. Undo requires
the unchanged review and is unavailable after another write, closing
Timers or relaunching.

**Get-ready countdown** offers Off, 3, 5 or 10 seconds. The web default
of five seconds now applies when no setting exists. Timed sets and
in-workout intervals share this preference. Rest starts immediately.
A run takes a copy of the prescription and countdown at start. Pause,
resume, skip, count rounds or end early. The first observed finish freezes
elapsed time. **Done** returns to the trial editor or saved list. Clock
changes and interruptions follow the interval rules below. Neither a
timer nor its result creates a workout, log or history entry.

Saved timers, deletions and settings use the owner's account records,
including backup and pending versions. Only the active run and its trial
draft survive locally outside those records. Relaunch resumes the run
silently, including pauses and observed finishes. A trial retains the
name exactly as typed. The runner title and saved name trim surrounding
whitespace separately.

If a write makes the editor stale, **Save** and **Start timer** return
the draft for review without writing or starting anything. An unchanged
source keeps its ID. A changed or deleted source offers **Save as copy**
and cannot be overwritten or deleted from that draft. This also applies
when returning from a trial. Recovery requires the same owner, space,
generation, connection and authority, with no competing workout or run.
A storage failure allows an explicit retry with the original timestamp
and another review check. Forgetting an account removes its run and
preserves the anonymous checkpoint.
There is no background alarm, automatic save of an idle editor, or live
account access. Test locked-screen behavior, audio interruptions, larger
text and VoiceOver on hardware.

[Store tests](../WorkoutKit/Tests/WorkoutKitTests/StandaloneTimerTests.swift)
use deterministic timestamps and SQLite for concurrent writers, crossover
between timers and workouts, account isolation, versioned undo, failed
writes, cancellation, reopen, migration and Files round trips.
[Lifecycle tests](../WorkoutKit/Tests/WorkoutKitTests/LifecycleTests.swift)
forget an account with a live run and check isolation after reopen. The five
standalone [simulator journeys](../WorkoutGuyUITests/TrainingTests.swift)
cover a paused Tabata trial across relaunch, a failed save and retry,
edit, delete, undo, expiry on rerun, a labelled HIIT build with AMRAP,
cancelled edits, hidden rest after reducing repeats, whitespace in trial
names and stale submission recovery with an explicit copy.

Run the [synthetic comparison](../scripts/standalone-timers.test.ts) from
the repository root with web dependencies installed.

```sh
export TIMER_REPLAY_DIR="$(mktemp -d)"
TIMER_STAGE=seed pnpm exec vitest run --dir ios ios/scripts/standalone-timers.test.ts
swift test --package-path ios/WorkoutKit --filter StandaloneTimer
pnpm exec vitest run --dir ios ios/scripts/standalone-timers.test.ts
```

Web uses its account repository, undo and phone backup against synthetic
IndexedDB. Swift independently saves the four presets, stores a hidden
30-second rest at one repeat, edits and restores a deleted Tabata timer,
then deletes another timer. The comparison checks list order,
summaries, durations, timestamps, settings and tombstones. Independent
creation ignores generated IDs only. Importing the web file twice and
exporting again preserves the entire account section including IDs.
The interval comparison below exercises the shared runner.

## In-workout intervals (#121)

Choose **Timer** when adding an exercise to a program or a running
workout, including a one-off. Each set runs the full prescription.
Start with Tabata or add a block, then remove, reorder or label blocks.
Use seconds, minutes or m:ss. The editor allows up to 30 blocks, 100
rounds, 20 repeats and four hours of phases. A final rest is trimmed.
Each new timer exercise starts with one set. Imported timers and repeated
one-offs use their saved prescriptions.

| Prescription | Editable result |
| --- | --- |
| Tabata | Reps in the lowest round, entered by hand |
| EMOM | Completed rounds across repeats, initially all rounds |
| AMRAP | Counted rounds plus manually entered extra reps |
| Plain work or several non-rest blocks (HIIT) | Seconds excluding countdown and pauses, initially the full timer |

Rest blocks around a single distinctive block keep its result type.
The workout stopwatch continues during interval pauses. Starting the
timer dismisses any set rest. Choose **Get ready** to override the saved
countdown for this run. **Skip phase** advances to the next boundary,
counting the skipped time and any skipped EMOM round. Skipping the last
phase ends early. **Use result** fills the fields. **Discard timer result**
returns to the pre-run draft. Only **Log set** or **Skip set** writes a
set log. A skipped set has no actuals. Zero is a recorded attempt.
The history shows seconds, reps or rounds with extra reps where present.
Rounds rank before extras, which do not count toward a separate reps best.

[IntervalRun](../WorkoutKit/Sources/WorkoutDomain/IntervalRun.swift) takes
timestamps in milliseconds and a validated timeline. It has no dependency
on SwiftUI or a workout. [WorkoutInterval](../WorkoutKit/Sources/WorkoutStore/WorkoutInterval.swift)
checkpoints starts, transitions, round counts and results in the local
active session, outside export and sync. A paused run stays frozen across
relaunch. Skipping while paused defers the new phase cue until resume.
Returning to the foreground does not replay missed cues. Background
delivery is not guaranteed. Changing the device clock can affect elapsed time.

Ordinary ticks do not write to SQLite. The first observed finish freezes
the result before **Use result** becomes available. A 280-second timer
with three seconds of countdown reports 487 seconds if the first tick
past the end arrives at 490 seconds. A finish observed at 283 seconds
still reports 280 after a later relaunch. Remaining time stops at zero
in both cases. A failed checkpoint can retry the same observation. If the
process terminates before it commits, the next launch can recover only the
previous checkpoint. An elapsed result above 100000 seconds can be
discarded or corrected in the editor before logging.

The transaction checks the shown space, workout revision, next slot,
exercise and plan again. A changed prescription retires the old clock.
Advance, undo and discard drop the checkpoint. A failed save rolls back
and leaves retry available. Pausing the workout or editing a note keeps
the current set's typed values while refreshing the revision for submission.
Typing after a fill is transient until logging or starting a new run. Timer sets have no manual goal, last-set type,
per-side field or quick swap.
Sign-in and signed-in restore stay disabled.

[IntervalSetTests](../WorkoutKit/Tests/WorkoutKitTests/IntervalSetTests.swift)
cover injected clocks, real SQLite reopen, mixed metrics, repeated one-offs,
changed rows, wrong space, rollback, retry, undo and history.
[TrainingTests](../WorkoutGuyUITests/TrainingTests.swift) exercise Tabata
pause and resume, AMRAP counting across launch, note edits and failed
logging, a short foreground EMOM, and late wake, discard and delayed
acceptance under the offline launch guard. Verify lock,
audio, interruption, VoiceOver and large text on a physical phone.

From the repository root with web dependencies and Playwright Chromium installed, use a fresh
directory for the synthetic [comparison](../scripts/interval-sets.test.ts).

```sh
export INTERVAL_REPLAY_DIR="$(mktemp -d)"
INTERVAL_STAGE=seed pnpm exec vitest run --dir ios ios/scripts/interval-sets.test.ts
swift test --package-path ios/WorkoutKit --filter Interval
pnpm exec vitest run --dir ios ios/scripts/interval-sets.test.ts
```

The seed uses web forms' defaults and repository writes. Swift separately
creates the mixed program, imports the web file into another database and
exports both after training. A [test harness](../scripts/interval-runner.tsx)
bundles the production React IntervalRunner into an offline Chromium page.
Both platforms receive the same synthetic timestamps and button presses.
Five runs compare completion, seconds, counted rounds and EMOM rounds,
including paused skip, early stop, ordinary expiry, delayed wake and delayed
acceptance. The web logs use the component's returned results plus manual
Tabata reps and AMRAP extras. The test also compares four timelines with a
three-second countdown at every whole second through one past expiry. It
checks seven exercises, sixteen plans and eight logs per path, including
the return through web import. IDs and dates differ. Membership and slot
references are verified before comparison by order, week and set number.

## Timed sets (#121)

Choose **Time** when adding an exercise to a program or running workout,
including a one-off. The initial range is 30s-45s. Enter a positive time
or range such as 45s, 30-45s or 1m-2m. The upper end sets the generated
goal. **Seconds per side** follows the library guess until changed.
The last set can be normal or to failure. **Set manual goal** accepts
seconds, including zero, for this week or future weeks. **Reset to
generated** clears the choice. A timed history offers the longest working
set from the latest session and a different all-time best. Last and Best
use plain seconds or reps because earlier sessions can count sides
differently. Tapping a suggestion copies the number without converting it.
The current goal and entry field retain their own per-side labels. Zero
remains visible in history and never sets a record.

- Enter seconds or adjust by five. The stepper rounds edits to hundredths.
  An untouched goal keeps its stored precision. **Reset to goal** resets
  only the draft. Valid stored values run from 0 through 100000 seconds.
- **Start timer** uses the saved countdown (0, 3, 5 or 10 seconds, default
  5). Cancel during the countdown to keep the field. The timer counts up
  past the goal. **Stop timer** fills whole elapsed seconds. **Log set**
  saves the field, including when the timer is running. **Skip set**
  saves no actual values. Neither reaching the goal nor stopping commits.
- Workout pause blocks logging and skipping. The set timer keeps measuring
  wall time independently of pause and rest. A failed save can retry the
  captured value. The store checks space, workout revision, exercise and
  plan again, including a same-ID goal change. Adding or removing a later
  set can also change a planned failure or AMRAP. The next and selected
  set commands check that type in the write transaction. A changed type
  clears the draft and prompts review. A sibling goal edit that leaves
  the type unchanged allows retry. Reopening restores committed sets
  and undo. Switching sets or terminating drops the unsaved draft.
- The timer reads the clock again on return to the foreground. A start
  cue is only due in the first second after countdown. A later tick
  still measures elapsed time and can signal the goal once. Audio and
  accessibility announcements are foreground aids. There is no background
  cue delivery guarantee. Change the countdown under **Timers**.
  Check sound, silent mode, interruption, large text and VoiceOver on a
  physical phone. Sign-in and signed-in restore remain disabled.

[TimedSetTests](../WorkoutKit/Tests/WorkoutKitTests/TimedSetTests.swift) inject
milliseconds for countdown, cancel, elapsed time and one-shot cues. SQLite
cases cover creation, import, mixed supersets, next and selected writes,
rest, stale plans and metrics, rollback, retry, undo, one-off repeat, swap
and history. The sibling tests inject a failed write, change the last
plan and retry across reopen. The clock tests sample 0, 999, 1000 and
15000 milliseconds after countdown.

Offline simulator coverage includes these journeys.

- `testTimedSetStopFillRetryUndoAndRelaunch` uses an isolated debug
  clock. Stopping at 7.25 seconds replaces a one-second goal with seven
  seconds. The test reads seven back after retry and relaunch, then
  cancels a countdown with 23.5 seconds still in the keyboard entry.
- `testTimedSetHistoryKeepsBilateralSuggestionNeutralForPerSideGoal`
  logs the typed 60 seconds while timing, checks the next timer is idle
  and opens the earlier result from a new per-side exercise.
- `testTimedSetStaleLastSetRefreshesDraft` removes a sibling after the
  screen read, then checks that the refreshed failure set can be logged
  with a fresh draft and timer.
- `testCombinedProgramsKeepIndependentWeeksAndRunningWorkout` runs a
  timed jog and weighted strength on separate program schedules.

The [replay instructions](#reps-only-workouts-121) below cover both metrics.

## Reps-only workouts (#121)

Choose **Reps only** before searching for an exercise in a program, a
one-off or a running workout. The default range is 8–15. The upper end
sets the generated goal. You can count reps per side and plan the last set
as normal, AMRAP or to failure. A swap keeps the metric. Repeating a
one-off copies its prescription. Imported programs use their saved metric
after activation. A day can combine weighted and reps-only movements,
including within a superset.

**Set manual goal** shows the generated count, optional last and best
working-set counts from history, and the effective reps. Pick a value or
enter one, then save. **Apply to future weeks** follows the same set
number, clearing later manual choices on unlogged sets. **Reset to
generated** removes the override. Reps-only goals and actuals accept
finite values from 0 through 100000. A completed zero counts as an attempt.
A skip stores `done: false` without actuals. The required progression
settings travel with the exercise. The creation form omits starting weight
and bar for reps-only exercises. A repeat preserves those fields if they
were present on an older one-off, including in a subsequent phone backup.
Generated reps-only goals, manual edits and actuals omit weight. There is
no automatic load increment. A weighted exercise may also omit starting weight. Its
logger falls back to the latest judged load, then zero, and records the
weight used.

**History** shows groups that include a reps-only or timed exercise. Like web, it
normalizes names and resolves an alias only when the catalog metric matches.
Identical normalized names can therefore combine different metrics. The
newest exercise record sets the label, unit and metric, even without a log.
Shared histories identify the latest metric and each session's source.
A weighted 80-rep set followed by a reps-only 8 can yield **Last 8** and
**Best 80**. With a weighted head, the last and best suggestions use the
heaviest working sets after unit conversion. Ties favor more reps. A
reps-only goal takes only the suggested count. Timed and interval heads
offer no reps shortcut.

History first filters out deleted logs and logs outside live programs,
then keeps the newest log per plan. A skip can supersede an older result.
The exercise and week identify a session. Archived exercises and zero
attempts remain visible. Templates are excluded. Warm-ups and interval
rounds cannot set a reps record. The calendar keeps its own date filters.

[SQLite tests](../WorkoutKit/Tests/WorkoutKitTests/RepsOnlyTests.swift) cover
import, both directions of a synthetic metric change during a workout,
out-of-order selection, stale swaps and skips, undo, rest, failed writes,
reopen, retry, history and one-off give-back. The command checks both the
submitted fields and the metric observed by the workout screen. An exit
can still finish early or discard. Offline simulator tests
`testMixedRepsOnlyRetryUndoAndHistory`, `testRepsOnlyOneOffAndRepeat` and
`testRepsOnlySharedHistoryFillsRepsWithoutWeight` use the network guard
and synthetic stores.

To reproduce the [web comparison](../scripts/reps-only.test.ts), run from the
repository root with the web dependencies installed and Xcode selected.

```sh
export REPS_REPLAY_DIR="$(mktemp -d)"
REPS_STAGE=seed pnpm exec vitest run --dir ios ios/scripts/reps-only.test.ts
swift test --package-path ios/WorkoutKit --filter 'RepsOnly|TimedSet'
REPS_STAGE=compare pnpm exec vitest run --dir ios ios/scripts/reps-only.test.ts
```

The initial web run creates the input files in fake IndexedDB. The final
run checks five paths.

- Import the web program, edit and reset goals, log zero, 17, a skip and
  a weighted set, reopen SQLite and export. Web independently applies the
  edits and compares eight plan slots and four logs after reimport.
- Create a second program independently with the Swift form's input builder
  and SQLite commands, and with web ExerciseForm defaults and repository
  commands. Compare ten slots and five logs before and after web reimport.
  Exercise order, day and slot references normalize generated IDs. The
  comparison checks superset membership, progression, rest, per-side
  settings, last-set type, notes and omitted versus zero values.
- Restore a legacy one-off, repeat it, log zero and reopen. Compare its
  backup with a web repeat, including the saved bar and starting load.
- Feed the SQLite history cases into web `loadStatsInput`, `buildHistories`
  and `quickFills`. Compare the sessions, records and suggestions including
  reversed metric order, aliases, unlogged heads, ties and deleted rows.
- Create a timed superset with reps and a weighted exercise independently
  on web and phone. Also import the unlogged web file and activate it.
  Compare ten slots and five logs from each SQLite path with web, both
  directly and after web reimport. This covers zero, skip, a 61.25-second
  last set to failure, propagation, per-side settings and quick fills.

IDs and dates differ by design. The native creation comparison exercises
the form's submitted values and the store. The simulator covers typing
and saving. Ordinary Swift runs create local inputs without a replay folder.

**Open work.** Use web for editing earlier logs,
changing set types during a workout, and full history search and charts.
The form filters library results to the selected metric. It starts with
at least one set. Weighted goal reps remain positive whole numbers in the
phone editor. The unsigned simulator cannot establish physical VoiceOver,
large text or real service behavior. Authentication and signed-in restore
remain disabled.
