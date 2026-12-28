# Manual goal conflict rehearsal for #109 and #111

A phone has a 60 lb manual goal for week four. Another phone sets it to
80 lb or clears it. The first phone trains offline and earns a change
from 45 to 50 lb in the generated goal. On web revision `39c0d4f` the
later timestamp on the generated row could put 60 lb back on every phone.

## Decision

- Keep earned progression and a manual choice independently for the same
  live set. A deletion, replacement or different creation time breaks
  that relationship.
- A manual set, clear or deliberate reaffirmation advances `overrideAt`.
  Clearing a later override through a future-weeks edit also advances it.
  A positive time without a value represents an explicit clear. Zero
  identifies a new automatic slot. Missing metadata stays unknown through
  importing, logging and regeneration.
- If two choices differ and either clock is unknown or the times tie,
  keep both for review. A newer whole-row timestamp cannot decide this.
  An open week asks for the manual value alone. The existing trained-week
  comparison protects generated history and logged results. In a trained
  week, deliberately choosing the older of two reliably dated values
  counts as a fresh manual edit. Simply opening a review never stamps it.
- If the structure, per-side settings or logs make a choice unsafe, the
  owner can [keep both versions](../../../ios/docs/account-recovery.md#keeping-both-copies)
  during a staged first sync. No manual decision is sent for a copied program.
- Require updated web and iPhone clients before activation. The test
  service also refuses an old writer returning after activation.

## Run the synthetic checks

Use Node 26 with locked pnpm dependencies installed. From the repo root,
run these on the desktop.

```sh
pnpm typecheck
pnpm exec vitest run src/sync/offline-goal.test.ts src/sync/restored-goals.test.ts src/sync/keep-both-copies.test.ts src/domain/deviceCopy.test.ts src/ui/components/GoalReview.test.ts
pnpm exec vitest run --config fixtures/replication/restored-goals/vitest.config.ts --mode check
pnpm replication:check
pnpm parity:check
pnpm e2e e2e/keep-both-copies.spec.ts e2e/local/goal-review.spec.ts e2e/restore.spec.ts
```

On the Mac, use the same checkout and an available Swift toolchain.

```sh
swift test --package-path ios/WorkoutKit --filter 'ManualGoal|GoalReview|RestoredGoal|DeviceCopyHistory'
WORKOUT_NATIVE_GOALS=1 pnpm exec vitest run src/sync/offline-goal.test.ts -t 'a real SQLite replica'
ios/scripts/verify.sh \
  -only-testing:WorkoutGuyUITests/AccountSyncTests/testBlockedRestoredGoalsExplainWhatToDoAndKeepTraining \
  -only-testing:WorkoutGuyUITests/AccountSyncTests/testBlockedRestoredGoalsKeepBothAndSyncAfterRelaunch \
  -only-testing:WorkoutGuyUITests/AccountSyncTests/testRestoredGoalsCancelRelaunchRefreshAndFinishSync
```

[The web tests](../offline-goal.test.ts) use fake IndexedDB and the repo's
schema in a fresh in-memory PGlite. Only these tests load
[protocol.sql](protocol.sql). It replaces the test write RPC inside that
database. It is outside the migrations directory. No service keys, real
account, hosted database or network connection beyond loopback are used.

[The paired run](native.ts) binds a temporary loopback port, compiles
[MixedGoalTests](../../../ios/WorkoutKit/Tests/WorkoutKitTests/MixedGoalTests.swift)
with an explicit test flag and compares the SQLite rows with a fresh web
replica across all nine space tables. It requires an actual Swift response
for each of ten cases. It covers known sets and clears, two disputed
weeks, both trained-week choices in legacy and dated backups, incompatible
programs and ordinary push and pull conflicts across a database reopen.

The simulator journeys above use the app's synthetic account. They check
the existing protocol's recovery UI, including the name of the saved copy
after relaunch. The version 2 tests exercise the store and transport.

## Expected outcomes

| Case | Result |
| --- | --- |
| An open week earns a 50 lb base while another phone changes a 60 lb goal to 80 lb | The base stays at 50 lb. The manual goal is 80 lb. |
| The other phone clears the manual goal | The earned 50 lb base applies. The next sync keeps the clear. |
| Two choices disagree and a clock is missing or tied | The user can choose either. An interrupted comparison leaves both choices available. |
| A week already contains logged sets | The review keeps all logged results and the chosen week's targets. A changed training record invalidates the review. |
| The program structure makes that choice unsafe | An authorized owner can save the phone's program separately. The account's original stays in its lineup. |
| A client on the prior protocol reconnects | The test service rejects its writes. The client still needs an upgrade path for unsent edits. |

## Failure behavior

The first pull keeps incoming rows staged. The existing transaction
rebuilds the review from the current owner, space, structure, training and
revisions. A changed review or rejected regeneration rolls back the load.
For choices with unknown or tied clocks, the device holds its previous
manual value until the service acknowledges the reviewed decision. If
delivery fails, ordinary sync can reproduce the comparison. A late reply
cannot replace a newer local edit or a plan flagged as refused.

The experimental RPC checks the complete submitted batch against the
reviewed server rows and revisions. A mismatch rejects the whole batch.
An unreviewed conflict rolls back the attempted batch and returns a typed
comparison to its caller. Workout rows are excluded from SQL error text.
An interrupted pull keeps the previous cursor. Oversized comparisons
are rejected before sending, with no partial submission.

## Focused verification on December 28, 2026

The draft starts at `3d23c93`. The desktop run on `3cdef3d` used Node
26.15.0 and the locked dependencies. TypeScript and 356 tests passed in 17 web
suites, including 57 isolated goal cases. The three Playwright specs
above passed seven journeys, including the second-browser check.
The restored-goal fixture check passed 22 cases. The replication and
parity checks passed eight and 22 respectively. Parity skipped its
write-only case in check mode. Neither production web bundle contained
the experimental RPC or manual clock.

On Gaius, the expanded checks passed 68 host tests and the same 71
simulator tests on iOS 26.3.1 and 27.3. With dated backups, `c642d8f` passed
33 targeted tests on both macOS and iOS 27.3, all ten mixed-client
cases and the unsigned Swift package Release build. The final paired
rerun at `00f95b4` passed all ten cases with the refusal check in
place. A synthetic control reproduced a stale goal decision after a
refusal. The current draft also rejects delayed downloads for refused
plans without moving the cursor.

The final sheet at `217442c` passed all eight selected account and
backup journeys on iOS 27.3 and both blocked-review journeys on iOS
26.3.1. These include Close, Check again, the Keep Both target size,
relaunch, stale decisions and retry.

The iPhone 14 sheet cleared the clipping and Dynamic Type findings in
both appearances at default and Accessibility 1 sizes. Seven contrast
findings remained across 12 captures. In supplemental dark-mode checks
the affected labels fit between the navigation bar and the footer
when fully visible. Their measured contrast ranged from 16.12:1 to
20.12:1. At the larger size, scrolling moved three warnings to different
text at the edges. The accessibility audit remains open. No visual
references were promoted.

## Scope and remaining work

The production web runner has no dependency on this directory. Swift
constructs the rule only in Debug tests. The live account initializer
always uses the old protocol. Neither platform enables the draft through
sign-in. The normal Keep Both flow uses the existing device-copy format.

Before any activation, cover all writers including assignments, templates,
imports, backup round trips and Undo. Provide a real minimum-version check
and update path for offline clients with queued edits. Complete the
ordinary-sync review UI and permission recovery on both platforms, decide
how to handle large reviews and skewed clocks, and verify interruption and
mixed-version recovery on an isolated service. Keep LiveSync disabled.
