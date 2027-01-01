# Phone backups and program files

[Back to the iPhone guide](../README.md)

These sections record the scope and checks for each implementation step.
See [current coverage](../../docs/specs/iphone-personal-coverage.md) and
[the migration plan](../../docs/specs/iphone-plan.md) for follow-up work.

- [Signed-in files (#119)](#signed-in-files-119)
- [B1 and B2 offline phone backups (#119)](#b1-and-b2-offline-phone-backups-119)
- [B3 role-aware restore in WorkoutKit (#119)](#b3-role-aware-restore-in-workoutkit-119)
- [B4 offline program files (#119)](#b4-offline-program-files-119)

## Signed-in files (#119)

These follow web (`src/sync/backup.ts`, `src/domain/backup.ts`,
`src/ui/components/Backup.tsx`, `src/db/io.ts`).

- **Backup.** `AccountService.backup` reads every space the account can see
  and the account records, a page at a time with the GET that sync uses.
  Unsent and refused changes on the phone go on top. The phone is read before
  the first request and again after each server read, so an edit that syncs
  meanwhile is in the file. In a trainer's space the file holds only the
  client's own training.
- **Removed from the space on screen.** When the server no longer lists it as
  the backup starts, its section comes from the phone, as on web. The next
  sync takes the space off the phone.
- **No connection.** The app says so, names the one space the phone has, and
  asks before saving that. The same happens when the server fails.
- **Stopped halfway.** Switching spaces, signing out, losing a space or
  tapping **Stop** makes no file. Nothing is written until the file is
  complete and reads back.
- **Program files, sheets and CSV** use the space on screen. Trainers and
  people training alone can import. A client can export, and their trainer
  adds programs.
- **Restore** offers the file's spaces with web's rules: a trainer's own
  programs only go into their own space, and a client's section only into the
  same trainer's space, where only what a client may write is restored.
- **Goals after a restore.** A set keeps the goal chosen last, whether that
  was here, in the file or on another device
  ([Goals set by hand](replication.md#goals-set-by-hand)). So nobody is asked,
  also when a second, newer backup is restored. **Review goals** is only for
  a phone that isn't signed in.
- A workout in progress blocks backups and restore, as it does signed out.
  Web allows a backup during a workout.

`BackupExportButton` is the one way to start a backup from any screen. It
shows progress, handles no connection and saves the file. `onSaved` runs
after the file is saved.

### Checking a signed-in restore

- `testRestoredGoalManifest` replays the recorded web case
  [second restore signed in](../../fixtures/replication/restored-goals/v1/second-restore-signed-in.json):
  two backups restored into one account, the second with a later goal and
  one more logged set. Every record, note and cursor has to match web.
- [GoalTimeTests](../WorkoutKit/Tests/WorkoutKitTests/GoalTimeTests.swift)
  restores while another phone has chosen a goal, before and after the file's,
  on a database with goal times and on one without. Its random order of
  events includes backups and restores.
- The UI test `testRestoreGoesIntoTheAccount` restores a file, syncs and
  looks for the program.

`-syntheticBackupOffline` drops the synthetic server when a backup starts.

### Web to iPhone to web

Web makes a signed-in backup of two spaces. The iPhone restores each space
twice into an empty account and backs up again, web does the same, and the
whole trip repeats into accounts that already hold the data. Each side
deletes a set in between. Both check that no record is duplicated, that only
the changed records differ and that deleted sets stay deleted.

```sh
export SIGNED_IN_REPLAY_DIR=$(mktemp -d)
web() { pnpm exec vitest run --dir ios ios/scripts/signed-in-files.test.ts; }
phone() { swift test --package-path ios/WorkoutKit --filter SignedInRoundTripTests; }
web && phone && web && phone && web
```

## B1 and B2 offline phone backups (#119)

This section covers the signed-out phone. The picker takes any
`liftlog-backup` v1 file, from this app or web, made signed in or out. With
more than one space in the file, choose which to restore. It rejects program
files.

### Using Files

Finish or discard a running workout and wait for loading to finish. In
**Account**, open **Backups** and check the pending and refused counts. Sync
is off. The file contains personal data. Choose **Export to Files** and
save the dated JSON somewhere private under **On My iPhone** for offline
use. Keep the original installation until you verify your copy.

**The reminder.** The Workout tab shows **Back up your training** when nothing
has left this phone for 30 days, by web's `backupNudge` rule. **Later** hides it
for a week, and it never shows during a workout. A saved backup file counts, also
one with only what's on the phone. Opening or cancelling the export, a program
file and a CSV don't. A finished sync counts while its account is signed in. The
30 days start at the oldest program, weigh-in or timer on the phone.

The times are in the phone's database (`backup_times`), outside the synced records
and the backup itself. As on web, the last saved file and **Later** belong to the
phone and stay through a sign-out. The last sync goes with its account.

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
exercise and week. Nothing is preselected. The goal you keep counts as
chosen now. Later open weeks can change. The goal choice preserves
logged actuals. For two different logs on a set the workout displays
the newer result.

**Confirm choices and restore** commits the choices together with the
other changes from the preview. **Cancel** leaves the original records
intact. An unsafe comparison explains why the file is blocked and
offers no choice or confirmation. Keep both copies and check the source
records. A changed preview clears every goal selection and requires
ownership confirmation again.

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
   [restored goal rules](account-recovery.md#s4-restored-goals-109-111-120).
   A set plan keeps the goal set by hand last, whichever row is newer
   ([Goals set by hand](replication.md#goals-set-by-hand)). One transaction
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

Use the [v2 manifest](../../fixtures/parity/v2/manifest.json) and web reference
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
implemented. Keep the signed-in paths closed until the sync coordinator can
supply current membership, serialize revocations and verify server winners. Program
imports remain separate (B4).

### Reviewing and confirming a section

1. The trusted coordinator installs an account and current membership with
   `installRestoreSession`. Each installation invalidates older reviews.
   Space switches and revocation clear the session. Reopening starts with
   no authority. In these tests `awaitingFirstSpace` uses the account's own
   `local` namespace before a first space is shown. It cannot target an
   existing remote space or anonymous rows. Sign-in moves those records
   ([auth-sync.md](auth-sync.md)), not a restore.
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

Choose **Import from Files** for a JSON program or an [Excel workbook](files-settings.md).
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
- A trainer importing into a client's space leaves the file's workout notes
  and their replies out, on both platforms, and is told so. The server
  refuses a trainer's workout note there.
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
  Signed-in transfer remains disabled.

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
