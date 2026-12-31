# Record replication and first load

[Back to the iPhone guide](../README.md)

These sections record the scope and checks for each implementation step.
See [current coverage](../../docs/specs/iphone-personal-coverage.md) and
[the migration plan](../../docs/specs/iphone-plan.md) for follow-up work.

- [S1 and S2 record replication (#120)](#s1-and-s2-record-replication-120)
- [S3 first-load recovery (#120)](#s3-first-load-recovery-120)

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

The [manifest](../../fixtures/replication/v1-manifest.json) pins the web
source and exact case lengths. The test target links the existing
[fixture directory](../../fixtures/replication/README.md) as a resource.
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
- Set plans aren't taken whole: see [Goals set by hand](#goals-set-by-hand).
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

### Goals set by hand

Working goals out again makes a plan row newer without anyone choosing a
goal, so the later row used to undo a goal set on another phone (#109, #111).
A goal set or cleared by hand now has a time of its own, `overrideAt`.
`GoalMerge` in WorkoutDomain takes the goal from whoever chose last and
everything else from the newer row, as the web app and the database do
([ADR 0012](../../docs/adr/0012-a-goal-set-by-hand-keeps-its-own-time.md)).

- Only a person's choice sets the time: setting or clearing a goal, clearing
  later ones through **future weeks**, and picking a side in a goal review.
  It's always later than the time of the goal it replaces, even on a slow
  clock. Undo on iPhone doesn't cover goal edits.
- Pulls, first loads, push answers, restores and combined backups all merge.
  A merged row is dated after both versions and marked pending, so it goes
  up. A refused plan is left to the whole-row rule: merged, it would only be
  refused again.
- A pulled plan with a different goal queues its program, since the weeks
  after it follow that goal.
- A database from before goal times keeps the newer row whole. When its
  answer drops a later goal of ours, the goal is put back and goes up again.
- There's nothing to migrate. Plans are stored as JSON, and one without a
  time counts as never chosen since goals got one.

[GoalTimeTests](../WorkoutKit/Tests/WorkoutKitTests/GoalTimeTests.swift) runs
the [shared cases](../../fixtures/replication/goal-merge.json), then two and
three phones syncing in different orders with clocks that are off, against a
model of the database both with and without goal times. For a longer run set
`GOAL_SEEDS`.

```sh
swift test --package-path ios/WorkoutKit --filter 'Goal'
GOAL_SEEDS=200 swift test --package-path ios/WorkoutKit --filter testGoalTimesKeepEveryLastChoice
```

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
  preview and confirmation, and every backup, import and export.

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
an observed manual goal without a time of its own. Staging an override
queues its program as soon as that page commits. An explicit goal edit
goes by its own time. Unrelated programs continue normally.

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

[FirstLoadTests](../WorkoutKit/Tests/WorkoutKitTests/FirstLoadTests.swift)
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

[SpaceRecoveryTests](../WorkoutKit/Tests/WorkoutKitTests/SpaceRecoveryTests.swift)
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

[ReturnedPlanTests](../WorkoutKit/Tests/WorkoutKitTests/ReturnedPlanTests.swift)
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
  Signed-in restore stays disabled. The synthetic restored-goal comparisons
  below also cover regeneration.
