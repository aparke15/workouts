# Workout Guy for iPhone

Build and log a strength program in SwiftUI without signing in. The anonymous
workout lives in Application Support on this iPhone.
The shared `WorkoutGuy` scheme links the local `WorkoutKit` package. All you
need for the simulator is full Xcode with the runtime and device below.

## Verify from the repository root

On Gaius the active developer directory is `/Applications/Xcode.app/Contents/Developer`.
The baseline is Xcode 27.3 (27C47), iOS Simulator SDK 27.3
and an iPhone 17 running iOS 26.3.1 (23D8133). CoreSimulator groups this
runtime under iOS 26.3.

```sh
ios/scripts/verify.sh
```

Run once before merging. The default runs every test once, about 45 minutes
on Gaius. It builds into empty scratch directories, runs SwiftPM with four
workers, and creates and deletes a fresh simulator. Add `--passes 2` to
repeat everything on a second fresh simulator from the same build. Use it
for changes to shared test helpers, the runner or the Xcode version, and
before a release. Look for one flaky test by repeating that test alone.
The UI target distributes classes across up to three workers. Training
journeys share helpers and have four classes so long tests can overlap.

`SIMULATOR_UDID` selects the build device and the device type and runtime
for the disposable test devices. The selected device is never erased.
By default select the only available iPhone 17 on iOS 26.3.x.
To test on iOS 27.3, set `SIMULATOR_UDID` to the iPhone 17 on iOS 27.3
from `xcrun simctl list devices available`. The [visual tests](docs/offline-training.md)
use an iPhone 14 on iOS 27.3 and keep the older references separate.
`RESULT_BUNDLE=/tmp/review.xcresult` puts the Xcode result there, and a
second pass at `/tmp/review-2.xcresult`. Use fresh paths. Swift xUnit XML and Xcode
discovery JSON remain in the printed verification directory.

Runs queue on the Mac in the order they started, focused ones too, so agents
don't slow each other down or poll for a quiet moment. A waiting run prints
which one is ahead and needs no attention, so start it in the background.
Runs that were killed lose their place. It then checks for 15 GB of free
disk. `VERIFY_NO_QUEUE=1` skips both. Other `xcodebuild` commands, including
the visual tests, don't queue.

Focused review runs once. Supply either selector or combine them to run
both platforms. Repeat selectors to include more tests. Each Swift filter must match
a discovered Module.Class/method name. Use regex syntax supported by
both Python and SwiftPM.

```sh
ios/scripts/verify.sh --filter 'testReplayV2|testKillBeforeCommit'
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/GymTrainingTests/testGymFloorKilogramExerciseOverride
```

The starting inventory has 458 distinct tests. Each full pass checks 390
host results against Swift discovery and 354 simulator units plus 68 UI
results against Xcode discovery after excluding 32 host-tested pure cases.
See [verify.py](scripts/verify.py) for the selection. Keep rule, JSON,
clock and formatting tests on the host. Keep bundle loading, simulator
Keychain and SQLite integration on iOS too, including tests that reach
SQLite through helpers. Three process-kill tests and a temporary Keychain
test require macOS. The runner fails on missing results or duplicate IDs.
When moving tests, compare identities and review exclusions and minimum
counts. New methods run on the simulator by default.

For changes outside `ios/` and `fixtures/`, skip Gaius when the desktop
checks also confirm that generated parity and replication inputs are
unchanged. Run native verification if either input changes.

The guarded UI tests check the visible `home.title` heading and launch with
`-checkOfflineLaunch`. In Debug this installs a URLProtocol before the first
scene and fails on HTTP(S) loads routed through it. The test checks that the
guard is active on launch and relaunch. It stays installed throughout training.
The simulator stays online.
Custom networking stacks, background sessions and physical airplane mode
are outside this check.
The script prints the bundle path before Xcode starts. Retain failed bundles only
when they contain synthetic data.

## Scope

- `WorkoutDomain` contains Foundation-only workout rules, validation, import and backup planning.
  Callers supply the time, calendar and ID source.
- `WorkoutStore` owns the SQLite database. Training commands return snapshots only after SQLite commits.
- `WorkoutSync` runs package-only replication through an injected transport. No service is configured.

## Program editing and week navigation (#121)

Use the pencil on a current program to edit its schedule, notes and tags.
Tap the week between the arrows to browse the plan. See [program editing
and week navigation](docs/program-editing.md) for how to restore a day,
repeat a cycle, check saved results and reproduce the visual comparisons.

## Personal Progress (#121)

Progress opens on the [weekly summary and twelve-week chart](docs/weekly-progress.md).
Choose workouts, sets or time and inspect a week. The [muscle map](docs/muscle-map.md)
has its own week controls. Scroll past it for [private weight and body fat](docs/body-measurements.md).
Use the clock shortcut for [exercise history](docs/exercise-history.md).
Search for a movement, choose a date range and compare records or select
a session on its chart. Open a set to [correct or clear a result](docs/workout-corrections.md).

The #194 visual gate checks four shared Progress images and twelve weekly
images, including both shaded figures in the squat fixture. Body measurement
captures use a separate review gallery. Only synthetic entries belong in it.

## Account, files and appearance

Open Account to [review an Excel program, export logged sets as CSV or
set units and calendar marks](docs/files-settings.md). Choose [Theme](docs/themes.md)
to try a preset, follow the system appearance or save custom colors.
Every screen paints with the chosen theme, system controls included
([how, and where three colors fall short](docs/ui-polish.md)).
Signing in and sync are optional and off in Release builds. Debug builds
can try them against a synthetic provider ([accounts and sync](docs/auth-sync.md)).
The [offline training guide](docs/offline-training.md) explains how to reproduce
the web and iPhone comparisons for these screens, history and corrections.

## B1 and B2 offline phone backups (#119)

The app accepts a single anonymous personal phone section of
`liftlog-backup` v1. The backup picker rejects server snapshots, other
roles, program files and signed-in destinations. Signed-in restore and
restore followed by sign-in stay disabled pending #109 and #111.

### Using Files

Finish or discard a running workout and wait for loading to finish. In
**Account**, open **Backups** and check the pending and refused counts. Sync
is off. The file contains personal data. Choose **Export to Files** and
save the dated JSON somewhere private under **On My iPhone** for offline
use. Keep the original installation until you verify your copy.

Choose **Restore from Files**. Check the source, date, space, destination,
limits and skipped records. If the file has valid account records, choose
**Include account records** or **Skip account records**. Review the counts,
turn on **This is my backup** and confirm **Restore records**. A file
cannot authenticate its owner. Cancel at the picker, preview or confirmation
to leave the database unchanged. A changed local revision or generation
requires another review and owner confirmation. If the clock moves back,
a refreshed preview may temporarily exclude all account rows as future
updates. You can still restore the space. If the rows reappear on another
refresh, the review remembers your explicit choice. If you never chose,
you must do so before restoring. Close the results with **Done** to see
the updated training screen.

If goals differ in a week you trained, **Review goals** opens before
the restore commits. Check the program, day, exercise, week, set and
units. The heading and both choice labels use this iPhone’s workout
order for the selected week. Exercises with no visible sets, including
a fully swapped exercise, take no position in that order.
Each version shows the effective goal, including any manual values,
how long they apply and the generated base. A **/ side** suffix marks
each weight, rep count or duration measured per side. If the versions
count differently, the restore stops before you can choose goals.
Check the exercise settings in both copies before trying again.

Choose **Keep this iPhone’s goals** or **Use backup goals** for every
exercise and week. Nothing is preselected. Keeping a goal saves a new
local edit. Later open weeks can change. The goal choice preserves
logged actuals. For two different logs on a set the workout displays
the newer result.

**Confirm choices and restore** commits the choices together with the
other changes from the preview. **Cancel** leaves the original records
intact. An unsafe comparison explains why the file is blocked and
offers no choice or confirmation. Keep both copies and check the source
records. A changed preview clears every goal selection and requires
ownership confirmation again. A clock warning lets you correct the
device time before trying the same choice again.

**Retry** is available for temporary storage errors such as a full disk.
For an incompatible backup, keep the original and choose another copy.
For example, a valid 100-character exercise ID leaves no room for the
generated set plan suffix within the 100 UTF-16 unit ID limit. If the
combined account exceeds the limit, choose **Skip account records** or
select a smaller backup. Check the clock if updates are too far ahead.

The importer coordinates the read off the main actor and releases any
granted security scope after reading. It rejects an oversized file by
metadata when possible, then enforces the limit in 64 KiB chunks with
at most one extra byte. The review retains the selected bytes, so changing
the file in Files cannot change a confirmed merge. Cancellation is
cooperative. A provider may need to finish a read before it takes effect.
The store checks cancellation before committing. A completed commit
cannot be cancelled.

### Package API

1. Read `store.shownSpace()` and pass it to `exportPhoneBackup(in:at:)` for
   UTF-8 JSON. The committed snapshot contains all space and account kinds,
   including tombstones. Local replication marks, workout in progress, undo,
   loading and staging data and cursors stay on the phone. Native backup
   export and restore strip the top-level row keys `dirty`, `pending` and
   `refused`, even when they carry opaque web data. Nested keys survive.
2. Call `previewPhoneRestore(_:in:includeAccount:now:)` with the file bytes,
   current destination, explicit account choice and epoch milliseconds.
   Review the source, date, summary, destination, account selection, skipped
   counts and both merge counts. Files contain personal data and cannot
   authenticate their creator. Check the intended owner before confirmation.
   The 64 MiB limit applies before parsing. Unknown kinds, invalid, too large
   and future rows appear in the skip counts.
3. Discard the preview to cancel. After confirmation pass the same preview and
   a `TrainingWrite` to `confirmPhoneRestore(_:_:)`. A different store,
   generation or committed revision requires a fresh preview. Loading blocks
   both backup and restore, as does a running workout. The app uses
   `confirmPhoneRestoreWithSnapshot` to read the training screen inside
   the transaction and publish it only after a successful commit.
4. Missing or strictly newer rows merge. Ties stay local except for the
   [restored goal rules](#s4-restored-goals-109-111-120). One transaction
   marks writes pending and regenerates each affected live, unended program.
   The returned count excludes derived plans. When the file clock leads the
   phone, a regenerated plan keeps its later update time to prevent a repeat
   import from applying the same stale goal. This local clock safeguard has
   no effect on cloud conflict resolution. A failure rolls back the full
   command. A transient failure permits retry with the same preview if
   the destination and revision are unchanged.

### Export limits and restored training

Export checks the full encoded backup against the restore parser at the
supplied export time. After goal regeneration, restore runs the same check
on both combined record sets at confirmation time, inside the original
transaction. This includes local records even if you skip incoming account
records. A merge that would prevent a complete export rolls back records,
pending and refused marks, generated plans and the local revision.

Preview looks up matching timestamps by indexed record key. During restore,
each new slot must fit the remaining space row budget. Export and restore
check both row totals before collecting the backup, then count encoded
bytes as they read each row. They include the envelope and separators.
Keep the original data until a backup has been verified.

- `PhoneBackupError.tooManyRows` identifies the set that exceeds the limit
  across all kinds, including tombstones. The limits are 100,000 space rows
  and 20,000 account rows.
- `PhoneBackupError.rowsWouldBeSkipped` carries the parser's skip counts.
  Use `BackupRules.describeSkipped` to explain them. A space row can use
  up to 100,000 UTF-8 bytes and an account row up to 10,000. Count the
  complete JSON row including keys, escapes and other fields. The size check
  uses JavaScript number rounding while the file retains exact Int64 values.
  A program with 100,000 ASCII characters in its notes alone exceeds the row limit.
  An update more than one hour ahead of the export time also blocks export.
  Check the clock and retry when the row is within that window.
- `PhoneBackupError.fileTooLarge` means the encoded file exceeds 64 MiB.

After restore, the workout tab ignores active states of missing, deleted,
template, draft and hidden one-off programs. Among eligible programs the
latest active state wins, with ties going to the greater UTF-16 program ID.
A workout in progress still selects its own program. Regeneration keeps
an archived set plan if any live log in this owner and space references
its slot, even when the log's exercise is absent or belongs to another
program. It draws a fresh ID for the replacement.

### Reproduce the Swift files for desktop web replay

Run from the repository root on macOS. Each run needs a new output directory.
Only synthetic fixtures are used. The output is outside the checkout.

```sh
out=$(mktemp -d)
B1_REPLAY_DIR="$out" swift test --package-path ios/WorkoutKit --filter PhoneBackupTests
shasum -a 256 "$out"/*.json
```

Use the [v2 manifest](../fixtures/parity/v2/manifest.json) and web reference
`b8ae2e6b2a55ef7921d081eaba47063f80431a9c`. In a fresh synthetic web
database for each file, run `parseBackup`, `planRestore` and `applyRestore`
twice with the account included and a fresh lookup before each plan. Compare
records by kind and UTF-16 ID, ignoring key order and export time. Expect
zero puts on the second pass. Compare derived plans separately.

- `backup-phone-v1.json` matches the first phone snapshot after two fresh
  SQLite restores. Expect 56 space rows and two account rows.
- `backup-merge-restore.json` matches the step 32 checkpoint after the local
  rename, four merged rows and a zero-write repeat. Check both record sets.
- `portable-ids.json` includes distinct escaped D800 and U+FFFD program IDs,
  a generated slot referencing an unpaired surrogate, nested unknown fields,
  fractional creation, update and deletion dates, and a creation date of 1e20.

`PhoneBackupTests` also exercises every record kind, deletion markers,
cancellation, stale previews, SQLite disk full and interrupted regeneration.
These checks run separately from the generic v2 replay totals below.

### B2 acceptance checks

- `BackupAcceptanceTests.swift` extends `PhoneBackupTests` with bounded
  reads, cancellation, invalid UTF-8, truncated JSON, program and wrong
  formats, old and future versions, loading and workout guards, skipped
  rows and reopening SQLite. The synthetic reference case also ran through
  web `parseBackup`. Both parsers kept a day with a well-formed absent
  parent ID and a valid account row. Both skipped two invalid rows (empty
  parent ID and a 201-character name), one unknown kind, one oversized
  account row and one future update.
- `BackupConfirmationTests.swift` covers 20,000 account rows plus one,
  a generated plan beyond 100,000 space rows, a plan that grows past the
  row byte limit, a combined file over 64 MiB, a clock rewind and a slot
  ID that is too long. A test ID source cancels during regeneration after
  both sets have been written. It checks rollback through a second SQLite
  connection and confirms the same preview successfully on retry.
- `testDiskFullDuringRestoreLeavesNoPartialMerge` forces SQLite to return
  `SQLITE_FULL` and checks recovery and retry. Interrupted regeneration
  and cancellation also roll back both record sets.
- The simulator's `BackupTests` cancel both real Files pickers. The other
  journeys use UUID-isolated Debug files and SQLite with the network guard.
  They exercise damaged input, preview and final cancellation, both account
  choices, ownership, stale review, account rows disappearing and returning
  after a clock change, oversized and incompatible generated plans without
  Retry, a simulated storage error with Retry, training refresh, export and
  repeat import after relaunch. The test export writes locally in the test
  directory. It bypasses the system save dialog. Provider-specific saves
  and reads, physical airplane mode and a manual VoiceOver pass still need
  device testing.

## B3 role-aware restore in WorkoutKit (#119)

**Package tests only.** The app has no way to install a trusted restore
session. The tests supply synthetic membership to a single SQLite writer.
No authentication, remote membership lookup, push or signed-in export is
implemented. Keep the signed-in paths closed until #109 and #111 resolve
restored plan conflicts and the sync coordinator can supply current
membership, serialize revocations and verify server winners. Program
imports remain separate (B4).

### Reviewing and confirming a section

1. The trusted coordinator installs an account and current membership with
   `installRestoreSession`. Each installation invalidates older reviews.
   Space switches and revocation clear the session. Reopening starts with
   no authority. In these tests `awaitingFirstSpace` uses the account's own
   `local` namespace before a first space is shown. It cannot target an
   existing remote space or anonymous rows. Sign-in moves those records
   ([auth-sync.md](docs/auth-sync.md)), not a restore.
2. `previewRoleRestore` parses the whole file and takes a zero-based
   section index and an explicit account choice. It reports file-wide
   parser skips, a summary for each section, the selected source, destination,
   membership and merge counts. A denied or invalid selection fails.
   `accountOnly` is a separate explicit selection that never writes a space.
3. `confirmRoleRestore` requires the intended account ID and the same
   selection. A portable file cannot verify its creator. The writer checks
   the current session identity, owner, membership, target, shown generation,
   loading and workout guards and local revision in the same transaction
   as the writes. Discard a preview to cancel. A stale review needs a fresh
   preview and confirmation. A failed transaction leaves the previous
   revision usable for retry if membership and data are unchanged.
4. The transaction shares the offline merge, goal regeneration, pending
   marks, exportability checks and training snapshot read. Account rows
   stay scoped to their owner. A newer tombstone over a local tombstone
   counts as an update without another deletion.

### Permissions and differences from web

- `BackupRules.restoreTarget` accepts a trainer section in the matching
  trainer space, or between personal spaces. Before the first shown space,
  only personal trainer sections are eligible.
- Client sections require the same shown client space. `clientMayPush`
  accepts sets, workouts, exercise notes, program states and the hidden
  `one-offs` structure. Trainer programs, days, exercises, plans and note
  replies count under `trainers`. As in the executable web rules, restored
  training can regenerate goals from local structure. Importing a trainer's
  set plan is disallowed even though an older phase-24 description lists it.
- Swift additionally protects a trainer row when an incoming one-off
  reuses its kind and ID with a different parent. The web planner checks
  only the incoming parent. Swift counts this collision as disallowed.
- During client regeneration Swift uses the deterministic slot ID when
  the slot is absent or belongs to this program and has no live logs.
  A parentless tombstone is an existing record. For that case, another
  program's slot or a logged slot, Swift preserves the original payload
  and sync marks and budgets one extra row for a fresh ID. It checks up
  to eight candidate IDs and rolls back if all are occupied or the row
  limit would be exceeded. Web regeneration can reuse an unlogged slot
  without checking its parent. The ownership safeguards are tested in
  SQLite separately from the shared web cases.
- Web checks timestamps again at apply time. Swift rejects the whole
  preview on any intervening local commit. The writer also checks the
  combined rows against B2 phone backup limits before committing. This
  check does not produce a signed-in or server backup.

### Reproduce the comparison

From the repository root with Xcode and the web dependencies installed,
use a fresh temporary directory. The optional JSON transcripts contain
synthetic input, fixed clocks and generated IDs. Each pass records preview
counts, the confirmed merge count, revision, committed SQLite payloads and
local sync marks. These transcripts are test data for the comparison.

```sh
nvm use
export B3_REPLAY_DIR="$(mktemp -d)"
swift test --package-path ios/WorkoutKit --filter testRole
pnpm exec vitest run --dir ios ios/scripts/role-restore.test.ts
pnpm exec vitest run src/domain/backup.test.ts src/db/backup.test.ts
```

The 15 Swift tests include all 15 synced v2 target decisions, multi-section
selection, no shown space, account and space isolation, revoked and replaced
memberships, pending marks, cancellation during regeneration, SQLite trigger
failure, clock rollback, retry and repeat restore. Slot tests include an
unlogged parentless tombstone, another program's tombstone, an owned
tombstone, an absent slot, a generated ID collision and row exhaustion.

Each of the four cases below runs two independent previews and confirmations
in Swift, even without transcript output. The second confirmation writes
nothing and leaves payloads, pending and refusal marks and revision unchanged.
Vitest runs the real web parser, planner, apply and phone snapshot functions
twice with fake IndexedDB. Each pass compares skips, space and account counts,
merge count and every stored and exported payload against the corresponding
Swift pass. Each pass also compares web dirty IDs with Swift pending IDs
and checks refused IDs and reasons. Numeric pending versions and database
revisions are checked for Swift stability. The write counts below exclude
derived plans.

| Case | First writes | Repeat writes | Final rows |
| --- | ---: | ---: | ---: |
| Client section of `backup-server-v1` | 2 | 0 | 2 |
| Personal transfer with two existing account records | 49 | 0 | 51 |
| One-offs and training from `backup-merge-restore` | 3 | 0 | 3 |
| Archived slot and regenerated goal with four local records | 2 | 0 | 7 |

The last case restores a log and account row. A new plan retains the
locally calculated goal of eight reps and leaves the archived slot intact.
The web comparison covers local file behavior. Server authorization, live
revocation timing and cross-device convergence remain unverified.

## B4 offline program files (#119)

Open **Program files** from **Account** or **Backups**.
The list shows current, queued, inactive and ended programs plus drafts
and templates, ordered by creation time.
Each row shows its position and status so programs with the same name can be
distinguished. Select a row to export a dated JSON file. Save it somewhere
private such as **On My iPhone**. It can contain personal training notes,
replies and history. The hidden one-off container and deleted programs are
excluded from the list.

Choose **Import from Files** for a JSON program or an [Excel workbook](docs/files-settings.md).
Check the program, destination and counts. For a workbook, review how the
app read each tab before importing the program as inactive.

For a JSON program, the action depends on the saved status. **Import as
inactive** adds a copy you can make current or queue in **Programs**.
**Import as ended** keeps a legacy end date. Reopen that copy before
training. **Import template** keeps a template outside the training lineup,
even if it also has an end date.
As on web, import removes the draft flag and preserves both `endedAt` and
`isTemplate`. All copies remain available for export after relaunch.
Cancel discards the review. Repeating an import adds an independent copy.
Import never changes the current selection.
Use **Restore from Files** in Backups for a full `liftlog-backup` file.

### Format and safety

- The `liftlog` v1 file contains one program plus days, exercises, set
  plans, set logs, exercise notes, note replies and workouts. Older files
  can omit the last three arrays. A supplied array must be well formed.
  Program states, account rows, local sync marks and the running workout
  are excluded. As with full backups, native import and export strip
  `dirty`, `pending` and `refused` from the top level of each record.
  Other unknown fields, including nested uses of these names, survive.
- The SQLite writer reads only the selected program in the shown anonymous
  local space, including deleted children. It orders IDs by UTF-16. Import
  uses the same field validation and reference registry as the web client.
  The program loses its draft flag and gets new creation and update times.
  Child creation times, deleted markers and history remain intact. Updates
  use the import time. Each inserted record becomes pending in one revision.
- Live plans get deterministic slot IDs before archived siblings. Logs
  follow the original plan, including an archived one. Notes and replies
  use the new exercise and week. Imports preserve saved goals without
  regeneration. Missing targets stay missing under new IDs. Collisions,
  including an orphan state or child that could attach to a new program,
  abort the transaction. Existing references to missing records also reserve
  their target IDs, so an old workout cannot acquire an imported day's name.
  Retry draws new IDs.
- The file picker shares the bounded, security-scoped B2 reader. Both
  directions require a loaded space and no running workout. Export
  selections and previews expire after a commit, a space switch or a
  store replacement. Reload and select again. The writer checks cancellation
  before commit. A full disk or failed write rolls back every row. Retry
  can reuse the preview if the store is unchanged.
- Native limits are stricter than web. The file must fit in 64 MiB and
  100,000 records. The combined store must still pass the B2 backup checks.
  This can reject a valid program with very large notes or a local record
  dated too far ahead. Native rejects unknown top-level fields, deleted
  program roots and ambiguous reuse of a slot ID for a different kind.
  For a deleted slot missing its exercise ID, native draws a fresh ID to
  avoid sharing a constant web fallback across repeated imports.
  Signed-in transfer remains disabled pending #109 and #111.

### Reproduce B4

From the repository root after installing web dependencies, start with a
fresh directory. The first web run uses fake IndexedDB to write synthetic
inputs. Swift imports and exports each twice through real SQLite. The
second web run compares both passes and imports the second native file.

```sh
nvm use
export B4_REPLAY_DIR="$(mktemp -d)"
B4_STAGE=seed pnpm exec vitest run --dir ios ios/scripts/program-files.test.ts
swift test --package-path ios/WorkoutKit --filter testProgramFile
pnpm exec vitest run --dir ios ios/scripts/program-files.test.ts
pnpm exec vitest run src/domain/programImport.test.ts src/db/{io,repo,bar,notes,swap}.test.ts src/domain/backup.test.ts src/db/backup.test.ts
```

The v2 `program-export-import` fixture produced two 58-record imports
and one 55-record legacy import. The active original remained unchanged
after reopening. The shared web cases add a live and archived pair with
logs, swap and replacement references, a draft flag and extra fields.
Complete and legacy files matched on both passes with fixed clocks and
IDs. The test suite also covers malformed files, distinct escaped UTF-16
IDs, isolation, stale actions, cancellation, SQLite full disk, failure
after the final insert, retry and backup limits.

Three simulator journeys cover the real Files picker cancellation in both
directions, full backup rejection, export, review cancellation, stale
selection, retry, repeat import, relaunch and exporting an inactive program.
Successful transfers use a Debug-only URL inside the UUID-scoped test
directory. Physical devices and third-party file providers remain untested.

## S1 and S2 record replication (#120)

`WorkoutSync.Replicator` runs a single record set pass against an injected
`SyncTransport`. It is package-only and has no app caller. The transport
receives the immutable shown space, including owner and generation, the
record set and a logical JSON request. A future adapter must bind the
request to that identity and return the normalized remote rows. The test
transport uses synthetic transcripts recorded against the web client and
SQL in PGlite. No HTTP, authentication or hosted database is involved.

### Replay the web transcripts

From the repository root run these commands with the toolchain above.

```sh
swift test --package-path ios/WorkoutKit --filter testReplicationManifest
swift test --package-path ios/WorkoutKit --filter testReplication
ios/scripts/verify.sh
```

The [manifest](../fixtures/replication/v1-manifest.json) pins the web
source and exact case lengths. The test target links the existing
[fixture directory](../fixtures/replication/README.md) as a resource.
Each case starts with a separate empty SQLite store. The harness applies
only the scripted inputs. The transport checks each request, including
kind order, IDs, data, revision and limit when applicable, before applying
any in-flight edits and supplying the recorded response. It never sees the
expected local result. After each step the test compares ordered changes
and counts or the offline error, every record and pending flag, and the
decoded cursor and refusal settings, including absent settings. It reopens
the database on the offline error before continuing the same case.

| Transcript | Steps | Ordered exchanges |
| --- | ---: | ---: |
| Account catch-up | 3 | 6 |
| Account clock | 2 | 5 |
| In-flight edits | 3 | 8 |
| Refused siblings | 4 | 10 |
| Registry | 3 | 18 |
| Space catch-up | 4 | 7 |
| **Total** | **19** | **54** |

The six synthetic cases matched on macOS and iOS Simulator. Sixteen focused
tests also cover batch boundaries, UTF-16 ID order, exact clocks, reordered
JSON, another registry upgrade during catch-up, invalid replies, cancellation,
overlapping passes, owner and space isolation, stale cursors and edits
during a request. SQLite triggers abort at the final push settlement and
after inserting the pull cursor. Both tests reopen, verify that all writes
and marks rolled back, and retry successfully.

The focused cases also pull the web settings row with `pending: false` at
revision 12, reopen, edit it, receive a conflicting winner, reopen and
push a second edit. They check staging and both export formats against
SQLite. A mixed batch test retries missing, null, zero, negative,
fractional and wrong-type winner revisions. After each rejected reply
the store reopens with every sibling still pending. A valid retry settles
the winners, explicit refusal and omitted acceptance together.

### Pass boundaries and differences from web

- A single pass owns the writer's replication slot. Ordinary local writes
  can run while the transport is suspended. Each dispatch and transaction
  checks the pass and shown generation. A switch, restore session change
  or successful role restore invalidates outstanding work. A stale cursor
  stops settlement. No transaction waits on the network.
- Space and account kinds come from the native registry. Push sends up
  to 400 records per kind in UTF-16 ID order. It reads pending versions
  again for each batch. Accepted siblings, refused rows and server winners
  settle in one transaction. The server decides conflicts. A local edit
  with a newer pending version survives even if its payload later returns
  to the sent value. Counts reflect the response, while the ordered change
  list includes only winners actually applied.
- SQL returns positive integer revisions for winners and NULL for
  refusals. The web adapter converts NULL to zero. Native accepts zero
  only with a nonempty envelope `refused` reason. A missing, nonnumeric,
  fractional or negative revision invalidates the entire push reply
  before settlement. Omission of a sent row still means acceptance.
- As in web `withoutSyncMark`, only the top-level `dirty` mark is stripped
  from synced data. Payload fields named `pending` or `refused` survive
  pulls, push winners, local edits, staging and subsequent pushes. SQLite
  tracks pending versions and refusals in separate columns. Those columns
  never enter the payload. The two native file formats deliberately
  reserve all three top-level keys in both directions.
- A pull asks for 1,000 records after the cursor, continuing through short
  pages until an empty response. Each page commits clean replacements,
  refusal removal and its cursor together. New kinds restart at zero and
  retain the old catch-up boundary through interruption. During catch-up,
  known kinds and refused IDs are skipped through that boundary. Elsewhere
  a pending or refused record survives an equal or older row. Clean echoes
  ignore object key order. Array order matters.
- Native commits each page before dispatching the next request. Web
  prefetches the next page. This changes overlap and lets native recheck
  scope before each request. Malformed or ambiguous push replies and
  non-increasing pull revisions fail the operation. Invalid pull payloads
  are skipped while their valid revisions advance. Native also checks the
  payload timestamp against the normalized envelope.
- SQLite stores the refusal reason on the row. An edit clears it immediately
  and makes the row pending. Web can retain an edited refusal until push.
  The replay projects refusals in registry and ID order. SQLite does not
  track the web list's historical insertion order. Supplying an explicit
  writable subset removes disallowed pending rows and resets that set's
  cursor as on web. Native also filters later pushes if new edits arrive
  mid-pass. A pull-only pass never removes edits this way.

The low-level S1–S2 pass assumes a loaded space. A loading marker blocks
ordinary space replication. Use the S3 runner for a space that may need a
first load.

## S3 first-load recovery (#120)

The package-only `Replicator.syncSpace(in:writable:stamp:)` uses the injected
transport and a synchronous source of training timestamps and IDs. It has no
app caller. A coordinator entering a different account space can call
`showSpaceForSync(from:account:id:)` to commit the new generation and its
loading marker together. The lower-level `switchShownSpace` only changes
the shown scope. On a first sync of the current space the runner checks for
a marker or cursor and counts existing programs in one writer transaction.
A cursor by itself, even at zero during a registry catch-up, means loaded.

Read `StoreCommand.spaceAvailability` in the same transaction as screen data.

- `locked` means the space had no local programs. Pages land directly in
  records. Space reads, including history and individual IDs, and local
  writes throw until the load settles. Account rows remain independent.
- `localPrograms` means pages go into the scoped staging table. Only
  preexisting programs and successful local inserts are in records. Local
  edits can regenerate plans and a running workout can continue. A write
  cannot move an existing record or claim a staged ID from another program.
  New program IDs are checked against all arrived program IDs, including
  those seen only on child rows. The fixed `one-offs` ID may be created
  after its remote copy arrives. Both copies then merge normally.
- `ready` means no marker remains. Both loading modes block restore
  preview and confirmation. Files export remains anonymous-only.

Each nonempty page commits its records or staged rows, arrived IDs and
space cursor together. A registry upgrade during loading keeps the staged
rows and the catch-up boundary. The empty page ends the load in one
transaction. It merges staged rows against the latest local edits, keeps
pending or refused ties, regenerates every live unended program when
plan writes are allowed, and deletes the loading marker and staged rows.
The next request can then push. As in the web runner, up to three ordinary
rounds follow. Each completed pull settles changes to structure or logs.
The caller retries a failed run from the durable cursor.

### Workout conflicts and interrupted ordinary rounds

A remote replacement must leave the active workout usable. If a staged
merge, ordinary page or push winner would delete the active program or
day, move the day to another program or end the program, the writer rolls
back the batch to a savepoint. The outer transaction queues regeneration
for that owner, space and program before reporting
`ReplicationError.activeWorkoutConflict`. This can advance the store
revision. The workout and its undo survive. The user can reopen, finish
or discard the workout locally, then retry.
A staged load keeps its rows, marker and last page cursor. No push starts
while it waits. An ordinary pull keeps its previous cursor. For a push,
the server may already have seen the request. Its local batch stays pending
until retry. Earlier successful transactions remain committed.

While the program has queued work, undo still tombstones the log and
clears the undo entry. It leaves saved plans alone. Logging again,
finishing, discarding and changing structure also defer derived goal
updates until the pull settles. Otherwise a new timestamp can outrank
an observed manual goal. Staging an override queues its program as soon
as that page commits. An explicit goal edit still follows timestamp
ordering. Unrelated programs continue normally.

A queued quick swap hides its open giver slots in training reads and
keeps the underlying plans intact. Giving sets back exposes them again.
If the swap stays in place, authorized settlement checks the replacement,
giver, original plan and live log references before retiring moved slots.
The slot link and queued week survive a failed deletion push. A replay
of the exact original row keeps that set hidden and retries deletion
when authorized. An acknowledgement, refusal or a different server
version retires the link. A later plan at a reused ID remains visible.

In an account space the store also saves the exact sets moved by a
quick swap, even before sync starts. If set 2 was logged first, giving
back set 1 must not append set 3. While the replacement remains active,
a server winner above the temporary set count survives regeneration.
The shared goal generator and web rules are unchanged.

A swap made before the interruption may already have deleted its
original slots. Give-back can use the original ID for an unreferenced
slot with the recorded deletion. The local draft is trainable immediately
and contains no staged goal. It has no pending mark, so a live incoming
plan wins regardless of the draft clock. An explicit edit still has
normal pending priority. Only a replay of the exact recorded deletion
is ignored for the unchanged draft. With no competing plan, authorized
settlement queues it for push. Derived targets can remain stale offline.

Give-back records which plan the next log depends on even when the
regeneration queue is empty. This includes a newly written plan with
a reused or fresh ID and an existing pending or refused plan. A hidden
slot returned during a load keeps its sync state and the phone trains
without exposing staged goals. Outside a load, an acknowledged live
slot needs no wait. Anonymous workouts do not use these dependencies.

A returned plan becoming pending does not release its log. The log
waits for a matching live server plan or a successful push decision.
If a deletion wins, the phone preserves that deletion, queues the
program again and keeps the completed set visible using its local
draft. This training view does not feed the generator or the transport.
After the pull finishes the phone looks for an open slot for the same
program, exercise, week and set number, creating a fresh one if needed.
It skips refused plans, live log references anywhere in that space and
slots reserved by other returns, including claims in the same transaction.
Only a pending log that exactly matches the saved unsent version can
move. A local correction to the same set updates both copies atomically.
A synced replacement stays where the server put it. If the saved version
cannot account for a pending log on the defeated slot, settlement fails
with `invalidated` and retains the queue for recovery.

The dependency lasts through the next plan decision. Permission loss
can delay both writes. A refusal leaves the log local until the plan
is accepted or replaced by a live winner. A waiting log by itself
does not cause extra empty rounds.

Discarding a replacement made before the interruption can temporarily
leave no open sets in the workout week. The queue retains the earliest
editing week per owner, space and program. Settlement passes it to the
goal generator so apparent progress to a later week cannot freeze the
missing sets. A failed commit preserves the week and local swap state.

When a staged day has moved to another program or has a parentless
tombstone, discarding a one-off removes just the local one-off day row
without sending a day deletion. The staged row remains intact for retry.
The usual ownership checks still apply to edits and inserts.

Undo checks the saved log, the set it belonged to and every plan changed
by logging against their values just after the log. Replacing one of them
retires the undo and advances the session revision in the same transaction.
Unrelated changes leave it usable. The undo command checks the values again
before writing. A legacy undo that would restore plans without saved
post-log values is retired conservatively.

Ordinary pages and push winners persist affected program IDs with each
accepted change. The runner waits for an empty pull page before generating
goals, so a manual goal on a later page can arrive first. A failed request,
cancellation or restart leaves the work queued. Regeneration and removal
of that scope's work commit together. The low-level replication pass can
queue work but only the space runner settles it.

An explicit writable set limits every push. If it excludes `setPlans`,
the runner leaves regeneration queued until a complete pull with permission
to write plans. This also applies to first load. If permission disappears
after a failed plan push, the same transaction queues the affected programs,
records their earliest live plan week, removes unwritable pending plans
and resets the cursor. Replaying unchanged
structure leaves that work queued. An empty pull with restored permission
can then rebuild missing plans. The web client kind list
includes derived set plans and excludes trainer note replies. These tests
exercise kind filtering. Server enforcement of individual row permissions
remains separate from this synthetic transport and from B3 restore rules.

### Reproduce the recovery checks

```sh
swift test --package-path ios/WorkoutKit --filter testFirstLoad
swift test --package-path ios/WorkoutKit --filter testSpaceRecovery
swift test --package-path ios/WorkoutKit --filter testReplication
nvm use
pnpm exec vitest run src/sync/half-pulled-edit.test.ts src/sync/engine.test.ts src/sync/runner.test.ts src/sync/spaceLifecycle.test.ts
pnpm replication:check
```

[FirstLoadTests](WorkoutKit/Tests/WorkoutKitTests/FirstLoadTests.swift)
uses synthetic rows and checks request order, cursor, kind registry and
push IDs before returning pages. The macOS debug suite includes 12 tests.
One launches eight child processes across the two loading modes. Each
child sends itself SIGKILL after committing one of three pages or inside
SQLite's final commit hook. The parent reopens the same database each time.

| Last event before interruption | Reopened cursor | Incoming rows in records when locked | Rows staged with a local program |
| --- | ---: | ---: | ---: |
| Program, day and exercise | 3 | 3 | 3 |
| Manual goal | 4 | 4 | 4 |
| Active state | 5 | 5 | 5 |
| Final merge and regeneration before commit | 5 | 5 | 5 |

In both modes the manual override survives, the uncommitted generated plan
is absent, and retry pulls after 5. Only the missing second set goes up.
Other tests abort page and final writes, cancel a request and a transaction,
retry after undo, switch accounts and generations, reject late replies,
and exercise a partial catch-up, an active one-off, quick swap and logging.
The simulator runs the same cases except the macOS process-kill test.

[SpaceRecoveryTests](WorkoutKit/Tests/WorkoutKitTests/SpaceRecoveryTests.swift)
adds 34 synthetic SQLite tests. They log a set that moves a second-week
goal from 20 to 22, then deliver a manual override of 80 by staged merge,
ordinary pull and push winner. After reopen a stale undo leaves the goal
clean and unchanged. Tests also deliver program and day deletions and an
ended state, reopen after the conflict, finish or discard and retry.
A failed request after exercise revision 6 leaves zero new plans. Retry
after 6 creates the two missing sets, or only the second if the first
arrives as a manual plan. SQL triggers interrupt undo invalidation and
queue cleanup. A debug SQLite hook cancels during cleanup. Other cases
cover owner and space changes, restricted writes and migration retry.

A stateful synthetic server keeps one current row per key. It accepts a
newer write at 1100 over a manual goal at 50 and cannot replay the old
version afterward. Twelve cases combine the three conflicts with ordinary
or staged sync and finish or discard. They reopen after conflict and
workout exit, lose a push acknowledgement after the server commits, then
reopen and retry. No plan goes up and both copies keep the override of 80.
A separate explicit edit to 95 at 1200 wins. This model avoids conflicting
equal timestamps and leaves hash tie-breaking to the web reference tests.
Other cases interrupt between staged pages, abort one-off discard for
both day variants, and abort a permission reset before replaying unchanged
structure with only log writes allowed. Restoring client permissions and
pulling an empty page sends exactly the two missing plans.

The server also checks undo at 1000 and discard at 1100 in both loading
modes, with variants for logging again and swapping, giving back and
adding an exercise. After a lost acknowledgement, the log remains undone,
neither original plan was pushed and the override remains 80 on both sides.
A separate out-of-order test keeps a swap and protects its logged set.
Two-day tests complete one day and swap all remaining sets on the other.
After discard and reopen, retry returns both week-one giver sets, keeps
the completed day and shows no replacement. Tests interrupt cleanup,
switch owners and spaces, restrict permissions before regeneration, and
drop plan permission after a failed push of the newly restored sets.

The give-back matrix uses candidate IDs on both sides of the original
slot in UTF-16 order. It swaps before and after staging, leaves the week
unlogged or records a set, and tests a newer explicit edit. The synthetic
server loses the first acknowledgement after commit. With no explicit
edit, both sides keep the override of 80 at time 50 after settlement
at 1100 and retry at 1200. Neither sends a competing giver plan. An
ordinary interruption with no server plan also exercises draft promotion.

The kept-swap test logs set 2 first, swaps set 1 and interrupts deletion
before acceptance or after server commit. It revokes plan writes, replays
from zero and restores permission after reopen. Both paths keep exactly
the logged set and the replacement for set 1, and preserve the server
log. Only the pre-acceptance failure resends the deletion. A newer live
server plan supersedes that intent. A SQLite trigger aborts acknowledgement
cleanup in a separate test, then retry accepts a legitimate later plan.

A second matrix covers 24 combinations of one set or either of two
sets moved, ordinary or staged sync, an exact deletion replay or a live
manual goal, and an open or logged return. It reopens before give-back
and retry, loses an acknowledgement and checks both stores. A logged
return completes exactly the expected sets, leaves no open set, and
appears in workout history. Other tests cover a different deletion
before and after give-back, both kinds of refusal, and a newer set 2
above a reduced count of one. A trigger aborts draft cleanup after
marking the plan pending. Reopen recovers the exact deletion, draft
and log together, with no request sent before the failed commit.

[ReturnedPlanTests](WorkoutKit/Tests/WorkoutKitTests/ReturnedPlanTests.swift)
adds fourteen tests under the same `testSpaceRecovery` filter. The synthetic
server checks every dependent log against the live plan at dispatch.
Cases cover a swap during loading with a staged or later deletion and
a clean, pending or refused original. Others stop before plan acceptance,
deliver two consecutive winning deletions, lose an acknowledgement,
refuse a plan before or after logging and change permissions between
fresh ID attempts. After reopen and successful retry, one completed
set remains visible in training and history. SQL triggers abort the
winner, log redirection, acknowledgement and permission reset. A replay
reuses the replacement ID without picking up the old swap. Other owners
and spaces retain their own entries.

The immediate give-back cases start with an empty queue, reopen the
store and check every outgoing log against the synthetic server. With
a synced set already occupying the first match, recovery uses a later
open slot or creates a separate plan. Two pending sets compete for
zero, one or two open slots. Tests force ID collisions and abort the
second claim, reopen and verify both sets survive alongside the synced
history with no open set, pending marks or outstanding dependencies.
Other cases preserve a local correction, accept a newer server log or
verify that an inconsistent saved copy rolls back settlement.

### Differences and limits

- The native marker uses the existing owner/space key and a load identity.
  Local and newly made IDs come from the programs table, while the marker
  retains arrived IDs as exact UTF-16 units. Web stores three lists. Native
  rechecks the marker in SQLite on each command and rejects raw reads in
  locked spaces. An unrecognized account marker stays locked.
- Native serializes requests and commits the empty-page cursor update
  with finalization. Web can prefetch and saves its cursor separately.
  The native tests mirror the web cases using a scripted transport.
  The web reference tests run separately against PGlite.
- S4 adds a package coordinator for membership and lifecycle transitions.
  Live transport, authentication and cross-device tests remain open.
  There is no legacy web active-setting migration on native.
  Signed-in restore and sign-in after restore stay disabled pending #109
  and #111. A newer server goal beats an older pending plan in these tests.
  The synthetic restored-goal comparisons below also cover regeneration.

## S4 sync lifecycle and account isolation (#120)

[SyncLifecycle](WorkoutKit/Sources/WorkoutSync/SyncLifecycle.swift) is
package-only. It has a synthetic transport and no app caller. A trusted
test coordinator grants a fresh `SyncBinding` for the exact account,
shown space and generation before discovery. Installing another binding
or revoking this one invalidates work across connections. Use
`sessionCommand` for reads and edits associated with the grant. The
older raw store commands and space setters remain storage primitives
for the offline app and package tests. They are not an auth boundary.

Connections to the same SQLite file in this process share one run.
An overlapping sync gets `busy`. A transition can interrupt sync. Other
transitions wait for an explicit retry on `busy`. A late completion
cannot release a successor's slot. Each operation checks its binding
before preparing the request, again at handoff, and when applying the
reply. The adapter prepares without a payload, pins the same session
object and enqueues synchronously under the gate. Only the reply can
then suspend. A sent request can still reach its original destination.
No transaction or lock spans a network wait. Local edits remain possible
during a request. The S1 pending version and S3 load checks still apply.

The runner reads authoritative membership first, then syncs account
records and the shown space under the same grant. There is no prefetch.
A client omits note replies per the web kind registry. The synthetic
adapter does not grant row-level permission. A real server must enforce
membership, role and ownership on every operation. An account with no
shown space uses its own account namespace with the `local` placeholder.
It can sync account records only. The switch from there into the personal
space adopts anonymous rows ([auth-sync.md](docs/auth-sync.md)).

### What changes on the phone

- A switch checks the source again after discovery and refuses unsent
  or refused space edits. It clears space records and recovery state,
  bumps the generation and installs the new loading marker together.
  Account records, including their sync marks, stay. The native package
  requires finishing or discarding an active workout before switching.
  Web can carry a tagged session between spaces. Native cannot safely
  relink it after downloading replacement plans yet.
- Leave requires client membership. Deleting a shown client space
  requires a trainer and excludes personal spaces. Confirmed departure
  or membership loss clears space rows, cursors, staging, undo, the
  running session and reconciliation state. A later personal sync begins
  with a fresh space. Confirmed account deletion, local forget or account
  replacement clears signed-in namespaces and preserves separate
  anonymous data. These are explicit destructive operations. No UI,
  backup prompt or sign-out policy is enabled here.
- Before dispatching a destructive request, the store durably locks
  reads and writes. Resume the same action with the same operation ID
  after interruption. An explicit denial unlocks the original rows under
  a new generation. A lost reply or failed cleanup leaves the lock in
  place across relaunch. Local forget can be retried directly. Interrupted
  removal on lost access finishes on the next sync before discovery.
  If the initial lock cannot commit, no destructive request is sent.
  A live adapter will need an authoritative way to
  recover an uncertain decision. The synthetic operation ID is not a new
  field in the existing server protocol.
- On a valid membership reply that omits the shown space, the store
  checks the exact run and immediately denies the old session and its
  restore grant across connections. A stale reply cannot revoke a new
  grant even for the same account, space and generation. Cancellation
  can delay clearing rows but cannot roll back the removal marker. If
  that first write fails, an in-memory denial follows the database file
  across connection closes and reopens. A fresh grant can retry cleanup
  before any network request. If no write can commit, this denial cannot
  survive process termination. A future live coordinator must revalidate
  membership before allowing access after restart.
- Successful bound B3 confirmation consumes both the sync binding and
  restore grant, including for account-only restores. A fresh grant and
  preview are required for another restore. A failed transaction leaves
  the same preview retryable. Unbound synthetic B3 replay still permits
  repeated previews. A restore that writes space rows also blocks subsequent
  replication of that scope across relaunch. In the #109 and #111 case
  the backup's 60 override was stamped at 10 and the server's 80 at 50.
  Regeneration changed the restored goal from 25 to 20 and restamped the
  row at 100. Neither runner sent it. The server retained 80 and the
  offline copy retained 60. This demonstrates why whole-row time is
  insufficient. It does not choose a new winner. Anonymous programs
  cannot enter sync through `showSpaceForSync`. Signed-in restore and
  restore followed by sign-in remain disabled in the app.

### Reproduce the lifecycle checks

```sh
swift test --package-path ios/WorkoutKit --filter testLifecycle
swift test --package-path ios/WorkoutKit --filter 'testLifecycleReview|testRole'
swift test --package-path ios/WorkoutKit --filter 'testReplication|testFirstLoad|testSpaceRecovery'
ios/scripts/verify.sh
nvm use
pnpm replication:check
pnpm exec vitest run src/sync/half-pulled-edit.test.ts src/sync/engine.test.ts src/sync/runner.test.ts src/sync/spaceLifecycle.test.ts
pnpm exec vitest run src/sync/account.test.ts src/sync/backup.test.ts src/sync/schema.test.ts src/sync/swap.test.ts src/db/io.test.ts src/domain/backup.test.ts src/db/backup.test.ts
```

[LifecycleTests](WorkoutKit/Tests/WorkoutKitTests/LifecycleTests.swift)
uses two writer actors on the same real SQLite file and reopens it for
the final checks. The matrix covers 11 request positions, eight
interventions and two suspension points, for 176 cases. Positions cover
discovery, account and space pushes, nonempty and terminal pulls, and
both direct and staged first loads. Interventions cover grant replacement,
switch, leave, space deletion, account deletion, forget, account change
and restore. A blocked restore during first load is followed by revocation.
A switch during a pending space push fails and preserves the edit.
The transport checks the exact grant, request order and outgoing rows.
Each `S4` trace prints the event order and expected and actual changes
after resuming, plus account and space cursors. A missing cursor is -1.

Additional tests release a client page while the personal space is
loading and after it finishes, then check every subsequent request.
The review regressions abort the initial removal insert, cancel at reply
and during that insert, close and reopen all connections, and retry
without a network call. They also replace the binding before a stale
removal arrives and exercise restore rollback, retry and renewal across
two connections for both space and account-only restores.

Other cases cover an edit during discovery, a stale preview after switching
away and back, invalidated and mismatched sessions, exact Unicode IDs,
interrupted deletion, failed wipe and switch, refusal, active workouts,
cancellation, migration rollback and recovery. A denied or failed
operation cannot put data in another namespace. The tests run entirely
on synthetic data. Web references run separately. Native tests do not
cover web tabs, another native process, live credentials, a hosted
service or cross-device convergence.

## S4 restored goals (#109, #111, #120)

An anonymous restore now records the original slot, choice and update
time for each live plan it actually writes. This happens before goal
generation, inside the same SQLite transaction. A generated weight, a
log or a deletion does not erase the original choice. Setting a goal
(even to the same value), clearing it or reusing a deterministic slot
retires that marker. Applying a goal to future weeks also retires the
markers of later overrides actually cleared. Markers stay out of both
file formats and the sync payload.

File preview and first-load settlement compare incoming plans against
that original clock. A newer manual choice can beat a later generated
timestamp. When an incoming log would survive the merge, its exercise
week also keeps the generated sibling goals it was trained against.
A newer local log deletion prevents that constraint. An untouched base
without incoming training still allows earned progression.

Before writing incoming rows, the writer checks the local week and live
logs, including archived history. A goal difference in a past or logged
week throws `GoalConflict`. The file stays unapplied or the staged load
stays editable with its cursor, arrivals, pending rows and markers intact.
The package accepts one side per exercise week. Choosing incoming keeps
the source rows and clocks. Choosing local restamps those plans for push
and requires a clock later than the competing choice. Neither choice
rewrites actuals. The writer checks the resulting goals again after
regeneration, before committing. A missing parent, mismatched exercise
or sibling, reused slot, competing log version or insufficient authority
blocks the choice. The review is tied to the connection, destination,
revision and exact preview or load. Any intervening store write or reopen
requires a new review. This is stricter than comparing only relevant
web rows. Successful staged settlement clears scoped markers before
ordinary sync can push.

### Reproduce the goal comparisons

```sh
swift test --package-path ios/WorkoutKit --filter testRestoredGoal
swift test --package-path ios/WorkoutKit --filter 'testLifecycle|testReplication|testFirstLoad|testSpaceRecovery|testRole'
nvm use
pnpm exec vitest run --config fixtures/replication/restored-goals/vitest.config.ts --mode check
pnpm exec vitest run src/sync/restored-goals.test.ts
```

[RestoredGoalTests](WorkoutKit/Tests/WorkoutKitTests/RestoredGoalTests.swift)
replays [all 11 web cases](../fixtures/replication/restored-goals/README.md)
from empty SQLite files. Only inputs drive the 111 operations and 43 ID
draws. The server starts with incoming rows and their revision head,
advances its sequence on each attempted insert and retains winners through
retry and a fresh peer pull. The terminal pull is suspended while the
local edits run. The 35 observations compare ordered preview keys, all
recorded programs, exercises, plans and logs, dirty flags, pending count,
markers, staged envelopes, loading state and cursors. Retry and peer
checks use separate reads. Cases cover discovery, staged edits,
progression, explicit clear, swap and reswap, trained siblings, stale
previews, interruption and explicit reaffirmation after restart.

Additional tests exercise both choices for file and staged conflicts.
They retain the 45 and 50 logged actuals with either the 60 or 80
override, inject failure after regeneration, retry, compare a fresh peer,
and reject an old review, an invalid clock, a competing log, a missing
day and lost plan permission. Other controls cover a legacy plan without
creation time, propagation, slot reuse, a newer log tombstone, a failed
baseline insert and migration rollback.

Discovery here is a test-only handoff into an empty synthetic account.
Quick swap uses a temporary native workout session. The test server
models owner writes and rejects divergent equal-time payloads outside
the fixtures. It does not implement SQL hashing, authentication or a
hosted service. Two paths present the review screen: an anonymous Files
restore, below, and the first sync after signing in with a restored
backup. Signed-in restore remains disabled.

### Signed-in goal review

A staged `GoalConflict` reaches the app as `AccountSnapshot.goalReview`.
`AccountService.resolveGoals` returns the choices to the settlement
transaction above. Both paths share `GoalReviewForm`.
[auth-sync.md](docs/auth-sync.md#what-the-app-does) has the behavior.

```sh
swift test --package-path ios/WorkoutKit --filter 'GoalReview|testRestoredGoal'
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/AccountSyncTests
```

### Offline Files goal review

The app handles a thrown `GoalConflict` using its read-only groups and
`goals(for:)`. These expose comparison values and labels. Full plan rows
and the store, source and revision checks stay in the package.
`resolution(_:)` returns an opaque decision only for a complete set of
choices on an unblocked review. The app passes it and the same preview
to `confirmPhoneRestoreWithSnapshot(_:_:resolution:)`. A transient
failure can retry that decision. Revalidation and the final training
snapshot both run in the writer before commit.

File and staged reviews compare effective per-side settings as in
`src/domain/perSide.ts` and #156. When `perSide` is absent, the app uses
the exercise name, metric and bundled catalog. An explicit empty object
suppresses guessing. Omitted flags and false compare equally. Interval
exercises ignore both flags. A different counting rule on either side
blocks the entire review, including replay of an earlier decision.

```sh
swift test --package-path ios/WorkoutKit --filter 'testFileGoalReview|testRestoredGoal|testPerSide|ExerciseLibraryTests'
ios/scripts/verify.sh
```

[FileGoalReviewTests](WorkoutKit/Tests/WorkoutKitTests/FileGoalReviewTests.swift)
uses the public anonymous file API. A deleted second result at 50
keeps the file’s older copy at 22 out of the comparison. A competing
version at 51 blocks both choices. The successful cases check the
original first log, second deletion and chosen plan after reopening.
A full swap before two same-named exercises checks positions directly
against the logger, with file order reversed and different choices.
Other cases reject an old decision, a substituted preview, a clock
tie and mismatched units. The store suite also injects failure after
regeneration and retries the same resolution.

A staged mismatch test reopens SQLite after each blocked decision and
checks the pending rows, logged results, staged records and zero pushes.

The five goal journeys in [BackupTests](WorkoutGuyUITests/BackupTests.swift)
use the debug-only UUID-scoped Files substitute and real SQLite. They
check cancellation, launch with stored results, both choices, mixed
choices for two Monday presses and one Thursday press, a blocked history,
incompatible per-side settings, a new owner check after a stale review
and retry after simulated storage failure. The UI shows
the selection with both a symbol and the selected accessibility trait.
The initial review heading receives accessibility focus. Simulator
automation checks labels and interaction. Physical-device VoiceOver,
large text and external file providers still need hands-on checks.

## S5 native account sessions (#120)

[SessionCoordinator](WorkoutKit/Sources/WorkoutSync/SessionCoordinator.swift)
is a package-only actor. The app reaches it only through the public
`AccountService` seam described in [docs/auth-sync.md](docs/auth-sync.md),
which also covers the sign-in, onboarding and sync shell, the live gate
and the synthetic Debug provider. Release builds have no provider:
`LiveSync.isEnabled` is false and no callback URL, production service or
account is configured. The injected
[transport](WorkoutKit/Sources/WorkoutSync/SessionTransport.swift) handles
synthetic identity checks and supplies the S4 adapter for a pinned binding.
Only the adapter sees the access credential. Neither files nor SQLite
contain credentials, codes, callback state or CAPTCHA values.

### Access and recovery

- A new coordinator invalidates the previous grant across connections.
  A managed account rejects raw commands, raw space switches, unbound
  replication and synthetic B3 grants. The coordinator must authenticate
  the exact stored owner online and check current S4 membership before
  granting reads or edits. A restart offline keeps the data locked.
  This is stricter than web's cached offline identity. An already verified
  session keeps local access while the app stays open, even past expiry.
  Time is injected in milliseconds. Expiry blocks dispatch and late record
  replies. A renewal keeps the grant and its scope, and every sync checks
  membership again before it moves a record. Revocation closes the grant.
- A first login proposes an account destination in memory. SQLite stays
  anonymous during membership discovery. The writer checks for an
  active workout and another account's rows again at dispatch and commit,
  including work added by another connection. Anonymous rows stay anonymous
  until the first switch into a space. Cancellation or restart leaves the
  installation eligible for a different account. An established owner
  remains pinned even with zero rows. Fresh authentication for that owner
  retires the previous session before requesting membership.
- A fresh login saves credentials only after a valid membership reply.
  The shared store gate serializes promotion and rollback with the next
  coordinator claim. Cancellation can still win during the vault write.
  The permit accepts promotion just before SQLite commits. A later cancel
  of the old login cannot revoke the completed session. If the vault write
  outlives a failed commit, the unmatched item cannot resume. Refresh
  of a previously confirmed instance keeps its rotated credentials for
  retry if membership goes offline. Access still waits for validation.
- A migrated S4 decision can finish only after authenticating the exact
  owner and matching the stored space and generation. Leave, space deletion
  and account deletion replay the original operation UUID, even if the
  server already removed membership. An interrupted local forget or
  confirmed removal completes locally. A refusal retains the pending and
  refused rows. Accepted space removal keeps account rows. Forget and
  accepted account deletion clear signed-in data and the session marker.
  Recovery returns `scopeChanged` or `denied`. Reopen the coordinator
  and validate the new scope before access. Recovery cannot read records
  or run sync. A real adapter must support exact replay and still needs
  a recovery policy if a deleted identity can no longer authenticate.
- A different owner cannot replace signed-in rows through a callback.
  Switching spaces uses S4 and requires reopening the coordinator for the
  new generation. S3 loading visibility and the restored-program fence
  still apply. Signed-in restore and restore followed by sign-in stay disabled.
- Email uses the trimmed address and a 6–10 digit code. When configured,
  send and verify each take a fresh CAPTCHA response. Only digests of
  consumed responses stay in memory for that coordinator. The provider must
  enforce validity and single use. Each Google attempt has fresh state and
  an S256 PKCE challenge. Matching callbacks consume the attempt before
  exchange, even on cancellation. Restart discards unfinished attempts.
- Authorization loss invalidates the exact permit first. The coordinator
  tries both a durable SQLite denial and Keychain removal. Failure of
  either barrier leaves the other effective. If neither store can write,
  an in-memory denial cannot survive termination. Restart still requires
  online validation. A denial preserves unsent data for same-owner recovery.
- Sync first when possible. Sign-out refuses unsent or refused records
  and active workouts unless the caller explicitly accepts local loss.
  SQLite locks access before dispatch. A lost response retries sign-out
  for the same session instance. After acknowledgement, the coordinator
  records local cleanup pending, removes the credential, then clears
  signed-in rows and returns to anonymous in one SQLite transaction.
  Interrupted cleanup can finish offline without another server request.
  A missing credential during an unacknowledged sign-out stays locked.
  A live adapter still needs a verified recovery path for that case and
  for ambiguous sign-out replies. The local instance ID adds no server field.

### Storage and verification limits

[SessionVault](WorkoutKit/Sources/WorkoutSync/SessionVault.swift) uses a
non-synchronizing, device-only Keychain password item available when
unlocked. Give each installation and service its own stable namespace.
Tests allocate random temporary namespaces. The unsigned Mac and simulator
hosts on Gaius returned `errSecMissingEntitlement` (−34018) for protected
Keychain access. The denial test checks that a failed write cannot fall
back to memory. A separate debug-only macOS test directs Security at an
isolated temporary file keychain, then deletes it. It checks replacement,
isolation, login, restart, credential rotation and sign-out. Only this test
uses the deprecated macOS file keychain creation and deletion APIs.
Protected Keychain success on a signed physical device remains unverified.

```sh
swift test --package-path ios/WorkoutKit --filter 'testSession|testLifecycle|testRestoredGoal'
ios/scripts/verify.sh
nvm use
pnpm exec vitest run src/sync/sessionStorage.test.ts src/sync/runner.test.ts src/sync/account.test.ts src/sync/schema.test.ts
```

[SessionCoordinatorTests](WorkoutKit/Tests/WorkoutKitTests/SessionCoordinatorTests.swift)
uses temporary SQLite stores, synthetic replies and controlled suspension.
Redacted S5 traces show request order, expected and observed row counts,
pending counts and account/space cursors (−1 means absent). An expired
acknowledgement leaves one edit pending until retry. A failed wipe keeps
one locked row until cleanup, after which the next account sees none.
Tests reopen connections at crash boundaries. They do not kill the host.
They interrupt Google and email login during membership and at the final
vault write, replace a coordinator before its callback returns, and check
that an abandoned first login and a previously confirmed owner have
different recovery rules. Version 10 fixtures cover all five pending
actions with a forced SQLite rollback, reopen and retry. Further cases
cover mismatched generations, late acceptance after refusal and retained
pending and refused edits.

The web SQL tests run against disposable PGlite. Real email delivery,
CAPTCHA, Google redirect validation, provider token rotation, remote
sign-out semantics, two-identity authorization and sharing revocation,
and hosted web/iPhone convergence still require an isolated service.
No live provider or cross-process coordination ships in this slice. The
account UI runs only against the Debug synthetic provider until the
evidence in [docs/auth-sync.md](docs/auth-sync.md#the-live-gate) exists.

## Offline program lineup (#121)

Open **Programs** in the header or **Manage programs** below the workouts.
**New program** opens the [draft editor](#draft-programs-121) for
strength, cardio or mobility. **Keep inactive** and program file import
both leave the current selection alone. Pick an inactive program to make it current or queue it.
The review names the current and queued programs that will move to
inactive. Cancel keeps them in place. Queued programs can start now or
leave the queue. **End program** names the successor before confirmation.
Reopen an ended program as current when its type is free or as inactive
when another is current. Workouts and logged sets stay with each program.

With multiple types active, **By program** groups days under each program.
**Combined** shows planned days from each program's own current week,
unfinished first. **Up next** is computed independently for each type.
Switch back to **By program** to set up a day with no planned sets.
The view preference is saved in the existing account settings row. A
running workout takes precedence across relaunch, even when a different
program was activated more recently. Finish or discard it before changing
the lineup.

[ProgramSchedule](WorkoutKit/Sources/WorkoutDomain/ProgramSchedule.swift)
follows the web state rules. Missing type means strength. A live state
takes precedence over legacy ending dates. Newest state wins within each
type or queue, with equal times broken by UTF-16 program ID. Older claims
read as inactive and the next transition writes that result. Drafts,
templates, removed programs and the hidden one-off program stay out of
the lineup. [ProgramLineup](WorkoutKit/Sources/WorkoutStore/ProgramLineup.swift)
binds each review to its writer, owner, space, generation and revision.
The writer checks the schedule again, then commits the changed states,
pending versions and any reopen regeneration together. With multiple
live state records for one program, the last state ID in UTF-16 order
is authoritative, matching web lineup reads. The writer edits that exact
row even if the ID differs from the program ID. It preserves other
versions, creation time and unknown fields. When a new state would
overwrite another program’s row or an unowned tombstone, the writer
allocates a free ID. Exhausting eight attempts rolls back the transition.
No schema change.

```sh
swift test --package-path ios/WorkoutKit --filter 'ProgramScheduleTests|testLineup'
ios/scripts/verify.sh
```

[ProgramScheduleTests](WorkoutKit/Tests/WorkoutDomainTests/ProgramScheduleTests.swift)
replays all 16 actions in the v2 `program-states` fixture in a dedicated
SQLite test. It checks the web projections, generated IDs, rejected repeat
completion, final rows and pending marks. The general parity registry
still defers these commands. [Store tests](WorkoutKit/Tests/WorkoutKitTests/ProgramLineupTests.swift)
cover competing states, rollback on the last activation write, retry,
stale confirmations, space changes, legacy reopen, running workouts and
independent weeks and next days across reopen. The program file regression
compares both complete exports after an imported copy becomes current.
[Simulator journeys](WorkoutGuyUITests/ProgramLineupTests.swift) use the
offline launch guard and separate synthetic databases.

The logger and SQLite writer check the exercises with visible plans for
the selected day and week. Both the next set and an explicitly selected
set require a fresh check at write time. A metric change can arrive while
the workout is running. If the day becomes unsupported, reload removes
weight entry and offers **Finish early** and **Discard workout**. Finishing
early keeps the logged sets and records skips without actual values.
The active-workout store test pulls a synthetic change and checks both
exits across reopen. The simulator changes the test database after the
screen read and checks the rejected tap, relaunch, finish and history.

The W3 swap and W4 clock fixtures include a mixed day with a timed plank.
Both now start through the normal workout command. W3 also logs the
weighted sets through the normal next and selected set APIs.

**Limits.** The type groups programs. The simulator runs timed cardio
alongside weighted strength. Changing type, adding cycles, editing tags
and undo for lineup transitions remain open.
Physical VoiceOver, large text and one-handed checks remain open.
Sign-in and signed-in restore stay disabled.

## Set types and the last set (#121)

In a program or a one-off, use **Last set** when creating an exercise.
On a program day, the last-set menu changes the prescription for every
week. The highest live set number gets it. **Normal** removes the plan.
Use the type menu beside the open set to override this one entry. The
picker leaves entered numbers alone. Only **Log set** saves the type.
**Skip set** stores no type and still displays the prescription. A completed
normal set stays normal even if the exercise has an AMRAP last set.

| Type | Available on | What changes |
| --- | --- | --- |
| Warm-up | Weighted, reps only, timed | Log only. Rests as usual. Excluded from work sets, top sets, volume and goals. |
| Drop set | Weighted | Counts as work. Excluded from goal checks, double progression and recommendations. |
| To failure | Weighted, reps only, timed | Counts as work and is judged against the goal. |
| AMRAP | Weighted, reps only | Goal reps are the minimum, shown with a plus. Counts as work and is judged. |

Warm-ups cannot be planned. Ramp ticks remain a separate local checklist.
Interval timers have no set-type picker. In **Workout order**, the pencil
on a completed set changes only the type. **Undo type change** restores
the previous type and affected goals without deleting the set or resetting
rest. This is the workout’s single undo slot. Sync, reload and the undo
action check which live log the logger displays for that slot. A newer
log under a different ID invalidates the type edit’s undo. Timestamp
ties use UTF-16 ID order. An older losing log leaves undo available.
See [workout corrections](docs/workout-corrections.md) for editing finished
sets, [exercise history](docs/exercise-history.md) for record announcements
and [files](docs/files-settings.md) for CSV export.

A planned drop suppresses the preceding rest outside a superset. Opening
a drop suggests 80% of the previous numbered set’s actual load, falling
back to its effective goal, rounded down to the exercise increment.
Changing an open set’s type keeps the current numbers. **Add drop set**
stops rest and appends one weighted set to this week. Its opening type
survives relaunch and the log travels in program JSON. As with other
structure changes, appending replaces the previous undo opportunity.
The phone requires a completed exercise with a consistent count and
unique live set numbers. If removing a logged set left numbers 1 and 3,
the next drop is set 4 and the weekly count becomes 3. The archived
log stays in history. The next number must be at most 50.
Undoing the log or correcting an earlier set can make goal generation
remove and recreate the same numbered slot in one pass. For an open
drop in this workout, the store keeps the exact plan and pending version
through that pair of operations. A real reduction or swap can still
remove it. Reusing the ID with a new creation time does not inherit the
old drop suggestion.
An accepted interval result must be logged or discarded first. A live
phone session keeps its week editable through the final set. Web
regeneration can already freeze that week if every exercise is complete.
A type or numeric choice before logging is an editor draft and does not
survive process exit. Completed logs, plans and the running session do.

### Reproduce the set-type comparison

From the repository root with dependencies installed, use only synthetic data.

```sh
nvm use
export SET_TYPE_REPLAY_DIR="$(mktemp -d)"
swift test --package-path ios/WorkoutKit --filter SetTypes
pnpm exec vitest run --dir ios ios/scripts/set-types.test.ts
pnpm exec vitest run src/domain/{setTypes,goals,afterSet,stats,recommend,calendar}.test.ts src/db/{repo,stats,io,undo}.test.ts
```

The SQLite tests cover stale siblings, stale previous loads, plan changes,
corrections, rollback, retry, reopening, actual versus skipped types,
calendar work, counted sets and an independent copy through Files. A
collision with a foreign plan gives the new drop its own ID. The comparison
reads both the Swift export and the observations from the imported copy.
The web comparison creates its own program in fake IndexedDB, keeps
another exercise open during the drop, and compares live slots before
and after importing the Swift JSON. A 150 kg warm-up stays out of the
103 kg top set. The 80 kg drop contributes to 3,065 kg of volume.
Week two reaches 102.5 kg and the suggested start is 105.5 kg.
A second comparison runs web `removeSet`, `changeSetCount`, undo and
relogging against the SQLite case with a gap. After a 103 kg set, the
80 kg drop leaves the next goal at 102.5 kg. Web keeps the appended ID
in the mounted logger. The phone also checks creation time and preserves
the suggestion across relaunch. SQLite regressions exercise an interrupted
undo and retry, a sibling type edit, another drop at 62.5 kg, a collision
with a foreign plan, a real reduction, ID reuse and a quick swap.
The suite also pulls a 110 kg × 10 log over a 100 kg × 12 warm-up, reopens,
and verifies that a stale undo leaves actuals, goals and pending marks intact.
The simulator tests `testSetTypesWarmupAMRAPDropRetryAndRelaunch`
and `testSetTypesRepsAndTimeChoicesPreserveTypedValues` exercise
the real pickers, normal override, undo, failed-save retry, stored
weights, history and metric-specific choices.

## Delete and restore a program (#121)

In **Programs**, select a program and choose **Delete program**. With a
finished workout or any completed set, the app first explains the effect
on the calendar and progress. Cancel keeps everything visible. **End
program** keeps training visible after you stop using the program.
Skipped sets alone do not trigger confirmation. Deleting an untrained
program takes effect immediately.

- **Undo** is available for five seconds on the home screen, including
  after deleting the last program. A new edit or relaunch retires the
  offer. A retry of an undo you already tapped still checks the original
  deletion and destination.
- **Recently deleted** appears on the home screen and in **Programs**.
  It lists trained programs for 30 days from deletion, newest deletion
  first. Expand it and choose **Restore**. Equal names are numbered in
  list order for both sighted users and VoiceOver. The list refreshes
  on return to the app and checks expiry every minute. The writer checks
  the exact cutoff on every attempt. Expiry removes the listing only.
- Deletion hides training from the calendar, exercise history, program
  results and current week. Recovery brings back the old name, days,
  workouts, sets and progress. Only the program row changes. Its state
  remains attached to its original ID, even if another program now uses
  the name. Deleting a current program leaves its queued successor inactive
  while its parent is missing. On restore, the usual state rules apply.
  A newer current program can keep the recovered one inactive.

[ProgramRecovery](WorkoutKit/Sources/WorkoutStore/ProgramRecovery.swift)
checks the writer, owner, space, generation, revision and running workout
or timer. The program, pending version, backup checks and refreshed
training screen share one SQLite transaction. The deletion date follows
the phone clock. The merge version advances past a clock-ahead or
fractional version so replaying an older file cannot undo the action.
A version outside the real one-hour backup window rolls the action back.

**Differences and limits.** Web uses the current timestamp directly and
its program undo can replay an earlier row. iPhone rejects stale reviews
and undo receipts, checks expiry at restore time and excludes incomplete
deletion markers. Drafts, templates and the hidden one-off container stay
outside these actions. This is anonymous personal recovery only. Client
and trainer permissions, sign-in, signed-in restore, the full web progress
dashboard and physical-device accessibility checks remain separate.

### Reproduce program recovery

With the project dependencies installed, run from the repository root.

```sh
export RECOVERY_REPLAY_DIR="$(mktemp -d)"
swift test --package-path ios/WorkoutKit --filter ProgramRecovery
pnpm exec vitest run --dir ios ios/scripts/program-recovery.test.ts
pnpm exec vitest run src/db/deletedProgram.test.ts src/db/recentlyDeleted.test.ts
```

[SQLite tests](WorkoutKit/Tests/WorkoutKitTests/ProgramRecoveryTests.swift)
exercise confirmation, undo, expiry, state ownership, calendar and history,
lineup conflicts, cancellation, stale actions, storage failure and retry,
reopen, space isolation and repeated backup merges. The
[web comparison](scripts/program-recovery.test.ts) starts from the same
synthetic input in IndexedDB. It compares five snapshots before and after
delete, undo, a second deletion and next-day recovery. It uses web
repository, calendar and stats reads, comparing portable log fields
without local sync bookkeeping. [Simulator tests](WorkoutGuyUITests/ProgramLineupTests.swift)
exercise immediate deletion and undo, cancellation, the expired offer,
failed delete and restore with retry, duplicate names, progress, history
and relaunch.

## Program results and next draft (#121)

Open **Programs**, select a current, queued, inactive or ended program
and choose **Program results**. Finish or discard a running workout or
standalone timer first. The report uses the latest live log for each slot.
It compares actuals with the effective goal including manual changes.
AMRAP and failure sets count toward goals. Warm-ups and drop sets appear
separately. A skipped planned drop still counts as a drop. The percentage
uses judged completed sets. The planned total includes all visible slots.

The report groups lifts by day, including replaced exercises with history.
Deleted exercises stay out. Each lift shows its highest positive work weight
in the first and last weeks with such a weight. Top sets and their change
show “per side” when the exercise uses a weight per side. A log whose plan is gone
can still contribute to this comparison and to recommendations. Only
visible plans contribute to goal counts.

For an ended program choose **Start next program**. Repeat its lasting
structure or select a saved template. Switching source resets the proposed
name and weights. Review each weighted lift, edit the number, enter zero
or clear the field to leave its starting weight unset. **Cancel** closes
the review without creating a draft. **Next: edit program** creates an
independent [editable draft](#draft-programs-121) with fresh goals, even
when there are no weighted lifts. All prior manual overrides, logs, current
selections and queue entries stay with their originals. Leave and resume
the draft after relaunch, then choose whether to make it current.

Suggestions match normalized exercise names in the finished program.
Both weight and rep counting must agree with the target. Explicit choices
take precedence, including an empty per-side setting. When the setting is
absent the exercise name and catalog supply the usual defaults. The review
explains which sets it excluded. If no compatible history remains, it shows
the original starting weight or leaves the field blank. It never halves
or doubles a weight to reconcile different ways of counting.

The most common working weight in the last usable week wins, breaking
ties toward the heavier weight. The target range and increment determine
whether to increase, repeat or lower it. A conversion notice appears only
when that week's summary includes a converted set. Skips, warm-ups, drops,
sets without reps and weights that round to zero do not contribute. A
changed review requires reselection. Copying uses the same transaction,
pending marks, backup limits and collision checks as
[personal copies](#personal-program-copies-121).

**Open web differences.** The web repository compares raw weights across
units and per-side settings. Raw fixture replay retains that behavior.
For a 40 kg total press at 12 reps with an 8–12 range and a 2.5 kg step,
web suggests 42.5 for a per-side target. The native draft excludes that
set. For compatible counting, iPhone applies the web history converter,
rounding to half kilograms or whole pounds. For example, 100 lb becomes
45.5 kg before adding a 2.5 kg increment. Web returns 102.5 for that kg
template. The web report also omits per-side weight labels. No web
runtime behavior changed.

### Reproduce the offline comparison

With project dependencies installed, run from the repository root.

```sh
export RESULT_REPLAY_DIR="$(mktemp -d)"
swift test --package-path ios/WorkoutKit --filter 'ProgramResults|NextProgram'
pnpm exec vitest run --dir ios ios/scripts/program-results.test.ts
```

- [Store tests](WorkoutKit/Tests/WorkoutKitTests/ProgramResultsTests.swift)
  exercise all four metrics, skipped and special sets, replacement history,
  superseded logs, edited and cleared weights, an empty weight map, stale
  history and template changes, cross-connection rejection, cancellation
  after writes, rollback and retry, reopen and a full backup restore.
- [Web comparison](scripts/program-results.test.ts) loads the pre-review
  synthetic rows in IndexedDB, renders the real web results component,
  checks repository recommendations and runs both web copies. It checks
  side compatibility and converted suggestions independently with `perSideOf`,
  `weightIn` and `recommendStartWeight`. Draft comparison normalizes generated
  IDs and timestamps. SQLite and web cases include both directions, mixed
  same-name history, prior-week and mixed-week units, edits and reopen.
- `testProgramResultsWeightAndRepCountingAfterRestore` restores a synthetic
  file and reopens it to check both top-set labels, the change, exclusion
  notices, the template fallback and a blank starting weight.
- `testProgramResultsNextDraftCancelRetryAndRelaunch` trains a week,
  checks the active and ended reports, cancels a repeat, edits a saved
  template suggestion, retries an injected storage failure, reopens the
  draft and starts the new program with the edited weight and zero logs.

This is an offline personal flow. Sign-in and signed-in restore stay
disabled. Physical VoiceOver, large text and device checks remain open.

## Personal program copies (#121)

Open **Programs** and select a current, queued, inactive or ended program.
**Duplicate** suggests the original name followed by “copy” and puts the
result under **Inactive**. **Save as template** suggests the original name.
Find the result in **New program → From a template** and give the new
draft its own name. Neither action switches the current program or changes
the queue. Save requires a nonblank name. The editor previews the saved
name if it exceeds the web limit of 200 UTF-16 units. If the cut would
split a surrogate pair, shorten the name before saving. **Go back** or
**Cancel** leaves the source alone.

[ProgramDrafts.swift](WorkoutKit/Sources/WorkoutStore/ProgramDrafts.swift)
uses the same copy path for these actions and for starting from templates.
Days and lasting exercises receive fresh IDs. The replacement in a permanent
swap starts in week one. Temporary exercises and quick swaps stay behind,
including set-count reductions for weeks lent to quick swaps. Copies keep
library tags, program and exercise instructions, starting weights, per-side
settings, superset labels, timer prescriptions and applicable manual goals.
The goal generator starts at week one without logs or frozen weeks.
If multiple live manual goals map to the same exercise, week and set,
iPhone rejects the entire copy. The web copier can omit that set.
Workouts, logged results, workout notes and lineup state stay on the original.

Finish or discard any running workout or standalone timer first. The store
checks the reviewed connection, owner, space, generation and revision. It
inserts new slots without replacing existing records or taking over a live
log reference. The copy and its pending versions commit together after
checking phone backup limits. A stale review requires a fresh selection.
A failed write can be retried.

- [ProgramCopyTests](WorkoutKit/Tests/WorkoutKitTests/ProgramCopyTests.swift)
  covers a trained source, all four metrics, both swap types, independent
  edits, backup restore, reopen, pending versions and preservation of the
  original history, queue and existing draft. It also exercises cancellation
  after writes, stale selection, wrong space, ID collisions, oversized rows
  and a simulated storage failure.
- `testProgramCopyTrainedDuplicateRetryAndTemplateRelaunch` trains one
  week, cancels a duplicate, retries a failed save, saves a template and
  restarts the app. It creates and activates a program from the saved
  template and checks the first set starts unlogged at the original weight.
- The [draft comparison below](#draft-programs-121) also builds a trained
  source in the web repository. Swift and web each duplicate it, save a
  template and start a draft from that template.

Template management, trainer assignment, physical VoiceOver and
large-text checks remain open.

## Draft programs (#121)

On an empty phone use **New program**. With a lineup, open **Programs**
and choose **New program**. Start from scratch (1–104 weeks, default 6)
or pick **From a template**. The built-in strength and cardio plan has
five days and six weeks. Saved templates come from **Save as template** or Files. **Next:
edit program** saves an independent draft on this phone.

- **Rename program** and **Save name**, add or remove a week at the
  end, add a day, or select a day to add exercises and edit first-week
  goals. **Leave draft** returns home. Open **New program** and choose
  **Continue** after relaunch. Same-named drafts are numbered with the
  most recently updated first. Training is unavailable on a draft.
- **Create program** uses the displayed choice. **Make current** starts
  selected as on web. Review any current and queued programs of that
  type before confirming their move to inactive. Other types, workouts
  and history stay in place. **Keep inactive** creates the program under
  **Inactive** without changing the lineup. The choice resets when you
  leave the editor. **Discard draft** requires confirmation and marks
  just the draft program deleted, as in web program deletion. There is
  no native undo for discard.
- [ProgramDrafts.swift](WorkoutKit/Sources/WorkoutStore/ProgramDrafts.swift)
  copies lasting structure, notes, set counts and applicable manual goals
  into new program, day, exercise and plan IDs. Plans regenerate locally.
  Temporary swaps, training history and lineup state stay with the source.
  Extending a draft carries forward the previous week's explicit set counts.
  Shrinking removes the last week's plans through normal regeneration.
- Commands check the reviewed store, owner, space, generation and revision.
  Finish any workout or standalone run first. Each change and its pending
  versions commit together. Anonymous edits check the phone backup limits
  before commit. A full backup preserves drafts. Separate program file
  import strips the draft flag as before.
- A restored draft can have a later clock than this phone. Draft edits
  advance each replaced row's update time past its previous value, even
  for fractional dates. This includes changed set counts, manual and
  generated goals, removed or reused slots and displaced lineup states.
  The actual phone clock still sets the one-hour backup window. If the
  next version would exceed that limit, the entire edit rolls back.
  Check the clock or wait and try again. This rule applies to draft
  editing and completion. It does not change the general restore policy.

[ProgramDraftTests](WorkoutKit/Tests/WorkoutKitTests/ProgramDraftTests.swift)
covers SQLite reopen and restore, independent copies, slot collisions,
ownership, stale reviews, oversized copies, rollback, retry, pending
versions and displacement with history. The offline simulator journey
`testProgramDraftScratchResumeInactiveTemplateAndDiscard` exercises the
two sources, relaunch, failed completion, retry and both confirmation
dialogs. Existing creation journeys also use the two-step editor.
`testProgramDraftDisplacementNumbersBothMatchingNames` checks that the
review and confirmation alert use the lineup's newest-first numbering
for same-named current and queued programs. The `testProgramDraftAhead`
tests reopen SQLite and replay backups from ten minutes ahead after
edits, shrinking, extending, both completion choices and discard. They
also exercise rollback and retry at the one-hour limit.

Run from the repository root with web dependencies installed.

```sh
export DRAFT_REPLAY_DIR="$(mktemp -d)"
swift test --package-path ios/WorkoutKit --filter 'ProgramCopy|ProgramDraft|ProgramSchedule|Lineup'
pnpm exec vitest run --dir ios ios/scripts/program-drafts.test.ts
ios/scripts/verify.sh
```

The [comparison](scripts/program-drafts.test.ts) runs the web repository
against synthetic IndexedDB and checks four Swift backups. Two capture
the built-in and scratch journey before and after completion and discard.
The third compares an independently built saved template and its extended
copy, including a manual goal, per-week counts, a temporary exercise and
template metadata. The fourth compares all three copy destinations from
a trained source with mixed metrics, a permanent replacement and a quick
swap. The checks cover structure, deterministic
slot relationships, plan values and tombstones, and program states after
normalizing generated IDs and timestamps. The original has 582 live plans.
The five-week copy has 485.

**Limits.** Type is chosen at setup or inherited from the template.
Post-creation resizing remains open. Physical VoiceOver, large text and
device checks remain open. Sign-in and signed-in restore stay disabled.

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

[GymFloorTests](WorkoutKit/Tests/WorkoutKitTests/GymFloorTests.swift)
check real SQLite writes, stale inputs, rollback, ownership, pending
versions, mixed days, relaunch, logs, goals and backup round trips.
The six `testGymFloor…` [simulator journeys](WorkoutGuyUITests/TrainingTests.swift)
exercise the first four [web scenarios](../e2e/gym-floor.spec.ts)
with synthetic local workouts. They include failed settings save and
retry, nearest loads, changing the preview bar, a dumbbell exercise,
the kg EZ override, initial collapse, ramp changes, navigation and relaunch.
They also check interval cancellation, failed discard and retry.
[IntervalSetTests](WorkoutKit/Tests/WorkoutKitTests/IntervalSetTests.swift)
exercise rollback across reopen, stale confirmations after a new result
or a change to either slot, and navigation between two AMRAP exercises.
Hardware VoiceOver, large-text checks and live second-phone sync remain open.

Run the [independent comparison](scripts/gym-floor.test.ts) from the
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

[Store tests](WorkoutKit/Tests/WorkoutKitTests/StandaloneTimerTests.swift)
use deterministic timestamps and SQLite for concurrent writers, crossover
between timers and workouts, account isolation, versioned undo, failed
writes, cancellation, reopen, migration and Files round trips.
[Lifecycle tests](WorkoutKit/Tests/WorkoutKitTests/LifecycleTests.swift)
forget an account with a live run and check isolation after reopen. The five
standalone [simulator journeys](WorkoutGuyUITests/TrainingTests.swift)
cover a paused Tabata trial across relaunch, a failed save and retry,
edit, delete, undo, expiry on rerun, a labelled HIIT build with AMRAP,
cancelled edits, hidden rest after reducing repeats, whitespace in trial
names and stale submission recovery with an explicit copy.

Run the [synthetic comparison](scripts/standalone-timers.test.ts) from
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

[IntervalRun](WorkoutKit/Sources/WorkoutDomain/IntervalRun.swift) takes
timestamps in milliseconds and a validated timeline. It has no dependency
on SwiftUI or a workout. [WorkoutInterval](WorkoutKit/Sources/WorkoutStore/WorkoutInterval.swift)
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

[IntervalSetTests](WorkoutKit/Tests/WorkoutKitTests/IntervalSetTests.swift)
cover injected clocks, real SQLite reopen, mixed metrics, repeated one-offs,
changed rows, wrong space, rollback, retry, undo and history.
[TrainingTests](WorkoutGuyUITests/TrainingTests.swift) exercise Tabata
pause and resume, AMRAP counting across launch, note edits and failed
logging, a short foreground EMOM, and late wake, discard and delayed
acceptance under the offline launch guard. Verify lock,
audio, interruption, VoiceOver and large text on a physical phone.

From the repository root with web dependencies and Playwright Chromium installed, use a fresh
directory for the synthetic [comparison](scripts/interval-sets.test.ts).

```sh
export INTERVAL_REPLAY_DIR="$(mktemp -d)"
INTERVAL_STAGE=seed pnpm exec vitest run --dir ios ios/scripts/interval-sets.test.ts
swift test --package-path ios/WorkoutKit --filter Interval
pnpm exec vitest run --dir ios ios/scripts/interval-sets.test.ts
```

The seed uses web forms' defaults and repository writes. Swift separately
creates the mixed program, imports the web file into another database and
exports both after training. A [test harness](scripts/interval-runner.tsx)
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

[TimedSetTests](WorkoutKit/Tests/WorkoutKitTests/TimedSetTests.swift) inject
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

[SQLite tests](WorkoutKit/Tests/WorkoutKitTests/RepsOnlyTests.swift) cover
import, both directions of a synthetic metric change during a workout,
out-of-order selection, stale swaps and skips, undo, rest, failed writes,
reopen, retry, history and one-off give-back. The command checks both the
submitted fields and the metric observed by the workout screen. An exit
can still finish early or discard. Offline simulator tests
`testMixedRepsOnlyRetryUndoAndHistory`, `testRepsOnlyOneOffAndRepeat` and
`testRepsOnlySharedHistoryFillsRepsWithoutWeight` use the network guard
and synthetic stores.

To reproduce the [web comparison](scripts/reps-only.test.ts), run from the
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

## W1 offline workout

Create a program, add days, then add exercises to a day in the order
you want to train. Choose **Superset with next** between adjacent exercises.
**Set manual goal** opens with the effective weight, reps and propagation
choice for the selected set. Switching sets loads that set’s values. A weighted goal
requires positive reps when specified. Enter zero actual reps to record a
failed attempt at a weight. This counts as a logged set.
Each saved set advances to the next exercise. Scroll down for workout
order, suggested starting weights and next week's goals. Undo remains available
after relaunch. Finish is available once all sets for that day are logged.
For an unfinished day, see **Finish early** below.

The workout logger supports one level of undo for both metrics. The workout in progress carries a local undo sequence. The undo
row saves the logged set, its plan, and the before and after values of
plans changed by regeneration. Undo soft-deletes the log, restores those
plans and regenerates in one transaction. A failed save preserves the previous snapshot and entered values.
Retry uses the original plan ID. A late second submission for a completed set
cannot advance another set. After a successful log, the next Log set or
Finish workout button is disabled for half a second so a double tap cannot
submit a new plan in the same position. The input fields remain editable.

**Finishing after a long interruption.** Exactly seven active days is valid.
If the timer exceeds seven days, Finish workout asks how many whole minutes
were spent training (0–10,080). No duration is suggested or silently capped.
The proposed finish keeps the original start and the time Finish workout
was tapped. Save and finish validates the corrected active duration with
`WorkoutTimes` and records the edit time at confirmation. It never rewrites
the logs. Cancel or termination drops the proposal, leaving the workout in
progress and its undo intact. The next finish tap proposes a new end time.

If a clock change puts the finish before the start, the correction sheet
explains that confirming will set the start to the finish tap minus the
entered duration. The original set logs keep their timestamps.

Run `ios/scripts/verify.sh` for these synthetic tests on Gaius.

- `TrainingStoreTests.testSupersetRoundUndoFailureAndRetry` drives the v2
  `w1-superset-round-undo-retry` actions through SQLite. It checks ordering,
  goals, completion, after-set decisions, ID draws, the first-round checkpoint,
  rollback and the final space records and pending keys after finishing.
- `TrainingStoreTests.testRecommendationAndNextGoalsFromStoredSets` seeds
  `recommendations-next-goals` from its initial rows, logs both weeks and
  compares next goals and recommendations. It omits PR awards and program copies.
- `WorkoutStoreTests.testSessionWriteFailureRollsBackBumpAndUndoThenRetryOnce`
  uses a SQLite trigger on the final session write. The existing
  `testDiskFullRollsBackRoundAndRetryCommitsOnce` separately exercises SQLITE_FULL.
- `TrainingTests.testOfflineRoundRetryReopenAndUndo` creates a program through
  the UI with a fresh UUID-scoped database. Debug-only `-failFirstLog` throws
  inside the transaction after logging. The test retries, terminates, reopens,
  undoes, logs different actuals and reopens again. This injection does not
  fill the simulator disk. It also double-taps Log set with the undo row
  already visible, checks the button position, and repeats through the last set.
  It compares the offset from Undo across relaunch and scrolling, then
  checks absolute position within one point during repeated logging.
- `TrainingTests.testGoalPickerZeroRepsAndCorrectedFinish` edits a propagated
  goal, switches sets, records zero reps and reopens eight days later. It
  cancels a correction, confirms another and checks the next week on relaunch.
  The Debug clock override requires a UUID-scoped UI test database.
- `TrainingRecoveryTests.swift` covers the seven-day boundary, correction
  validation, timestamps and exactly-once finish, zero reps, undo after a
  rolled-back log, stale undo and matching record IDs in different spaces.

These store tests supplement the domain replay counts below. They use the same
fixture files. A physical device run with airplane mode enabled and Wi-Fi off
is still needed.

## W2 pause and rest recovery

Use **Pause workout** to freeze both clocks. Logging and skipping are
disabled until **Resume workout**. Finishing a fully logged day while
paused normally uses the pause instant as its end. If the clock moved
back before that instant, Finish workout asks for active minutes. For
example, after starting at 10:00 and pausing at 10:03, a finish tap at
10:02 proposes 10:02 as the end. Confirming three active minutes sets
the start to 09:59. Cancel keeps the paused workout. A retry of the
confirmation keeps the original finish tap. Logged sets retain their
timestamps. Rest counts as active time unless paused. **Dismiss rest**
clears only the countdown. Neither expiry nor the last set finishes a
workout.

Set rest to 0–3,600 seconds when adding an exercise (default 90).
Logging or skipping uses the pre-write day and the same after-set rules
as web. Adjacent superset members share the longest rest, once per round,
including uneven rounds. No rest starts mid-round, before a planned drop
outside a superset, after the last set of the day or for a zero-rest
exercise. The domain preserves rest on an edit. Editing logged sets is
outside this UI slice. Undo cancels the rest from the undone set.

The local session stores an optional rest label, sequence and absolute
deadline in milliseconds. W1 sessions lack this field and decode with
no rest. SQLite commits it with the log, regenerated plans and undo.
Pause uses the saved pause instant to freeze the remaining time. Resume
moves the deadline by the pause duration. The countdown rounds up to
whole seconds and clamps at zero.

When the foreground countdown reaches zero, or launch or activation
finds a passed deadline, the app saves a completion flag once in the
local session. There are no SQLite writes per tick. Older W2 JSON
without the flag still decodes. **Rest complete** survives a backward
clock change and relaunch until dismissal, undo or another set.
The store checks the owner, space, visit generation and running rest
(including its sequence and deadline) before accepting an expiry.
A pause cancels the pending request and freezes the clock at the tap.
It retains the rest identity and any matching delivery, including on a
cold launch. Paused wall time cannot cause expiry. A delivery captured
before or during the pause write can still complete that exact rest.
The app drains observations that arrived during a write after it commits.
Resume waits for outstanding delivery reads and checks again before
changing the deadline. It saves any observed expiry in the same transaction
as resume. On rollback the old deadline and delivery evidence survive for
retry. A stale response cannot affect another rest or owner.
A failed expiry write retains the observation in memory and suppresses
rescheduling. Retry, reactivation or the next workout action can commit
it even if the clock has moved back. The offline app still exposes only
the anonymous local space. Account switching belongs to #120.

**Enable rest alerts** requests local notification permission. A denial
leaves the visible timer available. A single generic, nonrepeating request
uses the rest sequence and deadline to detect an already pending alert.
On launch, foreground entry and committed changes the app reads permission
even during pause. Only a running rest can schedule an alert. A matching
notification still visible in Notification Center proves delivery even
if the clock now precedes the deadline. The app completes that rest
without scheduling it again. Pausing, undoing, dismissing, replacing or
finishing cancels the old request. The foreground cue is text.

Notification Center runs outside SQLite. Termination between commit and
scheduling or cancellation may leave a missed or stale alert. iOS does
not provide a complete delivery history. An alert already opened,
dismissed or removed may be absent from both pending and delivered lists.
If no expiry was saved and the clock was rewound before the next
observation, the app cannot distinguish that case from a request never
scheduled. Another alert is possible then. Termination before a failed
expiry write can be retried also loses the in-memory observation.

Run `ios/scripts/verify.sh` from the repository root. The tests use
synthetic records and the same v2 reference revision as W1.

- `TrainingStoreTests.testW2PauseRestAndFinishAcrossSpaces` seeds
  `w2-workout-timing-pause-resume`, reopens during rest and pause, checks
  repeated taps, space isolation and expiry, then compares the first
  finished workout row. Start at 10:00, pause at 10:03, resume at 10:05
  and finish at 10:10 gives 480,000 active milliseconds. This test
  explicitly skips open plans before finishing.
- `RestTests` covers drop sets, uneven supersets, skip, edit, no rest,
  expiry and request decisions for denied, pending, replaced and expired
  alerts. The W1 fixture also checks the persisted first-round deadline.
- `WorkoutStoreTests.testRestMutationRollbackRetryAndStaleCancel` aborts
  the SQLite session write during pause, resume, dismissal, skip and undo,
  then reopens and retries. `testW1SessionDecodesAndFinishesWhilePaused`
  checks older JSON and the paused finish timestamps.
  `testPausedRestBelongsToTheOriginalOwnerAndSpace` reopens the same
  space ID under a second owner before returning to the first.
- `TrainingTests.testPauseRestFailureBackgroundAndProcessRelaunch` uses
  the UUID-scoped Debug clock. It checks a simulated denial, injected
  pause failure and retry, Home and reactivation, process termination
  during rest and pause, expiry, dismissal, skip, undo and explicit finish.
  It rewinds the clock and reopens after expiry.
- `RestAlertTests` uses the app's coordinator with a controllable
  notification center. It suspends permission, pending and delivered
  reads, reorders responses around pause, undo and replacement, and checks
  request order, delivery, foreground expiry and late submission failures.
- `WorkoutStoreTests.testLegacyW2RestExpirySurvivesFailureRewindReopenAndReplacement`
  checks the old session layout, SQLite rollback, retry, the single
  version bump and isolation from a newer rest.
  `testStaleDeadlineAfterResumeIsIgnored` covers stale deadlines.
- The gated `RestAlertTests` use the production coordinator with SQLite.
  One holds delivery across pause and into a failed resume. Another
  delivers after the pause write captures its inputs. Both check retry,
  reopen and zero duplicate submissions. A paused launch without delivery
  waits through two minutes of simulated wall time and schedules only the
  original 30 seconds left. A separate test invalidates an old visit
  while its delivery response is suspended.
  `testRewoundPausedFinishCancelReopenFailedConfirmationAndRetry` checks
  exact times, log preservation and a single saved workout.
- `TrainingTests.testForegroundExpiryThenRelaunchWithEarlierClock`
  lets a three-second rest reach zero using the live simulator clock,
  then reopens with a fixed time before the log.
- `TrainingTests.testDeliveredRestAndRewoundPausedFinishAcrossRelaunch`
  injects a matching delivered notification before the deadline, then
  reopens without it. It cancels a corrected finish, reopens, fails the
  confirmation once, retries and checks the next week after relaunch.
  UI tests replace only the notification center, leaving simulator
  permissions unchanged.

On a physical iPhone with Wi-Fi off in airplane mode, still test locking
and unlocking during rest and pause. Repeat across termination, grant
and deny notifications, verify delivery once while locked and check
cancellation near the deadline. Simulator tests do not establish sound,
Focus behavior, actual lock-screen delivery or power-loss durability.

## W3 quick swaps, one-off workouts and discard

Choose **Swap for today** beside the next exercise. Enter a replacement name
and optionally a starting weight. The workout shows the planned name and
open count. Only open sets in this week move. Logged sets keep their
exercise, the replacement has its own logs, and recommendations still
use the planned exercise's history by name. **Give back** returns the
sets before the replacement has any logs, including skips. If its only
log is still undoable, **Undo last set** makes Give back available again.
Swapping an unlogged replacement renames it. Swapping after logging on
it creates another replacement with the same planned identity.

A quick swap keeps the planned exercise’s turn in each superset round.
For example, log A1 and B1, then swap A for X. The next sets are X1, B2,
X2 and B3. There is no rest after X1 or X2. B2 starts the group’s longest
rest and B3 ends the day without rest. The labels and rest names still
include every visible exercise, as in the web logger. The local workout
saves the next exercise from `afterSet` alongside rest and undo. Reopening
follows that choice. Undo restores the previous choice. When a destination
is absent or has no open sets, the logger uses the first open set in round
order. The display never renumbers stored plans or logs.

Superset buttons send both visible exercise IDs. The store rechecks the
day, week, adjacency and link state inside the write. It applies the web
`linkToNext` rule to `sortedExercisesFor` for that week. This deliberately
narrows the web database helper’s all-week list to match what the phone
shows. A fully swapped exercise or an earlier week’s replacement cannot
intercept the tap. A repeated one-off copies the visible group with a
fresh superset ID.

Use **Workout options** (ellipsis) to add an exercise just for today,
write a workout note for the next exercise or choose **Discard workout**.
**Keep workout** cancels. Confirming removes sets and notes created on
this day and week since the start, including skipped sets. An older note
keeps its latest text. Swaps unwind newest first and exercises added just
for this workout disappear. As on web, this cutoff uses creation times,
so a manual clock change can affect which records qualify. Discard saves
no finished workout.

**Start one-off workout** is available with or without an active program.
Start blank, add exercises, or start like a recent one-off. Copies use new
superset IDs and the heaviest completed non-warm-up weights. Discard removes
the entire day and its exercises from the hidden one-offs program. The
active program stays selected.

The store checks the owner, space, visit and local workout revision when
applying an edit or confirmation. Older sessions fall back to their undo
sequence if present. A structural edit retires the old undo and preserves
the rest deadline. Regeneration keeps the workout week editable while
moving the last open sets, even if removing them briefly makes the day
look complete. Discard clears undo and the workout in progress in the same
transaction as tombstones, regenerated goals and pending marks. Set plans
of removed exercises remain stored but hidden, as on web. The notification
coordinator retires rest alerts after a successful discard.

Run `ios/scripts/verify.sh` for these synthetic checks.

- `WorkoutEditTests.testSwapGiveBackDiscard` and `testOneOffDays` load
  the v2 initial rows and reopen SQLite for all 32 and 16 actions in
  `w3-quick-swap-give-back-discard` and `one-off-days`. They check ID
  draws, day views, logs, recent one-offs, calendar and the complete final
  rows and pending lists (76 and 25). The two expected refusals check
  rejection, not localized error wording. Store replays supplement the
  domain-only counts below. They exercise permanent swap, loose logs,
  selected sets and explicit early skips at the store layer.
- `SupersetSwapTests` checks both positions, chained swaps, uneven rounds,
  skips, rest labels and deadlines, navigation after a selected set, undo,
  reopen, wrong pairs, rollback, later weeks and copied one-offs.
  `TrainingTests.testQuickSwapKeepsSupersetRounds` checks the next set and
  rest through undo, relaunch and a later week’s unlink and relink.
  `TrainingTests.testLinkVisibleOneOffPairAndRepeat` swaps all remaining
  sets of the second exercise, links and unlinks its replacement, then
  trains the copied superset after relaunch.
- `WorkoutEditTests.testLastOpenSetsChainRollbackRetryCancellationAndStaleActions`
  covers a failed swap, retry, chained replacements, earlier logs and
  notes, recommendations, cancellation before commit and stale actions
  across workouts and spaces. `testUndoReplacementLogBeforeGivingBack`
  reopens before undo and checks the restored next plan.
- `RestAlertTests.testDiscardRetiresUndoAndRestOnlyAfterCommit` checks
  rollback, retry, pending deletion marks and notification cancellation.
- `TrainingTests.testSwapGiveBackRetryAndDiscard` enters the workout
  through SwiftUI, cancels and retries a swap, gives back, logs on a new
  replacement, finishes, then cancels and retries discard on a separate
  workout. `testDiscardOneOffAfterRelaunch` discards a paused one-off and
  checks the chooser after relaunch. Debug-only `-failFirstSwap` and
  `-failFirstDiscard` throw before commit in UUID-scoped test databases.

## Offline exercise library (#121)

The add-exercise and **Swap for today** forms suggest names from the web's
built-in catalog. It ships inside the app, so it works signed out in
airplane mode. A name is still any text. The library never renames an
exercise, changes how it is logged or saves anything by itself.

- **Add exercise.** Type part of a name, an alias such as "rdl" or several
  words in any order. Up to five suggestions appear under the field. Tapping
  one fills in its name. Once the text is a library name, the form shows
  what it works and its **Coaching cues**. **Use coaching cues** copies them
  into **Notes** when the notes are empty. It is not offered over notes you
  have written. Suggestions follow the selected metric, **Weight and reps**
  or **Reps only**.
- **Swap for today.** Before you type, up to five **Similar exercises** to
  the planned one appear, ranked as on web. Typing searches exercises logged
  the same way. Choosing one fills in the name. Add a starting weight if you
  want one, then **Save swap**. Any other name still works. As on web, a
  replacement starts without the planned exercise's notes.
- **Logging.** Notes written on the exercise appear below **Log set** and
  **Skip set**. Without notes, an exercise named after a library entry or
  one of its aliases shows that entry's **Coaching cues**, closed until you
  open them. They stay open for that exercise until the app closes. Opening
  them never moves **Log set**.

At accessibility text sizes the suggestions stack instead of scrolling
sideways. Each announces its name and what it works.

`WorkoutDomain` reads `Resources/exercise-library.json`: all built-in
exercises in catalog order with their aliases, related names, metric,
muscles, equipment and cues. If the file is missing or from another format
version, the library is empty and the forms take typed names as before.
`ExerciseLibrary` follows `searchLibrary`, `findInLibrary` and `similarTo`
in `src/domain/library.ts`, the name field in
`src/ui/components/LibraryPicker.tsx` and `cuesAsNotes` in
`src/domain/howto.ts`. The file's `curated` flag and alphabetical `rank`
stand in for the web's hand-written list and its final `localeCompare`.

`ExerciseGuide.find` resolves an exact built-in name or alias before
loading setup, steps and common mistakes from `Resources/exercise-guides.json`.
The picker and logger keep their own lightweight cues even if the guide
resource cannot be loaded. Only a resolved catalog name can be used to
construct a demo search URL. Lookup itself makes no network request.

### Refresh the bundled library

Nothing in the bundled file is typed by hand. After changing the catalog
or the how-tos, run this from the repository root and commit the changed outputs.

```sh
pnpm ios:library
```

It writes the bundled library, exercise guides and
`Tests/WorkoutDomainTests/LibraryCases/library-search.json`, the web's
answers to synthetic searches, exact names, swap suggestions and cues as
notes. `pnpm test` checks for outdated outputs, reconstructs the full
instructions and checks every animation key against the catalog. It also
applies the phone's rules to the bundled file for every name, alias and
related name in the catalog and compares them with the web functions.
`ExerciseLibraryTests` checks the Swift code against the committed cases.
`LibraryTests` covers picking, cancelling, custom names, existing notes,
swap suggestions and cues after an offline relaunch in the simulator.
`ios/scripts/verify.sh` runs both.

### Differences from web

- Only the built-in catalog. The shared library, suggestions waiting for
  review and "done before" names from your history are not on the phone.
- [Exercise guides](docs/guides.md) include offline instructions and
  [64 native demos](docs/demo-player.md). Tap Play to load a demo.
  The app updates media with the installed build. External searches
  require confirmation and an internet connection.
- A swap suggestion fills in the name instead of swapping in one tap, and
  the starting weight is typed, not taken from your last session.
- While logging, cues give way to the exercise's own notes. Web shows the
  notes and a closed how-to together.
- Cut at the 2000-unit notes limit, cues never end on half a character. No
  built-in how-to comes near that length.

## W4 finish early and history

In **Workout options**, choose **Finish early**. Check the open set count
and choose **Finish and skip** or **Keep training**. You can finish during
rest or a pause. A paused finish ends at the pause instant. Clock corrections
follow W2. Confirmation writes one skip per open plan in primary key order,
regenerates goals, saves the workout, retires undo and clears the workout
in progress together. A repeat with no workout draws no IDs. An old
confirmation cannot finish a new workout. Alerts retire only after commit.

Open **History** from the home screen. Use the month arrows and select a
marked day. The calendar counts workouts on their local end dates. Select a
workout to change its start, end or active minutes. Editing minutes alone
preserves seconds and the exact instant of a repeated hour. Moving either
endpoint uses both displayed local times to the minute and resets active
time to elapsed time unless you enter minutes yourself. A spring gap moves
forward and a repeated hour uses its first occurrence. The editor validates
the result again in the transaction.

The editor keeps the time zone in effect when you opened it. If the phone
changes zones while the sheet is open, both date pickers and conversions
between local times and instants keep using the opening zone until you
save or cancel. History groups the saved workouts in the new zone.
Reopening the editor uses that zone too.

**Delete workout** asks for confirmation and marks only that workout as
deleted. All logs stay, including skips. When the last workout for a
program, day and week is gone, completed work sets reappear on their own
local dates, counted once per plan. These entries have no time editor.
The phone uses confirmations for early finish and deletion. Web offers
undo after these actions. The phone's undo covers the last set during
training.

The following synthetic checks supplement the domain-only replay below.

- `WorkoutHistoryTests.testFinishTwiceMidnightEditDelete` runs all 15
  actions in `w4-finish-early-twice-midnight-edit-delete`. One logged set
  and five skips survive both finish calls, two edits, two validation
  failures, deletion and an edit refused after deletion.
- `testSpringGapAndFallFold` runs all 23 actions in
  `w4-clocks-dst-and-midnight`. The New York transitions measure 60 and
  90 elapsed minutes. Both replays seed the committed initial rows,
  reopen SQLite between actions, resolve references from actual results,
  and check ID draws, errors, projections, returned rows, persisted
  payloads and pending keys separately. The final snapshots have 55 and
  63 pending rows respectively. Dexie's returned dirty flag is checked
  against SQLite metadata and stays out of the stored JSON.
- `testDraftPreservesSecondsAndUsesLocalMinutesWhenMoved`,
  `testPausedFinishCancellationRetryAndStaleActions`,
  `testRewoundEarlyFinishWithRestExpiryDuringCorrection` and
  `testEditDeleteRollbackRetrySameClockAndIsolation` cover the form,
  pauses, rollback, cancellation, retries, stale taps and changes of
  owner, space and visit. `RestAlertTests.testEarlyFinishRetiresUndoAndRestOnlyAfterCommit`
  checks failed and committed finishes with an active alert.
- `HistoryTrainingTests.testFinishEarlyEditAndDeleteAcrossMidnight` uses a real
  SwiftUI workout, cancels and retries early finish, edits active minutes,
  cancels and retries deletion and checks the remaining set after relaunch.
  `testFinishEarlyThroughDaylightSavingChanges` checks both elapsed times
  after relaunch. Debug-only `WORKOUT_TEST_ZONE`, `-failFirstFinish` and
  `-failFirstHistory` require UUID-scoped test databases.
- `HistoryTrainingTests.testHistoryPickerKeepsOpeningZoneAcrossMidnight` opens the
  editor in New York, switches the surrounding SwiftUI environment to
  Los Angeles with the sheet open and uses the native **Ended** date
  picker to move October 31, 2026 at 00:15 back to October 30 at 00:15.
  From an October 30 start at 00:10, the duration drops from 24 hours
  and 5 minutes to 5 minutes. The test checks the calendar move from
  October 30 to 29 in Los Angeles and from October 31 to 30 after a
  New York relaunch. It verifies both stored instants after reopening.
  Debug-only `-testPickerZone` requires a UUID-scoped test database.
  Its button changes only the history environment and reports the
  surrounding zone, picker zone and calendar, bound end instant and
  stored endpoints. The simulator and host keep their system settings.
  The test launches the picker in US English for its accessibility labels.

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
built-in catalog changes. It is separate from the bundled
[exercise library](#offline-exercise-library-121), which `pnpm ios:library`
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
