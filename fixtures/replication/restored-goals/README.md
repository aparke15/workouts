# Restored goals - web evidence v1

These 12 synthetic cases cover #120 S4 (#109 and #111). The [manifest](v1-manifest.json) pins the planning base, operation and observation order, and coverage counts. File names replace spaces in the case name with hyphens and add `.json` under [v1](v1/). Require every case and reject missing, duplicate or unexpected files, steps, draws and observations.

Run from the repository root with dependencies installed.

```sh
pnpm exec vitest run --config fixtures/replication/restored-goals/vitest.config.ts --mode check
pnpm exec vitest run --config fixtures/replication/restored-goals/vitest.config.ts --mode write
```

Both commands run the [v1 recording driver](capture.ts) for the selected [web cases](../../../src/sync/restored-goals.test.ts) twice, with fresh LiftDB stores, synthetic accounts and spaces, and the real schema in disposable PGlite. Both compare bytes between runs and read every file back. Write checks the tracked app and schema against `source`, excluding the original web test. Review the source pin and manifest before intentional updates. Ordinary `pnpm test` retains the full web suite without recording.

The [recorder](record.ts) observes real calls and store reads. It fixes SQL time and restarts the revision sequence per isolated case. Web UUID draws use a deterministic sequence. Only the random personal space ID is replaced, consistently throughout each file. Setup draws are already reflected in the input rows. The SQL user identity stays private to the harness. No network, credentials or hosted data are needed.

## Replay

Use only `inputs` to drive the client. Start with empty local storage and sync off. Times are integer epoch milliseconds. Set the client clock to each operation's `at` and consume its `ids` in order. Follow `args` positionally. Preserve missing fields, arrays, tombstones and revision gaps. Ignore JSON object key order.

1. `restore(i)` previews and applies section zero and account data from phone backup `i` as the owner. The initial restore has no sync cursor. A repeated restore of backup 1 must write zero rows. After `signIn` the section goes into the space on screen.
2. `discover` starts personal space discovery. Hold the response until `finishDiscovery` returns the personal space described by the first backup. Its ID draw is the local space generation. Run any intervening edits before exposing the space or marking it loading.
3. `stage(pageSize)` loads the ordered `incoming` SQL rows from revision zero into staging, through the last revision. These are actual nonempty pull replies flattened in revision order, checked against stored staging. Hold the final empty reply until `settle`. Keep the restored rows editable during this interval.
4. `logSet(planId, actuals)` defaults to done. `quickSwap(exerciseId, week, name, startWeight)`, `clearGoalOverride(planId)` and `setGoalOverride(planId, values, scope)` use normal local operations, including regeneration. A repeated swap can reuse the existing exercise ID.
5. `settle` completes first load with regeneration and normal sync. For a conflict require a restored goal conflict and compare the held state. `reopen` closes and reopens the same store. The next settle resumes after the explicit local choice. `retry` syncs again without edits. `freshPeer` pulls the resulting server winners into an empty store without local regeneration. To check these outcomes independently use an isolated server seeded with the incoming rows and revision head, then retain its writes through retry and peer pull. The files supply incoming rows, not an HTTP or push-response script.
6. File-only cases use `preview(1)` to retain a second backup preview. Compare its ordered put keys with `preview` or `repreview`. `applyPreview` uses the retained preview. The first attempt must reject with a changed preview and leave the state shown in `previewChanged`. Only the trained-siblings case applies a refreshed preview and repeats the restore.
7. `signIn` opens the space of the first backup in an account that has no training yet, and syncs. Its ID draw is the local space generation. Both backups are then restored while signed in.

Compare `expected` observations in manifest order. Snapshots contain all programs, exercises, set plans and logs in primary-key order, plus pending count, decoded cursor, loading state, staged rows and decoded restored-goal markers. Use equivalent native projections for web storage details. A missing dirty flag means clean. `sameAs` requires equality with the entire named observation. The recorder independently reads and compares retry and peer state before writing this shorthand.

## Coverage

| Cases | Evidence |
| --- | --- |
| discovery, staged | Logging with a restored 60 lb choice earns a 50 lb base while the newer 80 lb manual choice wins at both edit boundaries. |
| clear, progression | An explicit clear survives. A logged 50 lb earned goal survives an older 45 lb base. |
| swap, reswap | Original slots are tombstoned and the replacement keeps 35 lb goals and logs, including reuse of a 25 lb replacement. |
| trained siblings sync, trained siblings conflict | A trained incoming week stays together. Incompatible logged siblings hold the merge. |
| second stale, trained siblings stale | A 90 lb edit or changed sibling selection invalidates a retained preview. |
| frozen | A logged 60 lb goal conflicts with 80 lb, survives reopening and settles after explicit reaffirmation. |
| second restore signed in | The second backup's later 80 lb goal replaces the first one's 60 lb without asking, in a week trained since. Both logs stay, no note is kept and restoring it again writes nothing. |

This is web reference evidence. The iPhone replays it in [RestoredGoalTests](../../../ios/WorkoutKit/Tests/WorkoutKitTests/RestoredGoalTests.swift). UI, live sync and multi-tab races remain unverified. The other web controls, including undo, archival and injected regeneration failure, remain in the default suite.
