# Parity fixtures

Frozen outcomes of the web app's own rules, for the native iPhone client to prove it behaves the same ([#117](https://github.com/aparke15/workouts/issues/117), part of [#115](https://github.com/aparke15/workouts/issues/115); consumed from [#118](https://github.com/aparke15/workouts/issues/118) on). Every value here was produced by running the real TypeScript in `src/db` (on fake-indexeddb, as the unit tests do) and `src/domain`, with a fixed clock, a fixed local time zone and a counted id source. Nothing in them is re-implemented by hand. All data is synthetic.

- `v1/cases/*.json`: one file per case.
- `v1/manifest.json`: the source revision, the registry descriptor and its version, every case with its sha256, rows left per kind, which cases leave rows of each kind, every operation the cases use, and the journey map.
- The generator lives in `scripts/parity/`: `harness.ts` (clock, zone, ids, recording), `views.ts` (what screens read, composed only of web functions), `cases/*.ts` (the cases), `journeys.ts` (the journey map), `generate.ts` and `parity.test.ts`.

## Regenerate and check

```sh
pnpm parity:fixtures   # writes v1/ and the journey table below (needs src/ committed: the files name the code they came from)
pnpm parity:check      # regenerates into a temp dir twice; fails on any byte difference, uncovered kind or journey, or stale table
```

`pnpm test` runs the check too (vite.config.ts includes `scripts/**/*.test.ts`), so CI fails on drift.

The check regenerates against the `source` the committed files name, so a change to `src/` that leaves every outcome alone passes. A change that moves an outcome fails with the file and first differing line. That is drift: review it as a behaviour change (it changes what the iPhone must do), then run `pnpm parity:fixtures` and commit the new files with it. The diff of `v1/` is the review.

It also fails when:

- a record kind in `src/domain/kinds.ts` has no case leaving a row of it, or no malformed row of it checked;
- a space kind isn't in exactly one of `EXPORTED_KINDS` and `NOT_EXPORTED` (`src/domain/programImport.ts`);
- an e2e spec is added without a line in `scripts/parity/journeys.ts`, a case names an unknown journey, or a journey has neither a case nor a reason it's deferred.

Generation is deterministic: two runs on the same commit give the same bytes (the check proves it each time), and so do runs on any later commit that doesn't change `src/`.

## Case format

Canonical JSON: object keys sorted by code unit, arrays in their own order, two-space indent, one newline at the end. A field that's `undefined` in JavaScript is absent; an action that returns nothing has `"result": null`. Integers are exact (all under 2^53). Fractional numbers are written as JavaScript's shortest round-trip form (`22.5`, `81.35`, `13.75`). A JavaScript `Map` is an array of `[key, value]` pairs in insertion order, a `Set` an array in insertion order.

| Field | What it is |
| --- | --- |
| `format`, `formatVersion` | `workout-guy-parity-case`, `1`. |
| `name`, `title`, `notes` | What the case shows and anything a reader needs to know. |
| `journeys` | Journey ids (W1–W4, B1–B4, S1–S5) and e2e spec names (without `.spec.ts`) it stands for. |
| `source` | `commit`: the last commit that changed `src/` when it was generated; `tree`: `src/`'s git tree hash there. |
| `registry` | `version`: sha256 (first 16 hex) of the registry descriptor in `manifest.json` (kinds, sets, roles, references, slot ids, push order, file formats); `dbVersion`: the web's local schema version (Dexie `verno`). |
| `zone` | IANA zone the case ran in. Every local date, calendar day and wall-clock input is in it. |
| `clock` | `start` (`ms`, `utc`, `local` with offset) and `tickMs`: between two actions the clock moves on by `tickMs` (1000) unless the case set it. |
| `ids` | `scheme`: `00000000-0000-4000-8000-{12-digit counter from 1}`; `setup` and `actions`: every id drawn, in order. The web draws one per `crypto.randomUUID()` (`src/db/db.ts newId`). Slot ids (`planIdFor`, `exerciseNoteIdFor`, `noteReplyIdFor`, `checkInIdFor`, body entries `w-YYYY-MM-DD`, `one-offs`, `settings`) are built, not drawn. |
| `setup` | Actions that build the starting state. |
| `initial` | Every row after `setup`. |
| `actions` | The actions under test, in order. |
| `expected` | Every row after the last action. |
| `checkpoints` | Every row at a named point, where a case needs it (after a round, after a restore). |
| `diagnostics` | Every expected error (with its step), and notes. |

Each action: `step` (1-based across `setup` and `actions`), `type` (`command` writes, `query` reads, `check` is a pure `src/domain` function), `op`, `args`, `at` (epoch ms) with `atUtc` and `atLocal`, `ids` (drawn during it), and either `result` or `error` (`name`, `message`). An `error` is always one the case expects; any other error stops the generator.

Rows (`initial`, `expected`, checkpoints) are grouped by scope, then kind, then sorted by id:

- `space`: the space record kinds, in push order (`RECORD_KINDS`);
- `account`: the account record kinds (`ACCOUNT_KINDS`);
- `local`: this phone's own tables. `settings` rows are `{key, value}`, or `{key, json}` when the value is a JSON object or array (the workout session `workout.current`, the shown space `sync.space`, refused lists `sync.refused…`). `staged` is a first load's rows (empty in v1 cases);
- `pending`: sorted `kind:id` of every row marked as changed here and not yet pushed. The mark (`dirty`) itself is left out of the rows, as it is from every file.

## Operations

`op` names the reference function as `module.function`: `repo`, `workout`, `swap`, `oneOff`, `notes`, `account`, `checkIns`, `stats`, `templates`, `undo`, `io`, `db` and `backup` (for `backup.applyRestore`, `localLookup`, `setLastExportAt`, …) are `src/db/*.ts`; `backup.phoneSnapshot` and `backup.serverSnapshot` are `src/sync/backup.ts`; `goals`, `calendar`, `setTypes`, `perSide`, `plates`, `workoutTimes`, `kinds`, `ids`, `validate`, `afterSet`, the other `backup.*` and the rest are `src/domain/*.ts`. `manifest.json` lists every operation used.

- `views.*` (`dayView`, `programView`, `logsOf`, `afterSet.afterSet`'s day) are what a screen reads, composed in `scripts/parity/views.ts` from `loadProgram`, `sortedExercisesFor`, `plansFor`, `effectiveGoal`, `plannedType`, `setStatus`, `perSideOf` and `supersetLabels`. Native code should produce the same values from its own store.
- `undo.undoable(x)` runs `x` recording its writes; the next `undo.undo` reverts them (as new edits: a created row gets a deletion marker).
- `repo.tx(repo.logSet + injected failure)` logs a set then throws inside the same transaction: the write must roll back completely.
- `fixture.*` are harness steps with no web function of their own: `fixture.markAllPushed` clears every `dirty` mark (what a finished push leaves), `fixture.updateRow` is a plain table write with a given `updatedAt`, `fixture.refuse` stores an edit the server refused. Set the equivalent state directly.
- `backup.serverSnapshot` reads from the in-memory server given in `args.server` (rows by `rev`, as `src/sync/replicator.ts` `RemoteRow`).

## Using them from Swift

1. Decode the case. Set the calendar and `TimeZone` to `zone`, the clock to `clock.start.ms`, and the id source to the counter in `ids.scheme`.
2. Either replay `setup` from an empty store, or load `initial` rows and start the counter after `ids.setup` (at `ids.setup.length + 1`).
3. For each action, set the clock to `at`, run the native equivalent of `op` with `args`, and compare its result or error, and the ids it drew, with the action's.
4. After the last action compare every row with `expected` (and with each checkpoint at its step), by scope, kind and id.

Compare decoded JSON values, not bytes, and not key order: a missing field equals an absent one, numbers compare exactly (integers as `Int64`, fractions as `Double` parsed from the same text). Error messages are the web's user-facing text; a native difference in wording, or in id draw order, is an approved difference only once it's recorded on #118. The `atLocal` and `atUtc` fields are for reading; `at` is the input.

Out of v1 (deliberately; see the deferred journeys below and `notes` in each case): anything that needs a server and two clients (first load, live sync, switching under a suspended request, trainer assignment; covered by `src/sync/*.test.ts` against the real schema in PGlite and by #120 and #122), authentication, screen-only behaviour (library search, how-tos, body map), rest-timer deadlines and alerts (UI state in `src/ui`, not `src/db` or `src/domain`), backups over the 100,000-row cap (too large to keep in the repository), and truncated JSON (it fails in the platform's own parser before `parseBackup`).

## Journey map

<!-- journeys:start (generated by pnpm parity:fixtures; do not edit) -->
| Journey | Defined in | Cases |
| --- | --- | --- |
| W1 | docs/specs/iphone-workout.md | [every-kind-written-by-the-app](v1/cases/every-kind-written-by-the-app.json), [w1-superset-round-undo-retry](v1/cases/w1-superset-round-undo-retry.json), [program-regeneration](v1/cases/program-regeneration.json), [recommendations-next-goals](v1/cases/recommendations-next-goals.json) |
| W2 | docs/specs/iphone-workout.md | [w2-workout-timing-pause-resume](v1/cases/w2-workout-timing-pause-resume.json), [w4-clocks-dst-and-midnight](v1/cases/w4-clocks-dst-and-midnight.json) |
| W3 | docs/specs/iphone-workout.md | [w3-quick-swap-give-back-discard](v1/cases/w3-quick-swap-give-back-discard.json), [one-off-days](v1/cases/one-off-days.json) |
| W4 | docs/specs/iphone-workout.md | [tombstones-and-deletions](v1/cases/tombstones-and-deletions.json), [w4-finish-early-twice-midnight-edit-delete](v1/cases/w4-finish-early-twice-midnight-edit-delete.json), [w4-clocks-dst-and-midnight](v1/cases/w4-clocks-dst-and-midnight.json) |
| B1 | docs/specs/iphone-transfer-sync.md | [every-kind-written-by-the-app](v1/cases/every-kind-written-by-the-app.json), [backup-phone-v1](v1/cases/backup-phone-v1.json), [backup-server-v1](v1/cases/backup-server-v1.json), [backup-merge-restore](v1/cases/backup-merge-restore.json) |
| B2 | docs/specs/iphone-transfer-sync.md | [malformed-records](v1/cases/malformed-records.json), [malformed-backup-files](v1/cases/malformed-backup-files.json) |
| B3 | docs/specs/iphone-transfer-sync.md | [backup-server-v1](v1/cases/backup-server-v1.json), [backup-merge-restore](v1/cases/backup-merge-restore.json) |
| B4 | docs/specs/iphone-transfer-sync.md | [registry-kinds-and-slot-ids](v1/cases/registry-kinds-and-slot-ids.json), [program-export-import](v1/cases/program-export-import.json) |
| S1 | docs/specs/iphone-transfer-sync.md | [registry-kinds-and-slot-ids](v1/cases/registry-kinds-and-slot-ids.json) |
| S2 | docs/specs/iphone-transfer-sync.md | [malformed-records](v1/cases/malformed-records.json), [backup-server-v1](v1/cases/backup-server-v1.json) |
| S3 | docs/specs/iphone-transfer-sync.md | deferred: first-load staging and resume: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 |
| S4 | docs/specs/iphone-transfer-sync.md | deferred: suspended network steps across space switches: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 |
| S5 | docs/specs/iphone-transfer-sync.md | deferred: authentication and revocation: needs real test identities (#120, #122) |
| assign | e2e/assign.spec.ts | deferred: trainer assignment: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 (#122) |
| backup | e2e/backup.spec.ts | [backup-phone-v1](v1/cases/backup-phone-v1.json), [backup-server-v1](v1/cases/backup-server-v1.json), [backup-merge-restore](v1/cases/backup-merge-restore.json) |
| body-map | e2e/body-map.spec.ts | deferred: screen behaviour only (no rule in src/domain or src/db to freeze); #121 covers it with XCUITest |
| body | e2e/body.spec.ts | [every-kind-written-by-the-app](v1/cases/every-kind-written-by-the-app.json), [tombstones-and-deletions](v1/cases/tombstones-and-deletions.json) |
| clients | e2e/clients.spec.ts | deferred: client overview: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 (#122) |
| delete-program | e2e/delete-program.spec.ts | [tombstones-and-deletions](v1/cases/tombstones-and-deletions.json), [program-states](v1/cases/program-states.json) |
| edit-workout | e2e/edit-workout.spec.ts | [program-regeneration](v1/cases/program-regeneration.json), [w4-finish-early-twice-midnight-edit-delete](v1/cases/w4-finish-early-twice-midnight-edit-delete.json), [w4-clocks-dst-and-midnight](v1/cases/w4-clocks-dst-and-midnight.json) |
| google | e2e/google.spec.ts | deferred: Google sign-in: authentication only (#120) |
| gym-floor | e2e/gym-floor.spec.ts | [per-side-sets](v1/cases/per-side-sets.json) |
| history | e2e/history.spec.ts | [per-side-sets](v1/cases/per-side-sets.json), [set-types](v1/cases/set-types.json), [recommendations-next-goals](v1/cases/recommendations-next-goals.json), [w4-finish-early-twice-midnight-edit-delete](v1/cases/w4-finish-early-twice-midnight-edit-delete.json), [w4-clocks-dst-and-midnight](v1/cases/w4-clocks-dst-and-midnight.json) |
| howto | e2e/howto.spec.ts | deferred: exercise how-tos and demos: screen behaviour only (no rule in src/domain or src/db to freeze); #121 covers it with XCUITest |
| library | e2e/library.spec.ts | deferred: exercise library search: screen behaviour only (no rule in src/domain or src/db to freeze); #121 covers it with XCUITest |
| loading-space | e2e/loading-space.spec.ts | deferred: first load: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 (S3) |
| log-workout | e2e/log-workout.spec.ts | [set-types](v1/cases/set-types.json), [w1-superset-round-undo-retry](v1/cases/w1-superset-round-undo-retry.json), [recommendations-next-goals](v1/cases/recommendations-next-goals.json), [w2-workout-timing-pause-resume](v1/cases/w2-workout-timing-pause-resume.json), [w3-quick-swap-give-back-discard](v1/cases/w3-quick-swap-give-back-discard.json), [w4-finish-early-twice-midnight-edit-delete](v1/cases/w4-finish-early-twice-midnight-edit-delete.json), [one-off-days](v1/cases/one-off-days.json) |
| new-program | e2e/new-program.spec.ts | [w1-superset-round-undo-retry](v1/cases/w1-superset-round-undo-retry.json), [program-regeneration](v1/cases/program-regeneration.json), [program-states](v1/cases/program-states.json), [recommendations-next-goals](v1/cases/recommendations-next-goals.json), [program-export-import](v1/cases/program-export-import.json) |
| notes | e2e/notes.spec.ts | [every-kind-written-by-the-app](v1/cases/every-kind-written-by-the-app.json), [tombstones-and-deletions](v1/cases/tombstones-and-deletions.json), [w3-quick-swap-give-back-discard](v1/cases/w3-quick-swap-give-back-discard.json) |
| one-off | e2e/one-off.spec.ts | [w3-quick-swap-give-back-discard](v1/cases/w3-quick-swap-give-back-discard.json), [one-off-days](v1/cases/one-off-days.json) |
| per-side | e2e/per-side.spec.ts | [per-side-sets](v1/cases/per-side-sets.json) |
| refused | e2e/refused.spec.ts | [malformed-records](v1/cases/malformed-records.json) |
| restore-program | e2e/restore-program.spec.ts | [tombstones-and-deletions](v1/cases/tombstones-and-deletions.json), [program-export-import](v1/cases/program-export-import.json) |
| restore | e2e/restore.spec.ts | [backup-merge-restore](v1/cases/backup-merge-restore.json), [malformed-backup-files](v1/cases/malformed-backup-files.json) |
| set-types | e2e/set-types.spec.ts | [set-types](v1/cases/set-types.json) |
| several-programs | e2e/several-programs.spec.ts | [program-states](v1/cases/program-states.json) |
| superset | e2e/superset.spec.ts | [w1-superset-round-undo-retry](v1/cases/w1-superset-round-undo-retry.json), [one-off-days](v1/cases/one-off-days.json) |
| switch | e2e/switch.spec.ts | [w2-workout-timing-pause-resume](v1/cases/w2-workout-timing-pause-resume.json) |
| sync | e2e/sync.spec.ts | deferred: live sync: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 |
| timers | e2e/timers.spec.ts | [every-kind-written-by-the-app](v1/cases/every-kind-written-by-the-app.json), [tombstones-and-deletions](v1/cases/tombstones-and-deletions.json), [w2-workout-timing-pause-resume](v1/cases/w2-workout-timing-pause-resume.json) |
| trainer | e2e/trainer.spec.ts | deferred: trainer workflow: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 (#122) |
| local/new-week | e2e/local/new-week.spec.ts | [program-regeneration](v1/cases/program-regeneration.json) |
| local/nudge | e2e/local/nudge.spec.ts | [backup-phone-v1](v1/cases/backup-phone-v1.json) |
| local/update | e2e/local/update.spec.ts | deferred: service-worker update: replaced by an installed-app upgrade on iPhone (#123) |

| Case | Zone | Steps | Ids drawn | Kinds left (rows) |
| --- | --- | --- | --- | --- |
| [registry-kinds-and-slot-ids](v1/cases/registry-kinds-and-slot-ids.json) | UTC | 15 | 0 | none (checks only) |
| [every-kind-written-by-the-app](v1/cases/every-kind-written-by-the-app.json) | Pacific/Auckland | 13 | 16 | programs 1, days 2, exercises 5, setPlans 39, setLogs 6, exerciseNotes 1, noteReplies 1, workouts 1, programStates 1, bodyEntries 1, accountSettings 1, timers 1, checkIns 1 |
| [malformed-records](v1/cases/malformed-records.json) | UTC | 280 | 0 | none (checks only) |
| [tombstones-and-deletions](v1/cases/tombstones-and-deletions.json) | Europe/Madrid | 30 | 17 | programs 1, days 3, exercises 5, setPlans 39, setLogs 6, exerciseNotes 1, workouts 1, programStates 1, bodyEntries 2, timers 1, checkIns 1 |
| [per-side-sets](v1/cases/per-side-sets.json) | UTC | 30 | 10 | programs 1, days 1, exercises 5, setPlans 7, setLogs 3 |
| [set-types](v1/cases/set-types.json) | Europe/Paris | 31 | 10 | programs 1, days 1, exercises 2, setPlans 12, setLogs 6 |
| [w1-superset-round-undo-retry](v1/cases/w1-superset-round-undo-retry.json) | America/Chicago | 28 | 14 | programs 1, days 2, exercises 3, setPlans 14, setLogs 5, workouts 1, programStates 1 |
| [program-regeneration](v1/cases/program-regeneration.json) | Europe/Berlin | 27 | 14 | programs 1, days 2, exercises 6, setPlans 95, setLogs 4, programStates 1 |
| [program-states](v1/cases/program-states.json) | America/Los_Angeles | 19 | 18 | programs 4, days 4, exercises 10, setPlans 78, programStates 4 |
| [recommendations-next-goals](v1/cases/recommendations-next-goals.json) | Australia/Sydney | 21 | 28 | programs 2, days 4, exercises 10, setPlans 78, setLogs 12, programStates 1 |
| [w2-workout-timing-pause-resume](v1/cases/w2-workout-timing-pause-resume.json) | America/New_York | 22 | 23 | programs 1, days 2, exercises 5, setPlans 39, setLogs 13, workouts 2, programStates 1 |
| [w3-quick-swap-give-back-discard](v1/cases/w3-quick-swap-give-back-discard.json) | Europe/London | 34 | 25 | programs 2, days 3, exercises 10, setPlans 48, setLogs 10, exerciseNotes 1, workouts 1, programStates 1 |
| [w4-finish-early-twice-midnight-edit-delete](v1/cases/w4-finish-early-twice-midnight-edit-delete.json) | America/New_York | 17 | 15 | programs 1, days 2, exercises 5, setPlans 39, setLogs 6, workouts 1, programStates 1 |
| [w4-clocks-dst-and-midnight](v1/cases/w4-clocks-dst-and-midnight.json) | America/New_York | 25 | 23 | programs 1, days 2, exercises 5, setPlans 39, setLogs 13, workouts 2, programStates 1 |
| [one-off-days](v1/cases/one-off-days.json) | Asia/Kolkata | 16 | 18 | programs 1, days 2, exercises 4, setPlans 8, setLogs 8, workouts 2 |
| [backup-phone-v1](v1/cases/backup-phone-v1.json) | America/Denver | 28 | 16 | programs 2, days 2, exercises 5, setPlans 39, setLogs 6, workouts 1, programStates 1, bodyEntries 1, accountSettings 1 |
| [backup-server-v1](v1/cases/backup-server-v1.json) | Europe/Dublin | 13 | 9 | programs 1, days 2, exercises 5, setPlans 39, setLogs 1, programStates 1, accountSettings 1 |
| [backup-merge-restore](v1/cases/backup-merge-restore.json) | America/Toronto | 42 | 10 | programs 2, days 2, exercises 5, setPlans 39, setLogs 2, programStates 1, bodyEntries 2 |
| [program-export-import](v1/cases/program-export-import.json) | Asia/Tokyo | 26 | 67 | programs 4, days 8, exercises 20, setPlans 160, setLogs 28, exerciseNotes 3, noteReplies 3, workouts 3, programStates 1 |
| [malformed-backup-files](v1/cases/malformed-backup-files.json) | UTC | 16 | 0 | none (checks only) |
<!-- journeys:end -->
