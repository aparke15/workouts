# S4 restored goals on desktop web

At deee07c, logging during either space discovery or first pull could replace a newer manual goal on the server. A retry left the loss in place. This part of [S4](iphone-transfer-sync.md) remains gated for [#120](https://github.com/aparke15/workouts/issues/120) while the compatibility work for [#109](https://github.com/aparke15/workouts/issues/109) and [#111](https://github.com/aparke15/workouts/issues/111) is isolated.

## Compatibility decision and draft

Keep training available. Compare explicit manual choices independently of the generated target. When the choices differ and an older backup or client gives no reliable order, keep both values available for review. Tied edits with different choices also need review. Require updated clients before activating the new protocol. A timestamp on the whole plan is never evidence of an explicit choice.

On the existing protocol the iPhone can now [keep both programs](../../ios/docs/account-recovery.md#keeping-both-copies) when choosing individual goals would mix incompatible histories. Only the owner can confirm that operation during a staged first sync. It does not extend the permissions of a file restore.

The [isolated draft](../../src/sync/goal-draft/README.md) exercises a separate manual timestamp, explicit clears and version 2 review during both first load and ordinary sync. The browser and iPhone can reopen a comparison after cancellation, decline a stale choice and retry after a lost reply. A trainer's client can accept the current trainer goal locally or cancel. A mismatched protocol preserves unsent edits and prevents space reads and writes.

The tests use disposable PGlite and [local Supabase with Auth, PostgREST and PostgreSQL](../../ios/docs/isolated-supabase.md#manual-goal-conflicts). No deployed schema or hosted account participates. Keep live sync disabled pending writer coverage, rollout controls for published builds and recovery on an isolated hosted service.

## Web candidate after #144

Run `pnpm exec vitest run src/sync/restored-goals.test.ts` for all 25 cases. They also run in the default suite. The three losses below now retain the 80 lb choice over the recomputed 50 lb base. The five original controls still pass. Six more tests cover failed settlement followed by reopen, stale undo, propagated clears, explicitly choosing the same value again, undoing a clear, and a frozen goal conflict.

Six review cases cover a newer remote incarnation of the same slot, stale undo after settlement, an archived exercise with a surviving local log, training only on the server, a second offline restore after regeneration, and a manual edit between preview and confirmation. Both restore and sync check the local training state before applying any incoming rows. The staged merge accepts a newer creation time only for the same program, exercise, week and set number. The baseline must still match the local incarnation.

Four cases cover related sets in a trained week. At 553511c, logging set 2 at 45 lb on the server and progressing locally changed the trained week's base goals to 45, 50 and 50 lb through both sync and repeat restore. The candidate preserves all three 45 lb goals and the manual 80 lb override on set 1. The open second week still progresses to 50 lb. The tests also cover training without any override and conflicting local training that must keep both versions.

At bee12de, completing week 1 between preview and confirmation could change week 4 goals without adding those rows to the existing preview. Confirmation now recomputes the selection from the complete parsed section and account inside the write transaction. Changed record IDs or counts abort before any write. The sheet refreshes the preview and requires confirmation again. The timing test verifies that no incoming log was applied, then confirms the refreshed preview and checks all three goals and repeat restore.

Offline restore records the original slot, creation time, choice and timestamp in space-local IndexedDB settings. A manual edit or explicit clear retires that slot's baseline in the edit transaction. Reusing a deleted slot also retires it. The first staged merge compares the incoming decision against the original timestamp when only generated values changed. It takes the complete newer server row and recomputes open goals from merged logs. Baselines, staging and loading clear together on success. No protocol, SQL or backup fields change.

A conflicting manual choice for a frozen week aborts settlement before push and retains both records. The synthetic test explicitly reselects the local weight and retries. Since #176, the web [goal review screen](../../src/ui/components/GoalReview.tsx) lets users compare trained weeks and choose local or incoming goals during backup restore and first-load sync. The iPhone Files flow supports this review offline. On iPhone, first-load sync also [offers the review](../../ios/docs/auth-sync.md#what-the-app-does) after sign-in, tested on a synthetic server. Live recovery still needs integration under #120. See the [coverage checklist](iphone-personal-coverage.md#web-changes-through-91e7f4a). Local explicit edits continue to use existing record timestamp ordering. This candidate cannot infer intent for historical restores without a baseline, older builds, or arbitrary remote regeneration. Native convergence, product decisions below and live recovery remain gates.

## Reproduce the original failures at 05b062b

Use Node 26 and pnpm 10.29.2 from the repository root with locked dependencies installed.

```sh
pnpm typecheck
pnpm exec vitest run src/sync/half-pulled-edit.test.ts
pnpm exec vitest run --config scripts/replication/vitest.restored-goals.config.ts -t control
pnpm exec vitest run --config scripts/replication/vitest.restored-goals.config.ts --reporter verbose
```

Type checking, all 25 existing tests and all five controls passed. The last command deliberately exits nonzero on this revision. Three consecutive runs each failed only the three manual-goal assertions below. The baseline checks were opt-in. The current [regressions](../../src/sync/restored-goals.test.ts) run by default. No fixture generation is needed.

These are web module tests in Node with fake-indexeddb and the real SQL schema in disposable PGlite via TestServer (ADR 0001). Each case uses a fresh synthetic personal space and a four-week program with only the overhead press from TEST_TEMPLATE at deee07c. No network, browser UI, runner scheduling, real authentication, native client or hosted service is exercised. The peer pulls into a fresh LiftDB without additional regeneration so its rows show what the server actually returned.

## Event order

1. Start the web clock at 2025-01-01 UTC. Sync the program with a generated 45 lb goal. At +1 s choose 60 lb for five reps on week 4 set 1, this week only. Sync and take a phone snapshot. At +2 s choose 80 lb for five on the same ID and sync. Both choices have propagate=false. The no-prior case omits 60 and the progression control omits both choices.
2. Delete and reopen local storage. At +3 s restore the snapshot offline through restoreTarget, localLookup, previewRestore and applyRestore. The restored plan is dirty with its original timestamp, base 45 and no cursor. Restore alone leaves the manual choice intact.
3. At +4 s perform the case action. Discovery holds the mySpaces result inside lifecycle refresh before the shown space or loading marker exists. All other actions wait for the staged cursor to reach the source revision, before returning the terminating empty page. Pulls are capped at eight rows. Check the actual staged goal against the source and the visible goal against the backup. No push may precede marker removal.
4. Complete syncSpace with regeneration for changed programs, including first-load settlement at +5 s. Check staging, loading and pending writes are clear. Retry and compare the goal and cursor. Pull from scratch into the peer and compare the entire goal row and cursor. Check training rows locally and on the peer.

## Original outcomes at 05b062b

Cursors below are the committed staged revision and final revision in full-suite order. SQL revisions are shared across spaces, so filtering tests changes the absolute numbers. Every retry and peer ended at the same final revision as the restored client.

| Case | Cursor | Expected and observed |
| --- | --- | --- |
| Discovery | 16 to 34 | Expected base 50 with manual 80. Got base 50 with manual 60. |
| Staged pull | 50 to 68 | Expected base 50 with manual 80. Got base 50 with manual 60. |
| Staged without prior override | 84 to 102 | Expected base 50 with manual 80. Override disappeared and effective weight became 50. |
| Untouched | 118 to 118 | Server 80 survived over base 45 at +2 s. |
| Explicit local clear while staged | 148 to 161 | Clearing the visible 60 removed the override. Effective weight stayed 45 at +4 s. |
| Earned progression | 178 to 197 | All three week 2 goals rose from staged 45 to 50. Logging set 1 at 50 for nine froze the week. All three stayed 50. |
| New quick swap | 213 to 234 | Three 35 lb sets were available immediately. All three logs survived and the original slots stayed deleted. Week 4 retained 80. |
| Swap again on the same IDs | 254 to 275 | The snapshot and server had three 25 lb replacement goals. Swapping again produced 35 on those IDs. All three stayed 35 with their logs and week 4 retained 80. |

The three failures and progression control log all three week 1 sets at 45 for twelve. That earns a 5 lb bump. Regeneration updates the base beneath the week 4 override and stamps the entire row at +4 s. The dirty row now beats the +2 s server row under ADR 0006. All three logs survive each failure. Both swap cases log all replacement sets at 35 for ten and advance to week 2 before merge. A blanket preference for server plans risks losing the earned bump and the second swap's goals because settlement preserves frozen weeks. Deferring all regeneration would also leave the first swap without sets to log.

## Historical proposal and rollout questions

- Track the last explicit choice per slot independently of generated values, including an explicit clear. Preserve that history through backup, restore and regeneration. A generated timestamp alone conveys no manual intent. In these ordered examples 80 supersedes 60 or absence, and a subsequent deliberate clear wins under the proposed rule.
- Keep structural regeneration and logging available together (ADR 0002). Merge structure, logs, deletions and manual decisions before recomputing open goals. Preserve the goals actually trained against in frozen weeks, including replacement slots. Settle and clear loading atomically before uploading (ADR 0006). Cover discovery from the start of restore, since a loading marker can arrive too late.
- Where intent cannot be determined, retain both versions for resolution and prevent destructive upload. Keep the affected flow gated until web and iPhone agree on these cases, retry and recovery.

The draft keeps generated data and manual edits separate, treats an explicit clear as an edit and holds unknown or tied choices for review. Rollout still requires a policy for clock skew and offline clients returning with unsent edits. ADR 0009 keeps the existing protocol and v1 files for initial rollout. Verify compatible writers, backup round trips, mixed versions and recovery before adopting a new protocol.
