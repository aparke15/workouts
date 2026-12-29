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
- Require both client versions before the test service activates. Every
  space read and write checks the active contract. An old client returning
  after activation cannot replace a local edit by downloading the server
  version or upload an unreviewed decision.

## Reviewing a goal during regular sync

An upload or download can pause on one manual goal even after the initial
sync finished. [The browser](ordinary.ts) and [iPhone](../../../ios/docs/account-recovery.md#ordinary-sync-in-the-isolated-goal-draft)
show both versions in Account. The comparison starts with no choice.
Closing it or restarting keeps both values. Only the owner can publish a
new decision. A client can accept their trainer's goal locally or cancel.
Choosing one set never chooses the next disputed set.

The comparison is bound to the signed-in account, space, local record
and the server's goal, program, day and exercise revisions. Rechecking a
stale choice shows the current values. A different exercise or unit blocks
unsafe choices. **Keep both copies** belongs to the staged first load.
An ordinary conflict never makes a duplicate program.

The browser can also [set aside an unsent goal](account.ts) when another
user signs in after session expiry. The original owner can review it on
return to the same space. A missing or changed exercise context leaves
both values stored and blocks the decision. The iPhone already keeps a
different user out of a space with unresolved account data.

## Run the synthetic checks

Use Node 26 with locked pnpm dependencies installed. From the repo root,
run these on the desktop.

```sh
pnpm typecheck
pnpm exec vitest run src/sync/offline-goal.test.ts src/sync/restored-goals.test.ts src/sync/keep-both-copies.test.ts src/domain/deviceCopy.test.ts src/ui/components/GoalReview.test.ts
pnpm exec vitest run --config fixtures/replication/restored-goals/vitest.config.ts --mode check
pnpm replication:check
pnpm parity:check
node scripts/ios-supabase/goal-browser.ts
pnpm e2e e2e/keep-both-copies.spec.ts e2e/local/goal-review.spec.ts e2e/restore.spec.ts
pnpm e2e:tabs
```

On the Mac, use the same checkout and an available Swift toolchain.

```sh
swift test --package-path ios/WorkoutKit --filter 'ManualGoal|GoalReview|RestoredGoal|DeviceCopyHistory'
WORKOUT_NATIVE_GOALS=1 pnpm exec vitest run src/sync/offline-goal.test.ts -t 'a real SQLite replica'
ios/scripts/verify.sh \
  -only-testing:WorkoutGuyUITests/AccountSyncTests/testSyncStatusOpensOrdinaryReviewAtLargeTextSize \
  -only-testing:WorkoutGuyUITests/AccountSyncTests/testOrdinaryGoalReviewDuringSyncAfterUpdateAndRelaunch \
  -only-testing:WorkoutGuyUITests/AccountSyncTests/testBlockedRestoredGoalsExplainWhatToDoAndKeepTraining \
  -only-testing:WorkoutGuyUITests/AccountSyncTests/testBlockedRestoredGoalsKeepBothAndSyncAfterRelaunch \
  -only-testing:WorkoutGuyUITests/AccountSyncTests/testRestoredGoalsCancelRelaunchRefreshAndFinishSync
```

[The web tests](../offline-goal.test.ts) use fake IndexedDB and the repo's
schema in a fresh in-memory PGlite. The Chromium run uses real IndexedDB
and a local PGlite service. [The installer](install.ts) adds
[protocol.sql](protocol.sql) only to these disposable databases or a
[fresh native Supabase stack](../../../ios/docs/isolated-supabase.md#manual-goal-conflicts)
with `--goals`. The file lives outside the migrations directory. Tests
use synthetic accounts and loopback services.

[The paired run](native.ts) binds a temporary loopback port, compiles
[MixedGoalTests](../../../ios/WorkoutKit/Tests/WorkoutKitTests/MixedGoalTests.swift)
with an explicit test flag and compares the SQLite rows with a fresh web
replica across all nine space tables. It requires an actual Swift response
for each of ten cases. It covers known sets and clears, two disputed
weeks, both trained-week choices in legacy and dated backups, incompatible
programs and ordinary push and pull conflicts across a database reopen.

The simulator journeys use the app's synthetic account. They cover the
existing recovery UI, the name of the saved copy after relaunch, a paused
upgrade and a stale ordinary review. At Accessibility 1 the test opens
Account through the sync shortcut, checks both weights, chooses one and
cancels. The separate Supabase run exercises the real Auth and PostgREST
protocols and the simulator's Keychain.

## Expected outcomes

| Case | Result |
| --- | --- |
| An open week earns a 50 lb base while another phone changes a 60 lb goal to 80 lb | The base stays at 50 lb. The manual goal is 80 lb. |
| The other phone clears the manual goal | The earned 50 lb base applies. The next sync keeps the clear. |
| Two choices disagree and a clock is missing or tied | The user can choose either. An interrupted comparison leaves both choices available. |
| A week already contains logged sets | The review keeps all logged results and the chosen week's targets. A changed training record invalidates the review. |
| The program structure makes that choice unsafe on first load | An owner can save the phone's program separately. The first tap opens a prompt. Only a second confirmation sends the copy. The account's original stays in its lineup. |
| A client on the prior protocol reconnects | Space reads and writes stop. Updating the client retains its pending goal, logged training and download position. |
| Another account signs in with a disputed browser edit waiting | The other account sees none of it. The original owner gets the comparison back in the original space. |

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
A failed page keeps the last committed cursor. When an earlier page
committed before interruption, the browser finishes recalculation and
migration of an old active-program setting on resume. Oversized
comparisons are rejected before sending, with no partial submission.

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

The sheet at `217442c` passed all eight selected account and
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

### Ordinary sync and upgrade checks

The focused Gaius run at `d765f71` passed 126 distinct Swift host
tests, ten paired browser and Swift cases, and five checks on each of
iOS 26.3.1 and 27.3. The unsigned Release app and Swift package built.
At `994d049`, two fresh macOS runs and one run per simulator version
passed against [local Supabase](../../../ios/docs/isolated-supabase.md#manual-goal-conflicts).
The unversioned macOS scenario also passed.

The rerun at `ee04664` added account switching to all four isolated
Supabase runs. The same 126 host tests, ten mixed cases and five
checks per simulator passed. The unsigned package and app Release
builds passed. The synthetic launch switches were absent from the
app binary. Across 24 diagnostic captures, the iPhone audit flagged
the sync shortcut and status row, contrast on Cancel and the disabled
confirmation button, and text scaling in ordinary review. The earlier
seven blocked-screen findings did not recur with the four affected
labels fully visible. The audit itself moved the scroll position in
two large-text cases.

Two further browser regressions reproduced on the draft. A held edit
could wait indefinitely after a switch to a different account and back.
A committed download followed by an interruption could also leave
recalculation unfinished. The returning owner now gets a comparison
when the saved exercise context still matches. An interrupted pull
remembers its unfinished work across closing and reopening IndexedDB.

The desktop run at `ee04664` passed all 79 goal tests, including the
old active-program migration with and without interruption. Across all
109 Vitest suites 2,873 tests passed and 33 were skipped. Playwright
passed 113 journeys excluding the 3D sweep and 13 separate two-tab
checks. Type checking, the web build and five Python driver tests
passed. Neither web bundle contained the experimental RPC names or
`overrideAt`.

The web-only label follow-up at `87e22dd` keeps the original units and
per-side setting visible for a disputed edit saved before switching
accounts. If that information was never recorded, it stays unknown.
The focused rerun passed 478 tests across 28 suites, with the parity
writer skipped in check mode. Chromium passed the account-switch,
review, cancellation, reload and copy scenario again. The expanded
rehearsal at `1040da0` passed twice. It also confirmed that a peer
edit while the browser sheet is open replaces the stale comparison,
clears both radio buttons and leaves the server revision unchanged.

### Review controls and copy confirmation

At `e81803e`, 11 selected iOS 27.3 journeys passed. At `d33e3cd` the
five affected iOS 27.3 journeys and four on iOS 26.3.1 passed again,
including an accessible Cancel button with a 44-point target. The
unsigned app built. The ordinary review had no findings on fully
visible controls in either appearance at default size or Accessibility
1. Six contrast reports remained at scroll boundaries across 14
captures. The hit-area and Dynamic Type findings cleared.

A normal swipe on Keep Both scrolled the sheet. A simulated long
press and drag could activate the action. At `04db255`, web and iPhone
ask for confirmation before sync creates a copy. The desktop rehearsal
failed on the prior behavior and passed twice after the change. Three
Keep Both journeys and six restore and goal-review journeys passed in
Playwright. Type checking, 198 focused tests, 22 restored-goal fixture
checks, eight replication checks and 22 parity checks passed. The parity
writer was skipped in check mode.

At `04db255` six iOS 27.3 and three iOS 26.3.1 journeys passed.
Both long drags stopped at the confirmation. Cancel preserved the
proposed name. Explicit approval synced one copy, still visible after
relaunch. The unsigned Release app built. Three fresh Supabase runs
verified cancellation and approval on the browser side. The iPhone
system alert showed all text and buttons but generated four Dynamic
Type findings in each of the four audit conditions.

The [iPhone confirmation](../../../ios/WorkoutGuy/GoalReviewForm.swift)
at `7bc8a1e` uses a themed sheet that expands with Dynamic Type. All
four iPhone 14 confirmation audits then passed without filters. A short
swipe on the question could leave the sheet open. The test at `6f3b556`
drags from the title to the bottom of the screen. Both iOS 27.3 and
26.3.1 dismissed it without approving a copy. The test also checks
Cancel, the original copy name, explicit approval and relaunch.
The unsigned Release app built. The only changes since the three
Supabase runs above affect iPhone presentation and its UI test.

Four focused iOS 27.3 journeys passed and the updated Keep Both
journey passed on iOS 26.3.1. Both Accessibility 1 drag attempts
in the light and dark themes left the decision pending. Only explicit
confirmation created a copy. Exactly one matching name appeared after
relaunch. The pinned iPhone 14 captures were stable. On the additional
SE simulator the interaction and unfiltered audit passed, but two
checks for identical screenshots across foreground visits failed.
Across four 750 × 1334 captures, 69,956 pixel positions changed,
including pixels inside the title, explanation and both buttons.
The wording, line breaks and button positions matched. The captures
showed no clipping. The cause is unconfirmed. No new visual references
were saved.

## Scope and remaining work

The normal web build uses [the existing service](../spaceProtocol.ts).
Only the isolated Chromium bundle substitutes the [draft adapter](browser.ts)
and it requires a matching loopback origin. Swift constructs the rule only
in Debug tests. The live account initializer always uses the old protocol.
Neither platform enables the draft through sign-in. The normal Keep Both
flow uses the existing device-copy format.

The test clients opt into the clock explicitly. Before activation, check
each path in both shipping builds with a second client still offline.

| Write path | What to check on reconnect |
| --- | --- |
| [Web editor](../../ui/screens/ExerciseDetail.tsx), [Undo](../../db/undo.ts) and [iPhone editor](../../../ios/WorkoutGuy/ProgramEditor.swift) | A manual change, clear or undo gets a fresh decision time. Regeneration alone never changes it. Test both scopes, including future weeks. |
| [Program copies](../../domain/programCopy.ts), [iPhone drafts](../../../ios/WorkoutKit/Sources/WorkoutStore/ProgramDrafts.swift) and [trainer assignments](../../../ios/WorkoutKit/Sources/WorkoutDomain/Coaching/ProgramAssignment.swift) | Check copies with and without weights. A copy has its own slots. Changes to it must not change the original or bring back cleared goals. |
| [Web import](../../db/io.ts), [iPhone import](../../../ios/WorkoutKit/Sources/WorkoutStore/ProgramFiles.swift), [web backup](../backup.ts) and [iPhone backup](../../../ios/WorkoutKit/Sources/WorkoutStore/PhoneBackup.swift) | Round-trip explicit clears and dated choices. Missing legacy dates stay unknown. An ambiguous disagreement still opens review. |

The draft uses version declarations from the checkout. A rollout still needs
published client builds, an upgrade path for installed offline clients
and a deliberate switch for the service. Decide how to handle oversized
reviews, skewed clocks and saved edits with missing exercise context.
Resolve the remaining accessibility diagnostics and check the signed
phone. Keep LiveSync disabled.
