# Domain parity and offline storage

[Back to the iPhone guide](../README.md)

These sections record the scope and checks for each implementation step.
See [current coverage](../../docs/specs/iphone-personal-coverage.md) and
[the migration plan](../../docs/specs/iphone-plan.md) for follow-up work.

- [Domain parity for #118](#domain-parity-for-118)
- [SQLite decision for #118](#sqlite-decision-for-118)
- [Remaining #118 work](#remaining-118-work)
- [Deferred to the next slice](#deferred-to-the-next-slice)

## Domain parity for #118

Run `swift test --package-path ios/WorkoutKit --filter WorkoutDomainTests`
for the macOS tests alone. The shared scheme also runs this target on iOS.
The test target's `Fixtures` symlink points to the repository's
[committed v2 files](../../fixtures/parity/v2/manifest.json). SwiftPM processes the
directory at build time, copying the uniquely named JSON files into the test
resource bundle. Both platforms read `Bundle.module`. This works without a host
path in the simulator, a second fixture tree in Git or resources in the app.

`ParityTests.testReplayV2` reads all 20 cases from the manifest, including setup.
The reference is web source `7eb73e6e1b96e764df65c4e255315818a3fdc8c5`,
registry `sha256:8c34b6706e4cf9c8`. See the
[format and value rules](../../fixtures/parity/README.md). Each step supplies its
epoch milliseconds and the case's Gregorian calendar and time zone. References
use earlier committed results, including results of skipped steps. Kind-keyed
rows are traversed in manifest order, with unknown keys last in UTF-16 order.
The test compares exact Int64 and Double values, missing fields, nulls, ordered
arrays, error names and messages, and the counted ID draws. Skipped steps advance
the ID counter by the recorded count.

Use `RecordValue(json:)` and `jsonData()` at the file boundary. A keyed
Foundation decoder can collapse distinct JavaScript properties before validation.
`RecordKey` compares UTF-16 units for field names, string values and ID indexes,
including escaped lone surrogates. Raw records retain these IDs through restore
planning and program remapping. Use `requireString()` for a Swift string lookup.
It throws if conversion would replace a surrogate. Use the store's
`record(_:key:)` and `settle(_:key:pending:refused:)` for arbitrary file IDs.

`ReviewRegressionTests` exercises these boundaries with synthetic JSON. It also
checks missing versus null starting weights and superset IDs, plus fractional
workout and log timestamps. Calendar grouping truncates only when converting to
a local date. Sorting and earliest-log selection use the full numeric value.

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
| `per-side-sets` | 18 | 13 |
| `set-types` | 14 | 17 |
| `w1-superset-round-undo-retry` | 4 | 24 |
| `program-regeneration` | 0 | 27 |
| `program-states` | 0 | 19 |
| `recommendations-next-goals` | 4 | 34 |
| `w2-workout-timing-pause-resume` | 3 | 19 |
| `w3-quick-swap-give-back-discard` | 1 | 33 |
| `w4-finish-early-twice-midnight-edit-delete` | 8 | 9 |
| `w4-clocks-dst-and-midnight` | 19 | 6 |
| `one-off-days` | 1 | 15 |
| `backup-phone-v1` | 14 | 15 |
| `backup-server-v1` | 4 | 11 |
| `backup-merge-restore` | 34 | 11 |
| `program-export-import` | 12 | 15 |
| `malformed-backup-files` | 16 | 0 |
| **Total** | **447** | **312** |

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
built-in catalog changes. It is separate from the bundled
[exercise library](training.md#offline-exercise-library-121), which `pnpm ios:library`
refreshes. The index provides fallback barbell and per-side
guesses if the catalog cannot load. Include barbell-first
entries and dumbbell-first entries that do not also list a barbell.

## SQLite decision for #118

Keep the system SQLite3 C API behind a small Swift wrapper. It exposes the
transaction boundary, extended errors and online backup directly. The upgrade,
cancellation and termination tests exercise these paths without another binding
or a package dependency. We own statement lifetimes, migrations and observation.

Use one `WorkoutStore` actor per file. Each connection enables foreign keys,
a five-second busy timeout, `synchronous = FULL` and `fullfsync = ON`. Reads go
through commands on the writer. WAL leaves room for a reader connection
that sees the last commit while a command runs. FULL requests
a WAL sync at each commit. On Apple platforms fullfsync requests a flush
through the device cache. The tests check the settings and process termination.
They cannot simulate a device losing power.

On iOS each connection opens with SQLite's
complete-until-first-user-authentication flag, which covers the database, the
journal and WAL files it creates and the recovery copy. Statements take
literal SQL and bind values separately, copying text and blobs with
`SQLITE_TRANSIENT`.

Version 1 contains only the migration ledger. Before upgrading a versioned
store, the writer takes a SQLite backup under `BEGIN IMMEDIATE` using a
separate reader so committed WAL pages are included. A completed copy sits
beside the original as `<store>.v<version>.recovery` and opens standalone.
Each attempt takes a fresh snapshot, including any writes since a failed
upgrade. The writer removes only the backup's `.partial` file and its SQLite
sidecars, without following links or removing directories. It closes the
standalone backup and atomically renames it over the previous copy in the
same directory. A backup or rename failure stops the upgrade and leaves any
previous copy intact. If migration fails, the fresh copy remains available
and the ordered migration steps and ledger writes roll back together.
A newer schema, an empty ledger or a gap in it also stops opening.

These copies are internal rollback files. Starting with version 2 they
can contain signed-in rows, including unsent changes. On sign-out or
confirmed account removal the writer unlinks this store's version 2
through current snapshots, their partials and SQLite sidecars before
clearing the pending decision. The current version can have a copy from
a failed upgrade to a newer build. Missing files are safe on retry.
Other failures roll back the database cleanup and keep account access
closed. The live anonymous rows, exported backups, other databases and
the version 1 ledger copy are outside that cleanup.

Version 2 seeds one shown space on creation or upgrade, defaulting to the
anonymous local namespace. Reopening preserves that choice, and `shownSpace()`
reads it back. Each switch updates that one row and bumps its generation, while
the committed version carries on. Account records use a null space. Record
kind determines the record set. The store validates the common JSON envelope
(ID, nonnegative timestamps and optional deletion marker), rejects
the reserved top-level `dirty` mark and retains the original JSON including unknown
fields. One parser checks the entire payload before writing or staging.
It rejects malformed JSON, duplicate decoded keys,
nesting deeper than 128 and numbers outside the finite Double range.
Kind-specific rules belong to the domain slices.

As in the web replicator, object order does not affect equality. Keys and
string values compare by UTF-16 code unit, preserving lone surrogate escapes
and distinguishing Unicode normalization forms. JSON numbers compare as
Double, so −0 equals 0 and large finite values such as 1e200 are accepted.

Version 3 rebuilds records and staged rows under the migration transaction.
SQLite STRICT ANY keeps ordinary IDs as TEXT and stores IDs that contain
unpaired surrogates as big-endian UTF-16 BLOBs. The storage classes are
distinct. Program and day references use the same encoding, derived from
the original JSON. `StoreTimestamp` retains exact Int64 envelope timestamps
and supports fractional or larger finite values as REAL. The cloud bigint
contract is unchanged. `PortableRecordTests` covers put, stage, reopening,
v2 recovery and a failed upgrade followed by retry.

Version 4 adds `sync_regeneration`, keyed by owner, space and exact program
ID. Version 3 had no record of which ordinary rounds were interrupted.
The migration therefore queues live programs in account spaces with a
cursor for one reconciliation after the next complete authorized pull.
It leaves workout rows and pending marks untouched during upgrade.
The migration test forces failure, retries, and inspects the standalone
version 3 recovery copy. This cannot reconstruct a program or day already
lost in an older build.

Version 5 adds a nullable editing week to the queue and a local table of
open slots moved by quick swaps. Those links are scoped to a queue entry
and deleted with it. The migration can recover a missing week on queued
version 4 programs when a deleted one-week replacement and its live giver
share the discard timestamp and day and the giver is still short of sets.
It cannot infer a lost week if that evidence has been overwritten. It
leaves completed swaps, workout records and pending marks alone. Tests
force migration rollback, inspect the standalone version 4 recovery copy,
retry the upgrade and settle the original workout.

Version 6 records the exact plan moved by each queued swap and adds
`sync_returned_plans` for local give-back drafts. Both tables are scoped
by owner, space and program. An upgrade from version 5 captures the live
source of each remaining link, dropping links without a live source.
It cannot reconstruct links already removed by an older build. The
upgrade test forces rollback and retry, reads the version 5 recovery
copy and continues the active workout.

Version 7 adds `workout_swap_slots` for account workouts, independently of
the sync queue. Each entry links the original plan and its deletion to
the giver, week and replacement. Deleting the replacement retires the
entry. The draft table also records the expected deletion and a new
local log, if any. The upgrade carries over live version 6 swap links.
It cannot prove which sets moved in an older swap that has already lost
its link. Tests check failed migration, recovery copy, retry and give-back.

Version 8 keeps returned plans independent of the regeneration queue.
The `promote` flag distinguishes a local draft that still needs a push
from an observed plan. Upgrade preserves surviving version 7 drafts,
their deletion records and unsent logs. It cannot reconstruct a link
already discarded by an earlier build. A failed upgrade, recovery copy
and successful retry are tested with an outstanding log. SQLite triggers
retire swap links on physical exercise removal and clear a saved log
when the log is removed or superseded. The app remains offline. These
tests do not simulate a separate device deleting a plan after a successful
server decision and before the log reaches the server.

Version 9 adds `lifecycle_pending` for an interrupted destructive operation
and `restored_programs` for the signed-in restore gate. Both start empty.
A failed upgrade from version 8 rolls back both tables. Tests inspect
the standalone recovery copy and reopen with staged rows and a pending
program preserved. There was no signed-in app flow to backfill.

Version 10 adds `restored_goals` keyed by owner, space and exact plan ID
and a nullable source revision for staged rows. Pre-existing staged rows
keep their payload and an unknown revision. There is no safe way to
infer the original choice from a generated timestamp, so no baselines
are invented for older restores. An upgrade test checks failure, the
version 9 recovery copy, retry and preservation of unsent and staged rows.

Version 11 adds the optional singleton `account_session` with a random
instance identifier and lifecycle phase. Migration never infers authority
from an existing owner. The first S5 claim on an older signed-in store
requires fresh authentication. The upgrade test forces a DDL failure,
then retries with the original pending account edit intact.

Version 12 adds an owner-keyed standalone timer checkpoint. No existing
account record or active workout changes during upgrade. The migration
test forces a table creation failure, inspects the version 11 recovery
copy, retries and verifies the pending timer survives. Forgetting an
account clears its private run along with the account cache.

Version 13 adds the single row `backup_times`: when a backup file was last
saved, until when the reminder is hidden, and the account's last sync. No
record changes during upgrade. Forgetting an account clears only the sync.
See [the reminder](phone-backups.md#using-files).

Version 14 adds a nullable `membership` to `account_session`: the shown
space's role, name, trainer email and member count from the last list the
server returned, with the generation it belongs to. An offline launch needs
it. It is cleared when the shown space changes and removed at sign-out.

Version 15 adds `shared_library`, one row per account with the saved
[shared exercises](training.md#shared-exercise-library), the suggestions
waiting to be sent and when the list was read. It starts empty and changes
no existing row. `testSharedLibraryUpgradeFromThirteenKeepsRowsAndRetries`
forces a failed upgrade, then retries it.

A local edit clears a refusal and sets the pending version from which dirty
is derived. Settling a stale version leaves a newer edit intact.
A row is pending or refused, never both. The web keeps an edited refused record
on its refused list until the next push settles it, so it can count in both
there, but counts only as pending here.

Each pull cursor holds the web's revision, known kinds and catch-up state
(`src/sync/replicator.ts`). A catch-up with no known kinds is the web's older
bare-number cursor.

`command(in:)` checks the owner, shown space and generation inside the write
transaction, so work started before a switch away and back is refused.
Its synchronous body borrows a command that cannot escape. Check cancellation
on entry and immediately before commit. A throw rolls back the whole command.
Only a successful change publishes a committed version through `didCommit`.
Store the workout in progress, undo, staged records, loading marker and pull
cursors in the same transaction as related changes. A command can save one
undo entry, keyed by its committed version. Staged rows are separate from
ordinary reads. Loading a switched-to space and first-load merge rules remain
in #120.

## Remaining #118 work

- Run W1 through W4 on a physical phone in airplane mode.
- Replay writes and queries against the store and compare complete row snapshots,
  pending marks, checkpoints and rollback behavior.

## Deferred to the next slice

- A reader connection
- Taking the recovery backup off the main actor
- A test that kills the process between the recovery rename and the migration
  commit
- A device-level offline check beyond Foundation URL loading
