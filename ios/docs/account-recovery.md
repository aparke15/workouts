# Account lifecycle, goal review and recovery

[Back to the iPhone guide](../README.md)

These sections record the scope and checks for each implementation step.
See [current coverage](../../docs/specs/iphone-personal-coverage.md) and
[the migration plan](../../docs/specs/iphone-plan.md) for follow-up work.

- [S4 sync lifecycle and account isolation (#120)](#s4-sync-lifecycle-and-account-isolation-120)
- [S4 restored goals (#109, #111, #120)](#s4-restored-goals-109-111-120)
- [S5 native account sessions (#120)](#s5-native-account-sessions-120)

## S4 sync lifecycle and account isolation (#120)

[SyncLifecycle](../WorkoutKit/Sources/WorkoutSync/SyncLifecycle.swift) is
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
space adopts anonymous rows ([auth-sync.md](auth-sync.md)).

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
  survive process termination. The space can then reopen offline (ADR 0013).
  Every sync revalidates membership before it moves a record, so the next
  connection repeats the removal.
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
  insufficient. Goals have had a time of their own since
  ([Goals set by hand](replication.md#goals-set-by-hand)). Anonymous programs
  cannot enter sync through `showSpaceForSync`.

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

[LifecycleTests](../WorkoutKit/Tests/WorkoutKitTests/LifecycleTests.swift)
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

File preview and first-load settlement take the goal someone chose last,
by [its own time](replication.md#goals-set-by-hand). A goal from before
goals had a time gives way to one with a time. Between two without, the
original clock decides, so a newer manual choice can still beat a later
generated timestamp. When an incoming log would survive the merge, its exercise
week also keeps the generated sibling goals it was trained against.
A newer local log deletion prevents that constraint. An untouched base
without incoming training still allows earned progression.

Before writing incoming rows, the writer checks the local week and live
logs, including archived history. A goal difference in a past or logged
week throws `GoalConflict`. The file stays unapplied or the staged load
stays editable with its cursor, arrivals, pending rows and markers intact.
The package accepts one side per exercise week. Where the two versions
differ, the picked goal becomes a new choice (`GoalMerge.pick`), dated
after both even when this iPhone's clock is behind. An incoming plan that
already has the later goal keeps its clocks. Neither choice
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

[RestoredGoalTests](../WorkoutKit/Tests/WorkoutKitTests/RestoredGoalTests.swift)
replays [all 12 web cases](../../fixtures/replication/restored-goals/README.md)
from empty SQLite files. Only inputs drive the 123 operations and 48 ID
draws. The server starts with incoming rows and their revision head,
advances its sequence on each attempted insert and retains winners through
retry and a fresh peer pull. The terminal pull is suspended while the
local edits run. The 41 observations compare ordered preview keys, all
recorded programs, exercises, plans and logs, dirty flags, pending count,
markers, staged envelopes, loading state and cursors. Retry and peer
checks use separate reads. Cases cover discovery, staged edits,
progression, explicit clear, swap and reswap, trained siblings, stale
previews, interruption, explicit reaffirmation after restart and a second
restore while signed in.

Additional tests exercise both choices for file and staged conflicts.
They retain the 45 and 50 logged actuals with either the 60 or 80
override, inject failure after regeneration, retry, compare a fresh peer,
and reject an old review, a competing log, a missing
day and lost plan permission. Other controls cover a legacy plan without
creation time, propagation, slot reuse, a newer log tombstone, a failed
baseline insert and migration rollback.

Discovery here is a test-only handoff into an empty synthetic account.
Quick swap uses a temporary native workout session. The test server
models owner writes, merges goals and rejects divergent equal-time payloads
outside the fixtures. It does not implement SQL hashing, authentication or a
hosted service. Two paths present the review screen: an anonymous Files
restore, below, and the first sync after signing in with a restored
backup. Restoring while signed in never asks. The goal chosen last stays
([signed-in files](phone-backups.md#signed-in-files-119)).

### Signed-in goal review

A staged `GoalConflict` reaches the app as `AccountSnapshot.goalReview`.
`AccountService.resolveGoals` returns the choices to the settlement
transaction above. Both paths share `GoalReviewForm`.
[auth-sync.md](auth-sync.md#what-the-app-does) has the behavior.

```sh
swift test --package-path ios/WorkoutKit --filter 'GoalReview|testRestoredGoal'
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/AccountSyncTests
```

### Keeping both copies

Choosing goals can't settle every first sync. The two programs or their
logged results may no longer match, or Sides may be set differently. The
owner can then keep both, as on the web
([ADR 0007](../../docs/adr/0007-a-blocked-first-load-keeps-both-copies.md)).
The review shows each copy's name, such as "Strength (device copy
2026-12-25)". **Keep both copies and sync** asks once more, and only
**Create copies and sync** goes ahead. Cancelling the question, or swiping
it away, changes nothing.

- **What moves.** This iPhone's version of each program in the review
  becomes a new program with its goals, sets, workouts and notes. The
  account's version takes the original's place. If a day or exercise moved
  from one program to another, both are copied.
- **All or nothing.** [KeepBothCopies.swift](../WorkoutKit/Sources/WorkoutStore/KeepBothCopies.swift)
  makes the copies and takes the account's records in one SQLite
  transaction. If that fails, the review is still there. If the connection
  drops afterwards, the next sync sends the rest and makes no second copy.
- **A workout in progress** carries on in the copy, with its rest timer,
  warm-up ticks and Undo
  ([DeviceWorkout.swift](../WorkoutKit/Sources/WorkoutStore/DeviceWorkout.swift)).
- **Current programs** stay as they are in the account. A copy isn't
  current until someone starts it.
- **Calendar and Progress** count training that's in both programs once.
- **The answer fits one review.** If a set is logged, the account changes or
  the date in a name moves on, a new review opens instead.
- **Who can.** Someone who may write every part of a program. A client in
  their trainer's space can't, and restoring a file never offers it.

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

[FileGoalReviewTests](../WorkoutKit/Tests/WorkoutKitTests/FileGoalReviewTests.swift)
uses the public anonymous file API. A deleted second result at 50
keeps the file’s older copy at 22 out of the comparison. A competing
version at 51 blocks both choices. The successful cases check the
original first log, second deletion and chosen plan after reopening.
A full swap before two same-named exercises checks positions directly
against the logger, with file order reversed and different choices.
Another keeps this iPhone's goals while its clock is behind the file's.
Other cases reject an old decision, a substituted preview and
mismatched units. The store suite also injects failure after
regeneration and retries the same resolution.

A staged mismatch test reopens SQLite after each blocked decision and
checks the pending rows, logged results, staged records and zero pushes.

The five goal journeys in [BackupTests](../WorkoutGuyUITests/BackupTests.swift)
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

[SessionCoordinator](../WorkoutKit/Sources/WorkoutSync/SessionCoordinator.swift)
is a package-only actor. The app reaches it only through the public
`AccountService` seam described in [docs/auth-sync.md](auth-sync.md),
which also covers the sign-in, onboarding and sync shell, the live gate
and the synthetic Debug provider. Release builds register the public
callback scheme but have no provider. `LiveSync.isEnabled` is false
and no production service or account is configured. The injected
[transport](../WorkoutKit/Sources/WorkoutSync/SessionTransport.swift) handles
synthetic identity checks and supplies the S4 adapter for a pinned binding.
Only the adapter sees the access credential. Neither files nor SQLite
contain credentials, codes, callback state or CAPTCHA values.

### Access and recovery

- A new coordinator invalidates the previous grant across connections.
  A managed account rejects raw commands, raw space switches, unbound
  replication and synthetic B3 grants. The coordinator authenticates the
  exact stored owner online and checks current S4 membership before the
  first grant for a space. After that, `openSaved` can reopen the same space
  on a restart without a request. It requires the matching Keychain session,
  a settled first load, the saved membership for this generation, and no
  recorded denial, sign-out, departure or removal. Its access token starts
  expired, so nothing is sent before a renewal and a new membership list.
  See [ADR 0013](../../docs/adr/0013-the-iphone-opens-a-signed-in-space-offline.md). An already verified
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
  still apply.
- Email uses the trimmed address and a 6–10 digit code. When configured,
  send and verify each take a fresh CAPTCHA response. Only digests of
  consumed responses stay in memory for that coordinator. The provider must
  enforce validity and single use. Each Google attempt has fresh state and
  an S256 PKCE challenge. Matching callbacks consume the attempt before
  exchange, even on cancellation. Restart discards unfinished attempts.
- Authorization loss invalidates the exact permit first. The coordinator
  tries both a durable SQLite denial and Keychain removal. Failure of
  either barrier leaves the other effective. If neither store can write,
  an in-memory denial cannot survive termination. A restart can then reopen
  the space offline, and the next renewal repeats the denial. A denial preserves unsent data for same-owner recovery.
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

[SessionVault](../WorkoutKit/Sources/WorkoutSync/SessionVault.swift) uses a
non-synchronizing, device-only Keychain password item available when
unlocked. Give each installation and service its own stable namespace.
Tests allocate random temporary namespaces. The unsigned Mac and simulator
hosts on Gaius returned `errSecMissingEntitlement` (−34018) for protected
Keychain access. The denial test checks that a failed write cannot fall
back to memory. A separate debug-only macOS test directs Security at an
isolated temporary file keychain, then deletes it. It checks replacement,
isolation, login, restart, credential rotation and sign-out. Only this test
uses the deprecated macOS file keychain creation and deletion APIs.

The [app-hosted local Supabase test](isolated-supabase.md#recorded-results)
passed on iOS 26.3.1 and 27.3 simulators. It used the ordinary iOS vault
and a fresh namespace in each disposable simulator. The account service
reopened the saved session, rotated the refresh token and removed it
after a lost sign-out reply.
Protected Keychain success on a signed physical device remains unverified.

```sh
swift test --package-path ios/WorkoutKit --filter 'testSession|testLifecycle|testRestoredGoal'
ios/scripts/verify.sh
nvm use
pnpm exec vitest run src/sync/sessionStorage.test.ts src/sync/runner.test.ts src/sync/account.test.ts src/sync/schema.test.ts
```

[SessionCoordinatorTests](../WorkoutKit/Tests/WorkoutKitTests/SessionCoordinatorTests.swift)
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

The web SQL tests run against disposable PGlite. The separate
[local Supabase check](isolated-supabase.md) exercises Auth with
captured mail, refresh rotation, remote sign-out, account recovery,
two-identity authorization and sharing revocation. Email codes, CAPTCHA
and Google sign-in worked in a manual check on 2026-12-30, with the old
Google return address. The new address, expired and
reused codes, revocation and convergence on a hosted service, and the
protected Keychain on a signed device remain open.
No live provider or cross-process coordination ships in this slice. The
account UI runs only against the Debug synthetic provider until the
evidence in [docs/auth-sync.md](auth-sync.md#the-live-gate) exists.
