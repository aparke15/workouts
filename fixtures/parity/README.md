# Parity fixtures

Frozen outcomes of the web app's own rules, for the native iPhone client to prove it behaves the same ([#117](https://github.com/aparke15/workouts/issues/117), part of [#115](https://github.com/aparke15/workouts/issues/115); consumed from [#118](https://github.com/aparke15/workouts/issues/118) on). Every value here was produced by running the real TypeScript in `src/db` (on fake-indexeddb, as the unit tests do) and `src/domain`, with a fixed clock, a fixed local time zone and a counted id source. Nothing in them is re-implemented by hand. All data is synthetic.

- `v2/cases/*.json`: one file per case.
- `v2/manifest.json` holds:
  - the source revision;
  - the registry descriptor and its version;
  - `kindOrder`;
  - every case with its sha256 and the rows it leaves per kind;
  - which cases leave rows of each kind;
  - every operation, with its argument and result shapes;
  - the journey map.
- The generator lives in `scripts/parity/`:
  - `ops.ts`: the operation registry. Each operation's `src/` function, argument and result shapes, and how it runs.
  - `harness.ts`: clock, zone and ids. It runs and records steps through the registry.
  - `views.ts`: what screens read, built only from web functions.
  - `cases/*.ts`: the cases.
  - `journeys.ts`: the journey map.
  - `generate.ts` and `parity.test.ts`: generation and the drift check.
  - `replay.test.ts`: replays the committed JSON.

## Regenerate and check

```sh
pnpm parity:fixtures   # writes v2/ and the generated tables below (needs src/ committed: the files name the code they came from)
pnpm parity:check      # regenerates into a temp dir twice (fails on any byte difference, uncovered kind, journey or operation, or stale table) and replays every committed case
```

`pnpm test` runs both tests, because vite.config.ts includes `scripts/**/*.test.ts`, so CI fails on drift:

- `parity.test.ts`, the drift check;
- `replay.test.ts`, the replay.

The replay reads only the committed case files. It imports no case definition and no generator state. For each step it:

- sets the clock to `at`;
- runs the operation from its committed `args` through the registry;
- checks the `result` or `error` and the ids drawn.

It also checks every row after setup, at each checkpoint and at the end. A native client's test runner does the same with the same files.

The check regenerates against the `source` the committed files name, so a change to `src/` that leaves every outcome alone passes. A change that moves an outcome fails with the file and first differing line. That is drift: review it as a behaviour change, because it changes what the iPhone must do. Then run `pnpm parity:fixtures` and commit the new files with it. The diff of `v2/` is the review.

It also fails when:

- a record kind in `src/domain/kinds.ts` has no case leaving a row of it, or no malformed row of it checked;
- a space kind isn't in exactly one of `EXPORTED_KINDS` and `NOT_EXPORTED` (`src/domain/programImport.ts`);
- an operation in the registry is run by no case;
- an e2e spec is added without a line in `scripts/parity/journeys.ts`;
- a case names an unknown journey;
- a journey has neither a case nor a reason it's deferred.

Generation is deterministic. Two runs on the same commit give the same bytes, and the check proves it each time. So do runs on any later commit that doesn't change `src/`.

## Case format (version 2)

Canonical JSON:

- object keys sorted by code unit;
- arrays in their own order;
- two-space indent and one newline at the end.

Value rules:

- A field that's `undefined` in JavaScript is absent. One exception: a value inside `copyProgram`'s `startWeights` map that is `undefined` in JavaScript is written as `null`. There `null` (clear the weight) differs from a missing key (keep the source weight).
- An operation that returns nothing has `"result": null`.
- Integers are exact (all under 2^53).
- Fractional numbers are written as JavaScript's shortest round-trip form (`22.5`, `81.35`, `13.75`).
- A JavaScript `Map` is an array of `[key, value]` pairs in insertion order, and a `Set` is an array in insertion order.

| Field | What it is |
| --- | --- |
| `format`, `formatVersion` | `workout-guy-parity-case`, `2`. |
| `name`, `title`, `notes` | What the case shows and anything a reader needs to know. |
| `journeys` | Journey ids (W1–W4, B1–B4, S1–S5) and e2e spec names (without `.spec.ts`) it stands for. |
| `source` | `commit`: the last commit that changed `src/` when it was generated; `tree`: `src/`'s git tree hash there. |
| `registry` | `version`: sha256 (first 16 hex) of the registry descriptor in `manifest.json` (kinds, sets, roles, references, slot ids, push order, file formats); `dbVersion`: the web's local schema version (Dexie `verno`). |
| `zone` | IANA zone the case ran in. Every local date, calendar day and wall-clock input is in it. |
| `clock` | `start` (`ms`, `utc`, `local` with offset) and `tickMs`. Between two actions the generator moved the clock on by `tickMs` (1000) unless the case set it. Each action's `at` is the clock it ran at, so a replay just sets it. |
| `ids` | `scheme`: `00000000-0000-4000-8000-{12-digit counter from 1}`. `setup` and `actions`: every id drawn, in order. The web draws one per `crypto.randomUUID()` (`src/db/db.ts newId`). Slot ids are built, not drawn: `planIdFor`, `exerciseNoteIdFor`, `noteReplyIdFor`, `checkInIdFor`, body entries `w-YYYY-MM-DD`, `one-offs` and `settings`. |
| `setup` | Actions that build the starting state. |
| `initial` | Every row after `setup`. |
| `actions` | The actions under test, in order. |
| `expected` | Every row after the last action. |
| `checkpoints` | Every row at a named point (`afterStep`), where a case needs it (after a round, after a restore). |
| `diagnostics` | Every expected error (with its step), and structural comparisons the case makes. For example, `parseBackup-returns-the-file` says whether the parsed file equals the one read. |

Each action has these fields:

- `step`: 1-based across `setup` and `actions`.
- `type`: `command` writes, `query` reads, and `check` is a pure `src/domain` function.
- `op`: its name in the operation table below.
- `args`: its complete arguments.
- `at` (epoch ms), with `atUtc` and `atLocal`.
- `ids`: the ids drawn during it.
- Either `result` or `error` (`name`, `message`). An `error` is always one the case expects; any other error stops the generator.
- `projection: true`, when the result is a projection, not the function's own return value (see below).
- `note`, optionally: a human note. It is never an input.

The generator makes each step's arguments at the step's clock, writes them as canonical JSON and parses them back. It then runs exactly that, so `args` are what ran.

### References between steps

An argument may be, at any depth, `{"$ref": "step:N.result"}` or `{"$ref": "step:N.result.path.to.value"}`. That stands for step N's committed `result`, or the value at that path in it. Path parts are object keys, or array indexes for arrays.

Two optional keys apply to the referenced object, both shallow:

- `"$without": [keys]` drops those keys;
- `"$merge": {…}` sets keys, and may itself contain references.

A reference only ever points back to an earlier step that returned a result.

Undo works as two steps:

- `undo.undoable` runs `{op, args}` and records the inner operation's result. The undo function stays with the runner under that step's number.
- `undo.undo` takes `{"undoable": N}`.

### Kind order

Some inputs are objects keyed by record kind:

- a backup's `records` and `account`;
- `overlay`'s `server` and `phone`;
- `clientTraining`'s `rows`;
- `planRestore`'s `section.records` and `account`;
- `rowCount`'s `rows`.

The web walks these in insertion order, which is observable: `planRestore`'s `put` list and `programs` set come out in that order. Every file the web writes has them in kind order (`buildBackup`). Canonical JSON sorts their keys, so runners rebuild them in kind order before calling. That order is:

1. the space kinds in push order (`manifest.json` `registry.descriptor.pushOrder`);
2. then the account kinds (`registry.descriptor.accountKinds`);
3. then any other key, sorted.

`manifest.json` `kindOrder` holds the same list. The registry does this when it decodes those arguments (`scripts/parity/ops.ts` `kindOrdered` and `fileOrdered`).

Rows (`initial`, `expected`, checkpoints) are grouped by scope, then kind, then sorted by id:

- `space`: the space record kinds, in push order (`RECORD_KINDS`);
- `account`: the account record kinds (`ACCOUNT_KINDS`);
- `local`: this phone's own tables.
  - `settings` rows are `{key, value}`, or `{key, json}` when the value is a JSON object or array: the workout session `workout.current`, the shown space `sync.space`, and refused lists `sync.refused…`.
  - `staged` holds a first load's rows. It is empty in these cases.
- `pending`: sorted `kind:id` of every row marked as changed here and not yet pushed. The mark (`dirty`) itself is left out of the rows, as it is from every file.

## Operations

Every operation is in `scripts/parity/ops.ts`; the table below is generated from it. A result marked **projection** is not the function's own return value. It is built from it or from the database, as stated. Native code should produce the same values from its own store. Most `views.*` operations are what a screen reads, built in `scripts/parity/views.ts` from these web functions:

- `loadProgram`
- `sortedExercisesFor`
- `plansFor`
- `effectiveGoal`
- `plannedType`
- `setStatus`
- `perSideOf`
- `supersetLabels`
- `afterSet`

`fixture.*` operations are harness steps with no web function of their own. Set the equivalent state directly:

- `fixture.markAllPushed`: what a finished push leaves.
- `fixture.updateRow`: a plain table write.
- `fixture.refuse`: an edit the server refused.
- `fixture.failAfter`: a command that then throws inside the same transaction. The write must roll back completely.

`backup.serverSnapshot` reads from the in-memory server in `args.server`: rows by `rev`, as `src/sync/replicator.ts` `RemoteRow`.

<!-- operations:start (generated by pnpm parity:fixtures; do not edit) -->
| Operation | Type | Runs (src/) | Arguments | Result | Steps |
| --- | --- | --- | --- | --- | --- |
| `account.dateKey` | check | src/db/account.ts dateKey | `{ t: number }` | string (YYYY-MM-DD, local) | 1 |
| `account.deleteBodyEntry` | command | src/db/account.ts deleteBodyEntry | `{ id: ID }` | null | 1 |
| `account.deleteTimer` | command | src/db/account.ts deleteTimer | `{ id: ID }` | null | 1 |
| `account.logBody` | command | src/db/account.ts logBody | `{ input: { date, weight?, bodyFat?, unit } }` | null | 6 |
| `account.saveTimer` | command | src/db/account.ts saveTimer | `{ name: string, timer: IntervalTimer, id?: ID }` | ID | 2 |
| `account.updateAccountSettings` | command | src/db/account.ts updateAccountSettings | `{ patch: Partial<Settings> }` | null | 3 |
| `backup.applyRestore` | command | src/db/backup.ts applyRestore | `{ plan: RestorePlan (programs as an array) }` | number (rows put) | 2 |
| `backup.backupFileName` | check | src/domain/backup.ts backupFileName | `{ at: number }` | string | 1 |
| `backup.backupNudge` | check | src/domain/backup.ts backupNudge | `{ facts: NudgeFacts }` | boolean | 6 |
| `backup.clientMayPush` | check | src/domain/backup.ts clientMayPush | `{ kind: RecordKind, row: object }` | boolean | 6 |
| `backup.clientTraining` | check | src/domain/backup.ts clientTraining | `{ rows: KindRows }` | KindRows | 1 |
| `backup.describeCounts` | check | src/domain/backup.ts describeCounts | `{ counts: RestoreCounts }` | string | 1 |
| `backup.describeSkipped` | check | src/domain/backup.ts describeSkipped | `{ skipped: SkipCounts }` | string \| null | 2 |
| `backup.firstDataAt` | query | src/db/backup.ts firstDataAt | `{}` | number \| null | 1 |
| `backup.formats` | check | src/domain/backup.ts | `{}` | { BACKUP_FORMAT, BACKUP_VERSION, MAX_FILE_BYTES, MAX_SPACE_ROWS, MAX_ACCOUNT_ROWS, MAX_SPACE_ROW_BYTES, MAX_ACCOUNT_ROW_BYTES, MAX_AHEAD_MS } | 1 |
| `backup.lastExportAt` | query | src/db/backup.ts lastExportAt | `{}` | number \| null | 1 |
| `backup.notABackup` | check | src/domain/backup.ts notABackup | `{ raw: unknown }` | string | 1 |
| `backup.overlay` | check | src/domain/backup.ts overlay | `{ server: KindRows, phone: KindRows, pending: string[] (kind:id) }` | KindRows | 3 |
| `backup.parseBackup` | check | src/domain/backup.ts parseBackup | `{ raw: unknown, now: number }` | { backup: Backup, skipped: SkipCounts } | 16 |
| `backup.phoneSnapshot` | command | src/sync/backup.ts phoneSnapshot | `{ shown: SpaceInfo \| null }` | Backup (liftlog-backup v1 file) | 3 |
| `backup.planRestore` | query | src/db/backup.ts localLookup + src/domain/backup.ts planRestore | `{ section: { records: KindRows } \| null, account: KindRows, asClient?: boolean }` | RestorePlan ({ put: { kind, row }[], space: RestoreCounts, account: RestoreCounts, programs: ID[] (a Set) }) | 5 |
| `backup.restoreTarget` | check | src/domain/backup.ts restoreTarget | `{ section: BackupSpaceInfo, ctx: RestoreContext }` | RestoreTarget | 20 |
| `backup.rowCount` | check | src/domain/backup.ts rowCount | `{ rows: KindRows }` | number | 2 |
| `backup.serverSnapshot` | command | src/sync/backup.ts serverSnapshot | `{ spaces: SpaceInfo[], shown: SpaceInfo \| null, server: { spaces: { [spaceId]: RemoteRow[] }, account: RemoteRow[] } }` | Backup (liftlog-backup v1 file) | 2 |
| `backup.setLastExportAt` | command | src/db/backup.ts setLastExportAt | `{ at: number }` | null | 1 |
| `backup.storageLine` | check | src/domain/backup.ts storageLine | `{ facts: StorageFacts }` | StoragePart[] | 3 |
| `backup.summarize` | check | src/domain/backup.ts summarize | `{ file: Backup }` | string[] | 1 |
| `calendar.dayKey` | check | src/domain/calendar.ts dayKey | `{ t: number }` | string (y-m-d, local, unpadded) | 3 |
| `checkIns.setCheckIn` | command | src/db/checkIns.ts setCheckIn | `{ weekStart: string, values: CheckInValues }` | null | 3 |
| `db.setSetting` | command | src/db/db.ts setSetting | `{ key: string, value: string }` | null | 5 |
| `db.verno` | check | src/db/db.ts LiftDB version | `{}` | number | 1 |
| `fixture.failAfter` | command | src/db/repo.ts tx (runs a command, then throws in the same transaction) | `{ op: string, args: object, message: string }` | never: throws Error(message); the transaction rolls back | 1 |
| `fixture.markAllPushed` | command | src/db/db.ts syncWrite (clears every dirty mark, as a finished push does) | `{}` | null | 1 |
| `fixture.refuse` | command | src/db/db.ts syncWrite (what sync leaves for a refused edit: the row as edited, not pending, and the refused list) | `{ kind: Kind, id: ID, patch: object, settingsKey: string, refused: { kind, id, reason }[] }` | null | 1 |
| `fixture.updateRow` | command | Dexie Table.update (a plain local write: marked pending) | `{ kind: Kind, id: ID, patch: object }` | number (rows updated) | 1 |
| `ids.checkInIdFor` | check | src/domain/ids.ts checkInIdFor | `{ weekStart: string }` | ID | 1 |
| `ids.exerciseNoteIdFor` | check | src/domain/ids.ts exerciseNoteIdFor | `{ exerciseId: ID, week: number }` | ID | 1 |
| `ids.noteReplyIdFor` | check | src/domain/ids.ts noteReplyIdFor | `{ exerciseId: ID, week: number }` | ID | 1 |
| `ids.planIdFor` | check | src/domain/ids.ts planIdFor | `{ exerciseId: ID, week: number, setNumber: number }` | ID | 1 |
| `io.exportProgram` | query | src/db/io.ts exportProgram | `{ programId: ID }` | ProgramExport (liftlog v1 file) | 1 |
| `io.importProgram` | command | src/db/io.ts importProgram | `{ data: ProgramExport }` | ID | 3 |
| `io.parseExport` | check | src/db/io.ts parseExport | `{ raw: unknown }` | ProgramExport | 9 |
| `kinds.descriptor` | check | src/domain/kinds.ts KINDS and its lists | `{}` | **projection:** the registry’s fields that are data (not its check functions); trainerWritable defaults to true. { ALL_KINDS, RECORD_KINDS, ACCOUNT_KINDS, CLIENT_WRITABLE, TRAINER_UNWRITABLE, STRUCTURE_KINDS, TRAINED_KINDS, kinds: { [kind]: { set, role?, clientWritable, trainerWritable, noun, refs?, slotId } } } | 1 |
| `kinds.programOf` | check | src/domain/kinds.ts programOf | `{ kind: RecordKind, row: object }` | ID \| null | 2 |
| `kinds.slotIdOf` | check | src/domain/kinds.ts slotIdOf | `{ kind: RecordKind, row: object }` | ID | 3 |
| `notes.earlierNote` | query | src/db/notes.ts earlierNote | `{ exerciseId: ID, week: number }` | EarlierNote \| null | 1 |
| `notes.setExerciseNote` | command | src/db/notes.ts setExerciseNote | `{ exerciseId: ID, week: number, text: string }` | null | 5 |
| `notes.setNoteReply` | command | src/db/notes.ts setNoteReply | `{ exerciseId: ID, week: number, text: string }` | null | 2 |
| `oneOff.ONE_OFFS_ID` | check | src/domain/oneOff.ts ONE_OFFS_ID | `{}` | ID | 1 |
| `oneOff.pastOneOffs` | query | src/db/oneOff.ts pastOneOffs | `{ limit?: number }` | PastOneOff[] | 3 |
| `oneOff.startOneOff` | command | src/db/oneOff.ts startOneOff | `{ input: { name: string, from?: ID } }` | ID (the day) | 3 |
| `perSide.guessPerSide` | check | src/domain/perSide.ts guessPerSide | `{ name: string, metric: Metric }` | PerSide | 13 |
| `programImport.exportKinds` | check | src/domain/programImport.ts | `{}` | { EXPORT_FORMAT, EXPORT_VERSION, EXPORTED_KINDS, NOT_EXPORTED } | 1 |
| `repo.addCycles` | command | src/db/repo.ts addCycles | `{ programId: ID, cycles: number }` | null | 2 |
| `repo.addDay` | command | src/db/repo.ts addDay | `{ programId: ID, name: string, type: DayType }` | ID | 6 |
| `repo.addExercise` | command | src/db/repo.ts addExercise | `{ dayId: ID, input: ExerciseInput, weeks?: { from?, until? } }` | ID | 22 |
| `repo.addWeek` | command | src/db/repo.ts addWeek | `{ programId: ID }` | null | 1 |
| `repo.archiveExercise` | command | src/db/repo.ts archiveExercise | `{ id: ID }` | null | 3 |
| `repo.changeSetCount` | command | src/db/repo.ts changeSetCount | `{ exerciseId: ID, week: number, delta: number, scope: 'week' \| 'future' }` | null | 4 |
| `repo.clearGoalOverride` | command | src/db/repo.ts clearGoalOverride | `{ planId: ID }` | null | 1 |
| `repo.clearLog` | command | src/db/repo.ts clearLog | `{ planId: ID }` | null | 1 |
| `repo.copyProgram` | command | src/db/repo.ts copyProgram | `{ sourceId: ID, opts: CopyOptions } (a startWeights value of null is the web’s undefined: in the map, no weight)` | ID | 2 |
| `repo.createProgram` | command | src/db/repo.ts createProgram | `{ input: { name, weeks, isTemplate, notes?, draft?, type? } }` | ID | 8 |
| `repo.deleteDay` | command | src/db/repo.ts deleteDay | `{ id: ID }` | null | 1 |
| `repo.deleteProgram` | command | src/db/repo.ts deleteProgram | `{ id: ID }` | null | 2 |
| `repo.endProgram` | command | src/db/repo.ts endProgram | `{ id: ID }` | ID \| null (the program started after it) | 2 |
| `repo.finishDraft` | command | src/db/repo.ts finishDraft | `{ id: ID, makeActive: boolean }` | null | 2 |
| `repo.getActivePrograms` | query | src/db/repo.ts getActivePrograms | `{}` | **projection:** the program ids. ID[] | 1 |
| `repo.lastWeightFor` | query | src/db/repo.ts lastWeightFor | `{ programId: ID, exerciseId: ID }` | number \| null | 2 |
| `repo.listDrafts` | query | src/db/repo.ts listDrafts | `{}` | **projection:** the program ids. ID[] | 1 |
| `repo.listPrograms` | query | src/db/repo.ts listPrograms | `{}` | **projection:** each entry’s program id and name, programType(program) and status. { id, name, type, status }[] | 6 |
| `repo.listRecentlyDeleted` | query | src/db/repo.ts listRecentlyDeleted | `{ at?: number (default now) }` | **projection:** the program ids. ID[] | 2 |
| `repo.logSet` | command | src/db/repo.ts logSet | `{ planId: ID, actual: Actuals, done?: boolean (default true) }` | null | 48 |
| `repo.programHasTraining` | query | src/db/repo.ts programHasTraining | `{ id: ID }` | boolean | 1 |
| `repo.queueNext` | command | src/db/repo.ts queueNext | `{ id: ID }` | null | 1 |
| `repo.recommendationsFor` | query | src/db/repo.ts recommendationsFor | `{ sourceId: ID, finishedId: ID }` | ExerciseRecommendation[] ({ exercise, matched?, rec }) | 4 |
| `repo.removeLastWeek` | command | src/db/repo.ts removeLastWeek | `{ programId: ID }` | null | 1 |
| `repo.removeSet` | command | src/db/repo.ts removeSet | `{ planId: ID, scope: 'week' \| 'future' }` | null | 2 |
| `repo.reopenProgram` | command | src/db/repo.ts reopenProgram | `{ id: ID }` | null | 1 |
| `repo.restoreExercise` | command | src/db/repo.ts restoreExercise | `{ id: ID }` | null | 1 |
| `repo.restoreProgram` | command | src/db/repo.ts restoreProgram | `{ id: ID }` | null | 1 |
| `repo.setActiveProgram` | command | src/db/repo.ts setActiveProgram | `{ id: ID }` | null | 15 |
| `repo.setGoalOverride` | command | src/db/repo.ts setGoalOverride | `{ planId: ID, values: GoalValues, scope: 'week' \| 'future' }` | null | 3 |
| `repo.setInactive` | command | src/db/repo.ts setInactive | `{ id: ID }` | null | 1 |
| `repo.setProgramType` | command | src/db/repo.ts setProgramType | `{ id: ID, type: ProgramType }` | null | 1 |
| `repo.setSupersetWithNext` | command | src/db/repo.ts setSupersetWithNext | `{ exerciseId: ID, link: boolean }` | null | 2 |
| `repo.updateExercise` | command | src/db/repo.ts updateExercise | `{ id: ID, input: ExerciseInput }` | null | 1 |
| `repo.updateProgram` | command | src/db/repo.ts updateProgram | `{ id: ID, patch: { name?, notes? } }` | null | 2 |
| `setTypes.allowedLastSet` | check | src/domain/setTypes.ts allowedLastSet | `{ metric: Metric }` | LastSetType[] | 4 |
| `setTypes.allowedTypes` | check | src/domain/setTypes.ts allowedTypes | `{ metric: Metric }` | SetType[] | 4 |
| `setTypes.dropWeight` | check | src/domain/setTypes.ts dropWeight | `{ from: number, ex: { progression: Progression } }` | number | 2 |
| `setTypes.lastSetFor` | check | src/domain/setTypes.ts lastSetFor | `{ metric: Metric, lastSet?: LastSetType }` | LastSetType \| null | 1 |
| `stats.logSetWithOutcome` | command | src/db/stats.ts logSetWithOutcome | `{ planId: ID, actual: Actuals, done?: boolean (default true) }` | { records: NewRecord[], goal: GoalResult } | 6 |
| `stats.weekStart` | check | src/domain/stats.ts weekStart | `{ t: number }` | number | 2 |
| `swap.quickSwap` | command | src/db/swap.ts quickSwap | `{ exerciseId: ID, week: number, name: string, startWeight?: number }` | ID (the exercise to log now) | 3 |
| `swap.swap` | command | src/db/swap.ts swap | `{ exerciseId: ID, name: string, startWeight?: number }` | ID | 2 |
| `swap.unswap` | command | src/db/swap.ts unswap | `{ replacementId: ID }` | ID \| null (the exercise given back to) | 2 |
| `templates.createFromTemplate` | command | src/db/templates.ts createFromTemplate | `{ template: BuiltinTemplate, name: string }` | ID | 14 |
| `undo.undo` | command | src/db/undo.ts (the undo an undoable step kept) | `{ undoable: number (its step) }` | null | 3 |
| `undo.undoable` | command | src/db/undo.ts undoable | `{ op: string, args: object } (any command here)` | the inner operation's result; the undo function is kept under this step's number for undo.undo | 3 |
| `validate.LIMITS` | check | src/domain/checks.ts LIMITS | `{}` | Limits | 1 |
| `validate.isValidAccountRecord` | check | src/domain/validate.ts isValidAccountRecord | `{ kind: AccountKind, row: unknown }` | boolean | 83 |
| `validate.isValidRecord` | check | src/domain/validate.ts isValidRecord | `{ kind: RecordKind, row: unknown }` | boolean | 197 |
| `views.afterSet` | query | src/domain/afterSet.ts afterSet | `{ programId: ID, dayId: ID, week: number, planId: ID, done?: boolean }` | **projection:** afterSet over the day as stored before the set is logged (views.ts afterSetView). AfterSet | 4 |
| `views.calendar` | query | src/domain/calendar.ts trainingByDay | `{}` | **projection:** trainingByDay over every stored workout, day, program, exercise and log, as src/ui/screens/Calendar.tsx reads them. [dayKey, Done[]][] (a Map) | 9 |
| `views.dayView` | query | src/db/repo.ts loadProgram + src/domain progress, goals, setTypes, perSide, superset | `{ programId: ID, dayId: ID, week: number }` | **projection:** the workout screen’s day (views.ts dayView). { currentWeek, exercises: { id, name, superset?, swapOf?, perSide, restSeconds, sets: { planId, setNumber, goal, overridden, plannedType?, status, log? }[] }[] } | 24 |
| `views.exercisePlates` | query | src/domain/plates.ts usesBar, src/domain/perSide.ts perSideOf | `{ exerciseId: ID }` | **projection:** usesBar and perSideOf of the stored exercise. { usesBar: boolean, perSide: PerSide } | 5 |
| `views.histories` | query | src/domain/stats.ts buildHistories(src/db/stats.ts loadStatsInput()) | `{}` | [historyKey, ExerciseHistory][] (a Map) | 1 |
| `views.logsOf` | query | src/db/repo.ts latestPerPlan | `{ programId: ID }` | **projection:** live logs, one per plan (views.ts logsOf). { id, setPlanId, week, done, weight?, reps?, time?, type? }[] (by setPlanId) | 5 |
| `views.programView` | query | src/db/repo.ts loadProgram | `{ programId: ID }` | **projection:** a program’s shape (views.ts programView). { name, weeks, cycleWeeks?, currentWeek, endedAt?, days: { id, name, exercises: { id, name, activeFromWeek, activeUntilWeek?, weekSetCounts }[] }[], archived: ID[], plans: number, logs: number } | 6 |
| `views.typesOf` | query | src/domain/setTypes.ts typeOf | `{ programId: ID, exerciseId: ID, week: number }` | **projection:** typeOf for each of the exercise’s plans that week, with its log. (SetType \| null)[] (by set number) | 1 |
| `views.validateStoredRows` | query | src/domain/validate.ts isValidRecord / isValidAccountRecord | `{}` | **projection:** how many stored rows of each kind there are and pass the validator (sync marks left out). { [kind]: { rows: number, valid: number } } | 2 |
| `views.weeklySummary` | query | src/domain/stats.ts weeklySummary(src/db/stats.ts loadStatsInput(), count, now) | `{ count: number, now: number }` | WeekSummary[] | 1 |
| `workout.activeMs` | query | src/db/workout.ts activeMs(currentSession(), now) | `{}` | **projection:** activeMs of the current session at the step’s clock; null without one. number \| null | 2 |
| `workout.currentSession` | query | src/db/workout.ts currentSession | `{}` | WorkoutSession \| null | 3 |
| `workout.deleteWorkout` | command | src/db/workout.ts deleteWorkout | `{ id: ID }` | null | 2 |
| `workout.discardWorkout` | command | src/db/workout.ts discardWorkout | `{}` | null | 2 |
| `workout.finishWorkout` | command | src/db/workout.ts finishWorkout | `{}` | Workout \| null | 15 |
| `workout.pauseWorkout` | command | src/db/workout.ts pauseWorkout | `{}` | null | 3 |
| `workout.resumeWorkout` | command | src/db/workout.ts resumeWorkout | `{}` | null | 1 |
| `workout.startWorkout` | command | src/db/workout.ts startWorkout | `{ programId: ID, dayId: ID, week: number }` | null | 12 |
| `workout.storedSession` | query | src/db/workout.ts storedSession | `{}` | WorkoutSession \| null | 1 |
| `workout.updateWorkoutTimes` | command | src/db/workout.ts updateWorkoutTimes | `{ id: ID, change: { startedAt?, endedAt?, activeMs? } }` | Workout | 6 |
| `workoutTimes.fromLocalInput` | check | src/domain/workoutTimes.ts fromLocalInput | `{ value: string }` | **projection:** NaN is written as the string "NaN" (JSON has no NaN). number \| "NaN" | 7 |
| `workoutTimes.retime` | check | src/domain/workoutTimes.ts retime | `{ w: WorkoutTimes, change: Partial<WorkoutTimes> }` | WorkoutTimes | 1 |
| `workoutTimes.timesProblem` | check | src/domain/workoutTimes.ts timesProblem | `{ t: WorkoutTimes, at: number }` | string \| null | 2 |
| `workoutTimes.toLocalInput` | check | src/domain/workoutTimes.ts toLocalInput | `{ t: number }` | string | 2 |
<!-- operations:end -->

## Using them from Swift

1. Decode the case. Set the calendar and `TimeZone` to `zone`, the clock to `clock.start.ms`, and the id source to the counter in `ids.scheme`.
2. Either replay `setup` from an empty store, or load `initial` rows and start the counter after `ids.setup` (at `ids.setup.length + 1`).
3. For each action:
   1. Set the clock to `at`.
   2. Resolve references against earlier steps' committed results.
   3. Rebuild kind-keyed objects in kind order.
   4. Run the native equivalent of `op` with `args`.
   5. Compare its result or error, and the ids it drew, with the action's.
4. After the last action, compare every row with `expected` by scope, kind and id. Compare with each checkpoint at its step too.

How to compare:

- Compare decoded JSON values, not bytes, and not object key order. `undefined` and a missing field are the same; `null` is a distinct value.
- Numbers compare exactly: integers as `Int64`, and fractions as `Double` parsed from the same text.
- Error messages are the web's user-facing text. A native difference in wording, or in id draw order, is an approved difference only once it's recorded on #118.
- `atLocal` and `atUtc` are for reading; `at` is the input.

Deliberately out of scope (see the deferred journeys below and `notes` in each case):

- anything that needs a server and two clients: first load, live sync, switching under a suspended request, and trainer assignment. `src/sync/*.test.ts` covers these against the real schema in PGlite, and #120 and #122 cover them too;
- authentication;
- screen-only behaviour: library search, how-tos and the body map;
- rest-timer deadlines and alerts, which are UI state in `src/ui`, not `src/db` or `src/domain`;
- backups over the 100,000-row cap, which are too large to keep in the repository;
- truncated JSON, which fails in the platform's own parser before `parseBackup`.

## Journey map

<!-- journeys:start (generated by pnpm parity:fixtures; do not edit) -->
| Journey | Defined in | Cases |
| --- | --- | --- |
| W1 | docs/specs/iphone-workout.md | [every-kind-written-by-the-app](v2/cases/every-kind-written-by-the-app.json), [w1-superset-round-undo-retry](v2/cases/w1-superset-round-undo-retry.json), [program-regeneration](v2/cases/program-regeneration.json), [recommendations-next-goals](v2/cases/recommendations-next-goals.json) |
| W2 | docs/specs/iphone-workout.md | [w2-workout-timing-pause-resume](v2/cases/w2-workout-timing-pause-resume.json), [w4-clocks-dst-and-midnight](v2/cases/w4-clocks-dst-and-midnight.json) |
| W3 | docs/specs/iphone-workout.md | [w3-quick-swap-give-back-discard](v2/cases/w3-quick-swap-give-back-discard.json), [one-off-days](v2/cases/one-off-days.json) |
| W4 | docs/specs/iphone-workout.md | [tombstones-and-deletions](v2/cases/tombstones-and-deletions.json), [w4-finish-early-twice-midnight-edit-delete](v2/cases/w4-finish-early-twice-midnight-edit-delete.json), [w4-clocks-dst-and-midnight](v2/cases/w4-clocks-dst-and-midnight.json) |
| B1 | docs/specs/iphone-transfer-sync.md | [every-kind-written-by-the-app](v2/cases/every-kind-written-by-the-app.json), [backup-phone-v1](v2/cases/backup-phone-v1.json), [backup-server-v1](v2/cases/backup-server-v1.json), [backup-merge-restore](v2/cases/backup-merge-restore.json) |
| B2 | docs/specs/iphone-transfer-sync.md | [malformed-records](v2/cases/malformed-records.json), [malformed-backup-files](v2/cases/malformed-backup-files.json) |
| B3 | docs/specs/iphone-transfer-sync.md | [backup-server-v1](v2/cases/backup-server-v1.json), [backup-merge-restore](v2/cases/backup-merge-restore.json) |
| B4 | docs/specs/iphone-transfer-sync.md | [registry-kinds-and-slot-ids](v2/cases/registry-kinds-and-slot-ids.json), [program-export-import](v2/cases/program-export-import.json) |
| S1 | docs/specs/iphone-transfer-sync.md | [registry-kinds-and-slot-ids](v2/cases/registry-kinds-and-slot-ids.json) |
| S2 | docs/specs/iphone-transfer-sync.md | [malformed-records](v2/cases/malformed-records.json), [backup-server-v1](v2/cases/backup-server-v1.json) |
| S3 | docs/specs/iphone-transfer-sync.md | deferred: first-load staging and resume: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 |
| S4 | docs/specs/iphone-transfer-sync.md | deferred: suspended network steps across space switches: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 |
| S5 | docs/specs/iphone-transfer-sync.md | deferred: authentication and revocation: needs real test identities (#120, #122) |
| apple | e2e/apple.spec.ts | deferred: Sign in with Apple: authentication only. See AppleSignInTests and AccountSyncTests. |
| assign | e2e/assign.spec.ts | deferred: trainer assignment: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 (#122) |
| backup | e2e/backup.spec.ts | [backup-phone-v1](v2/cases/backup-phone-v1.json), [backup-server-v1](v2/cases/backup-server-v1.json), [backup-merge-restore](v2/cases/backup-merge-restore.json) |
| body-map | e2e/body-map.spec.ts | deferred: screen behaviour only (no rule in src/domain or src/db to freeze); #121 covers it with XCUITest |
| body | e2e/body.spec.ts | [every-kind-written-by-the-app](v2/cases/every-kind-written-by-the-app.json), [tombstones-and-deletions](v2/cases/tombstones-and-deletions.json) |
| clients | e2e/clients.spec.ts | deferred: client overview: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 (#122) |
| delete-program | e2e/delete-program.spec.ts | [tombstones-and-deletions](v2/cases/tombstones-and-deletions.json), [program-states](v2/cases/program-states.json) |
| edit-workout | e2e/edit-workout.spec.ts | [program-regeneration](v2/cases/program-regeneration.json), [w4-finish-early-twice-midnight-edit-delete](v2/cases/w4-finish-early-twice-midnight-edit-delete.json), [w4-clocks-dst-and-midnight](v2/cases/w4-clocks-dst-and-midnight.json) |
| google | e2e/google.spec.ts | deferred: Google sign-in: authentication only (#120) |
| gym-floor | e2e/gym-floor.spec.ts | [per-side-sets](v2/cases/per-side-sets.json) |
| history | e2e/history.spec.ts | [per-side-sets](v2/cases/per-side-sets.json), [set-types](v2/cases/set-types.json), [recommendations-next-goals](v2/cases/recommendations-next-goals.json), [w4-finish-early-twice-midnight-edit-delete](v2/cases/w4-finish-early-twice-midnight-edit-delete.json), [w4-clocks-dst-and-midnight](v2/cases/w4-clocks-dst-and-midnight.json) |
| howto | e2e/howto.spec.ts | deferred: exercise how-tos and demos: screen behaviour only (no rule in src/domain or src/db to freeze); #121 covers it with XCUITest |
| iphone-verification | e2e/iphone-verification.spec.ts | deferred: Hosted email verification uses WebKit and a one-time challenge. See AccountSyncTests and the isolated sign-in checks in #120. |
| keep-both-copies | e2e/keep-both-copies.spec.ts | deferred: Blocked goal recovery needs two replicas and an interrupted first load. See src/sync/keep-both-copies.test.ts and the S3/S4 iPhone checks in #120. |
| large-text | e2e/large-text.spec.ts | deferred: text at 200%: screen behaviour only (no rule in src/domain or src/db to freeze); #121 covers it with XCUITest |
| library | e2e/library.spec.ts | deferred: exercise library search: screen behaviour only (no rule in src/domain or src/db to freeze); #121 covers it with XCUITest |
| library-reports | e2e/library-reports.spec.ts | deferred: reporting and withdrawing a shared exercise: screen behaviour only (no rule in src/domain or src/db to freeze); #121 covers it with XCUITest (withdrawing is web only) |
| loading-space | e2e/loading-space.spec.ts | deferred: first load: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 (S3) |
| log-workout | e2e/log-workout.spec.ts | [set-types](v2/cases/set-types.json), [w1-superset-round-undo-retry](v2/cases/w1-superset-round-undo-retry.json), [recommendations-next-goals](v2/cases/recommendations-next-goals.json), [w2-workout-timing-pause-resume](v2/cases/w2-workout-timing-pause-resume.json), [w3-quick-swap-give-back-discard](v2/cases/w3-quick-swap-give-back-discard.json), [w4-finish-early-twice-midnight-edit-delete](v2/cases/w4-finish-early-twice-midnight-edit-delete.json), [one-off-days](v2/cases/one-off-days.json) |
| new-program | e2e/new-program.spec.ts | [w1-superset-round-undo-retry](v2/cases/w1-superset-round-undo-retry.json), [program-regeneration](v2/cases/program-regeneration.json), [program-states](v2/cases/program-states.json), [recommendations-next-goals](v2/cases/recommendations-next-goals.json), [program-export-import](v2/cases/program-export-import.json) |
| notes | e2e/notes.spec.ts | [every-kind-written-by-the-app](v2/cases/every-kind-written-by-the-app.json), [tombstones-and-deletions](v2/cases/tombstones-and-deletions.json), [w3-quick-swap-give-back-discard](v2/cases/w3-quick-swap-give-back-discard.json) |
| one-off | e2e/one-off.spec.ts | [w3-quick-swap-give-back-discard](v2/cases/w3-quick-swap-give-back-discard.json), [one-off-days](v2/cases/one-off-days.json) |
| per-side | e2e/per-side.spec.ts | [per-side-sets](v2/cases/per-side-sets.json) |
| refused | e2e/refused.spec.ts | [malformed-records](v2/cases/malformed-records.json) |
| restore-program | e2e/restore-program.spec.ts | [tombstones-and-deletions](v2/cases/tombstones-and-deletions.json), [program-export-import](v2/cases/program-export-import.json) |
| restore | e2e/restore.spec.ts | [backup-merge-restore](v2/cases/backup-merge-restore.json), [malformed-backup-files](v2/cases/malformed-backup-files.json) |
| set-types | e2e/set-types.spec.ts | [set-types](v2/cases/set-types.json) |
| several-programs | e2e/several-programs.spec.ts | [program-states](v2/cases/program-states.json) |
| superset | e2e/superset.spec.ts | [w1-superset-round-undo-retry](v2/cases/w1-superset-round-undo-retry.json), [one-off-days](v2/cases/one-off-days.json) |
| switch | e2e/switch.spec.ts | [w2-workout-timing-pause-resume](v2/cases/w2-workout-timing-pause-resume.json) |
| sync | e2e/sync.spec.ts | deferred: live sync: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 |
| skip-workout | e2e/skip-workout.spec.ts | deferred: Whole-day skip and reversal need new replay actions. Web workout tests cover the rules pending #121. |
| templates | e2e/templates.spec.ts | deferred: Catalog selection and one-off templates need new replay inputs. Web template tests cover the rules pending #121. |
| timers | e2e/timers.spec.ts | [every-kind-written-by-the-app](v2/cases/every-kind-written-by-the-app.json), [tombstones-and-deletions](v2/cases/tombstones-and-deletions.json), [w2-workout-timing-pause-resume](v2/cases/w2-workout-timing-pause-resume.json) |
| trainer | e2e/trainer.spec.ts | deferred: trainer workflow: needs a server and two clients; covered by src/sync/*.test.ts against the real schema in PGlite and by #120 (#122) |
| local/goal-review | e2e/local/goal-review.spec.ts | deferred: interactive conflict choices need the S4 restored-goals replay and native UI (#120) |
| local/new-week | e2e/local/new-week.spec.ts | [program-regeneration](v2/cases/program-regeneration.json) |
| local/nudge | e2e/local/nudge.spec.ts | [backup-phone-v1](v2/cases/backup-phone-v1.json) |
| local/update | e2e/local/update.spec.ts | deferred: service-worker update: replaced by an installed-app upgrade on iPhone (#123) |

| Case | Zone | Steps | Ids drawn | Kinds left (rows) |
| --- | --- | --- | --- | --- |
| [registry-kinds-and-slot-ids](v2/cases/registry-kinds-and-slot-ids.json) | UTC | 15 | 0 | none (checks only) |
| [every-kind-written-by-the-app](v2/cases/every-kind-written-by-the-app.json) | Pacific/Auckland | 14 | 16 | programs 1, days 2, exercises 5, setPlans 39, setLogs 6, exerciseNotes 1, noteReplies 1, workouts 1, programStates 1, bodyEntries 1, accountSettings 1, timers 1, checkIns 1 |
| [malformed-records](v2/cases/malformed-records.json) | UTC | 280 | 0 | none (checks only) |
| [tombstones-and-deletions](v2/cases/tombstones-and-deletions.json) | Europe/Madrid | 30 | 17 | programs 1, days 3, exercises 5, setPlans 39, setLogs 6, exerciseNotes 1, workouts 1, programStates 1, bodyEntries 2, timers 1, checkIns 1 |
| [per-side-sets](v2/cases/per-side-sets.json) | UTC | 31 | 10 | programs 1, days 1, exercises 5, setPlans 7, setLogs 3 |
| [set-types](v2/cases/set-types.json) | Europe/Paris | 31 | 10 | programs 1, days 1, exercises 2, setPlans 12, setLogs 6 |
| [w1-superset-round-undo-retry](v2/cases/w1-superset-round-undo-retry.json) | America/Chicago | 28 | 14 | programs 1, days 2, exercises 3, setPlans 14, setLogs 5, workouts 1, programStates 1 |
| [program-regeneration](v2/cases/program-regeneration.json) | Europe/Berlin | 27 | 14 | programs 1, days 2, exercises 6, setPlans 95, setLogs 4, programStates 1 |
| [program-states](v2/cases/program-states.json) | America/Los_Angeles | 19 | 18 | programs 4, days 4, exercises 10, setPlans 78, programStates 4 |
| [recommendations-next-goals](v2/cases/recommendations-next-goals.json) | Australia/Sydney | 38 | 48 | programs 5, days 8, exercises 22, setPlans 151, setLogs 13, programStates 1 |
| [w2-workout-timing-pause-resume](v2/cases/w2-workout-timing-pause-resume.json) | America/New_York | 22 | 23 | programs 1, days 2, exercises 5, setPlans 39, setLogs 13, workouts 2, programStates 1 |
| [w3-quick-swap-give-back-discard](v2/cases/w3-quick-swap-give-back-discard.json) | Europe/London | 34 | 25 | programs 2, days 3, exercises 10, setPlans 48, setLogs 10, exerciseNotes 1, workouts 1, programStates 1 |
| [w4-finish-early-twice-midnight-edit-delete](v2/cases/w4-finish-early-twice-midnight-edit-delete.json) | America/New_York | 17 | 15 | programs 1, days 2, exercises 5, setPlans 39, setLogs 6, workouts 1, programStates 1 |
| [w4-clocks-dst-and-midnight](v2/cases/w4-clocks-dst-and-midnight.json) | America/New_York | 25 | 23 | programs 1, days 2, exercises 5, setPlans 39, setLogs 13, workouts 2, programStates 1 |
| [one-off-days](v2/cases/one-off-days.json) | Asia/Kolkata | 16 | 18 | programs 1, days 2, exercises 4, setPlans 8, setLogs 8, workouts 2 |
| [backup-phone-v1](v2/cases/backup-phone-v1.json) | America/Denver | 29 | 16 | programs 2, days 2, exercises 5, setPlans 39, setLogs 6, workouts 1, programStates 1, bodyEntries 1, accountSettings 1 |
| [backup-server-v1](v2/cases/backup-server-v1.json) | Europe/Dublin | 15 | 9 | programs 1, days 2, exercises 5, setPlans 39, setLogs 1, programStates 1, accountSettings 1 |
| [backup-merge-restore](v2/cases/backup-merge-restore.json) | America/Toronto | 45 | 10 | programs 2, days 2, exercises 5, setPlans 39, setLogs 2, programStates 1, bodyEntries 2 |
| [program-export-import](v2/cases/program-export-import.json) | Asia/Tokyo | 27 | 67 | programs 4, days 8, exercises 20, setPlans 160, setLogs 28, exerciseNotes 3, noteReplies 3, workouts 3, programStates 1 |
| [malformed-backup-files](v2/cases/malformed-backup-files.json) | UTC | 16 | 0 | none (checks only) |
<!-- journeys:end -->
