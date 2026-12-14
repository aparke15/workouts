# Workout Guy for iPhone

This build opens a SwiftUI placeholder without a login or a network request.
The shared `WorkoutGuy` scheme links the local `WorkoutKit` package. All you
need for the simulator is full Xcode with the runtime and device below.

## Verify from the repository root

On Gaius the active developer directory is `/Applications/Xcode.app/Contents/Developer`.
The baseline is Xcode 26.3 (17C529), Swift 6.2.4, iOS Simulator SDK 26.2
and an iPhone 17 running iOS 26.3.1 (23D8133). CoreSimulator groups this
runtime under iOS 26.3.

```sh
ios/scripts/verify.sh
```

The script logs the developer directory, tool versions and available devices.
It uses `/usr/bin/python3` to select exactly one available iPhone 17 on iOS
26.3.x. If none or several match, set `SIMULATOR_UDID` to an available
iOS simulator's UDID from the log. The script uses that same device for
boot and testing. To keep the result bundle at a specific location, set
`RESULT_BUNDLE` to a new `.xcresult` path.

To run the steps manually, choose a UDID from the device list.

```sh
xcrun simctl list devices available
udid="${SIMULATOR_UDID:?Set SIMULATOR_UDID to the chosen device}"
swift test --package-path ios/WorkoutKit
xcrun simctl bootstatus "$udid" -b
result_bundle="${RESULT_BUNDLE:-$(mktemp -d)/WorkoutGuy.xcresult}"
echo "Result bundle: $result_bundle"
xcodebuild test -project ios/WorkoutGuy.xcodeproj -scheme WorkoutGuy \
    -destination "id=$udid" -resultBundlePath "$result_bundle" \
    CODE_SIGNING_ALLOWED=NO
```

The boot step waits for SpringBoard so it can accept the test runner launch
on a cold simulator. For a clean check, run the script in two fresh clones.
The package tests run on macOS and again against the simulator's SQLite.
They use synthetic values and a separate temporary directory for each database.
The UI test launches the app and checks the visible `home.title` heading.
The script prints the bundle path before Xcode starts. Retain failed bundles only
when they contain synthetic data.

## Scope

- `WorkoutDomain` contains Foundation-only workout rules, validation, import and backup planning.
  Callers supply the time, calendar and ID source.
- `WorkoutStore` serializes writes with an actor and uses system SQLite3. Version 1
  establishes the migration table. #118 chooses the final binding and workout schema.
- `WorkoutSync` declares a transport protocol only. No service is configured.

## Domain parity for #118

Run `swift test --package-path ios/WorkoutKit --filter WorkoutDomainTests`
for the macOS tests alone. The shared scheme also runs this target on iOS.
The test target's `Fixtures` symlink points to the repository's
[committed v2 files](../fixtures/parity/v2/manifest.json). SwiftPM processes the
directory at build time, copying the uniquely named JSON files into the test
resource bundle. Both platforms read `Bundle.module`. This works without a host
path in the simulator, a second fixture tree in Git or resources in the app.

`ParityTests.testReplayV2` reads all 20 cases from the manifest, including setup.
The reference is web source `b8ae2e6b2a55ef7921d081eaba47063f80431a9c`,
registry `sha256:8c34b6706e4cf9c8`. See the
[format and value rules](../fixtures/parity/README.md). Each step supplies its
epoch milliseconds and the case's Gregorian calendar and time zone. References
use earlier committed results, including results of skipped steps. Kind-keyed
rows are traversed in manifest order, with unknown keys last in UTF-16 order.
The test compares exact Int64 and Double values, missing fields, nulls, ordered
arrays, error names and messages, and the counted ID draws. Skipped steps advance
the ID counter by the recorded count.

**48 of 127 operations replayed.** This covers all 39 checks independent of
Dexie. The only deferred check is `db.verno`. Nine more operations exercise
domain results with supplied inputs.

- `backup.planRestore` uses initial rows, the prior rename timestamp and the
  committed checkpoint after the first merge. `io.importProgram` checks the
  returned ID, draws and all remapped records against the final rows.
- `workout.activeMs` and `workout.updateWorkoutTimes` use earlier stopwatch
  actions and finished workouts. `views.calendar` and `repo.recommendationsFor`
  use initial records and training inputs from preceding steps.
- `views.afterSet`, `views.typesOf` and `views.exercisePlates` use earlier
  exercise inputs, day projections and logs.

These checks cover calculations only. They do not establish persistence,
transaction boundaries or correctness of the preceding store queries.
`RuleTests` separately checks generated goals, progress, swaps, superset
labels, plates, intervals, references and validation of final snapshots.
Partial checks of skipped steps do not increase the replay count.

The exception list in `ParityTests` is empty. A future exception needs a case,
step, exact replacement outcome and reason approved on #118. Unknown operations,
changed results, unexpected errors and ID differences fail the test. The output
lists skipped operations and their counts for each case.

| Case | Replayed | Skipped |
| --- | ---: | ---: |
| `registry-kinds-and-slot-ids` | 14 | 1 |
| `every-kind-written-by-the-app` | 1 | 13 |
| `malformed-records` | 280 | 0 |
| `tombstones-and-deletions` | 0 | 30 |
| `per-side-sets` | 17 | 13 |
| `set-types` | 14 | 17 |
| `w1-superset-round-undo-retry` | 4 | 24 |
| `program-regeneration` | 0 | 27 |
| `program-states` | 0 | 19 |
| `recommendations-next-goals` | 1 | 22 |
| `w2-workout-timing-pause-resume` | 3 | 19 |
| `w3-quick-swap-give-back-discard` | 1 | 33 |
| `w4-finish-early-twice-midnight-edit-delete` | 8 | 9 |
| `w4-clocks-dst-and-midnight` | 19 | 6 |
| `one-off-days` | 1 | 15 |
| `backup-phone-v1` | 14 | 15 |
| `backup-server-v1` | 2 | 11 |
| `backup-merge-restore` | 32 | 10 |
| `program-export-import` | 12 | 15 |
| `malformed-backup-files` | 16 | 0 |
| **Total** | **439** | **299** |

<details>
<summary>79 operations awaiting store or harness integration</summary>

- `account` — `deleteBodyEntry`, `deleteTimer`, `logBody`, `saveTimer`, `updateAccountSettings`
- `backup` — `applyRestore`, `firstDataAt`, `lastExportAt`, `phoneSnapshot`, `serverSnapshot`, `setLastExportAt`
- `checkIns` — `setCheckIn`
- `db` — `setSetting`, `verno`
- `fixture` — `failAfter`, `markAllPushed`, `refuse`, `updateRow`
- `io` — `exportProgram`
- `notes` — `earlierNote`, `setExerciseNote`, `setNoteReply`
- `oneOff` — `pastOneOffs`, `startOneOff`
- `repo` — `addCycles`, `addDay`, `addExercise`, `addWeek`, `archiveExercise`, `changeSetCount`, `clearGoalOverride`, `clearLog`, `copyProgram`, `createProgram`, `deleteDay`, `deleteProgram`, `endProgram`, `finishDraft`, `getActivePrograms`, `lastWeightFor`, `listDrafts`, `listPrograms`, `listRecentlyDeleted`, `logSet`, `programHasTraining`, `queueNext`, `removeLastWeek`, `removeSet`, `reopenProgram`, `restoreExercise`, `restoreProgram`, `setActiveProgram`, `setGoalOverride`, `setInactive`, `setProgramType`, `setSupersetWithNext`, `updateExercise`, `updateProgram`
- `stats` — `logSetWithOutcome`
- `swap` — `quickSwap`, `swap`, `unswap`
- `templates` — `createFromTemplate`
- `undo` — `undo`, `undoable`
- `views` — `dayView`, `histories`, `logsOf`, `programView`, `validateStoredRows`, `weeklySummary`
- `workout` — `currentSession`, `deleteWorkout`, `discardWorkout`, `finishWorkout`, `pauseWorkout`, `resumeWorkout`, `startWorkout`, `storedSession`

</details>

The equipment index in `WorkoutDomain` uses the normalized names and aliases
from `src/domain/library.ts` and its imported catalog. Refresh it when the
built-in catalog changes. Include barbell-first entries and dumbbell-first
entries that do not also list a barbell.

## Deferred to #118

- Choose SQLite pragmas and a busy timeout with the final binding.
- Bind text and blobs with `SQLITE_TRANSIENT`.
- Test process termination at transaction boundaries and run W1–W4 in airplane mode.
- Replay writes and queries against the store and compare complete row snapshots,
  pending marks, checkpoints and rollback behavior.

## Maintainer decisions

**iOS 18.0 is pending maintainer decision on #116.** This proposed floor
covers the SwiftUI and concurrency APIs used here while keeping iPhones
that cannot move to iOS 26 eligible. Test the oldest supported device
before confirming the floor.

For device builds, provide an Apple account with access to the signing team,
the team ID, a unique bundle ID, a development certificate with its private key
and a provisioning profile covering the test phone. Xcode can manage the
certificate and profile automatically. Pair and trust the phone, enable
Developer Mode and select the team in Xcode. Keep credentials out of Git.
Confirm the distribution method separately before beta.

Set performance budgets on #116 before beta. On the oldest supported and
a current phone, compare median and worst times for ten cold launches,
ten space switches with typical and year-long histories, and a 100-set
offline workout as described in the [iPhone plan](../docs/specs/iphone-plan.md).
