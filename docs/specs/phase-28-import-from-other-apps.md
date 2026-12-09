# phase 28: import from other apps

## goal
Someone coming from Strong or Hevy has years of training in that app. Today they start here with
an empty progress tab, no records to beat and no "last 185 × 5" while writing a program. This
phase reads the CSV those apps export and adds every workout in it to the shown space as a
finished one-off workout, so progress charts, PRs, the calendar, streaks and the history used
when writing programs (phase 14) all start from the lifter's real past. The file is read on the
phone and never uploaded. A preview shows what will be added before anything is written,
importing the same file twice adds nothing, and one undo takes the whole import back.

## scope
in:
- reading the CSV exports of **Strong** and **Hevy** (both layouts of each, see "the files"),
  on the phone, with no new dependency.
- each imported workout becomes a **one-off workout** (`src/domain/oneOff.ts`): a day of the
  space's hidden `one-offs` program, its exercises, a set plan and a done set log per set, and a
  finished `Workout` with the file's start and length.
- matching the file's exercise names to the catalog (`src/domain/library.ts`) so history lands
  under the same key as sets logged here (`historyKey`): exact name or alias, the apps' "Name
  (Equipment)" pattern, a short hand-written table, else kept as named; the lifter can change any
  match in the preview, and choices are remembered on the phone.
- units from the file (header or column), else asked; weights stored in the file's unit, never
  converted (history converts when it reads, `buildHistories` in `src/domain/stats.ts`).
- set types (warm-up, drop, failure), RPE, set and exercise notes, workout notes, superset groups
  (Hevy) and workout length, as far as the model holds them (see "mapping").
- deduplication: deterministic ids per imported workout, so re-importing skips what's there;
  a "looks like you logged it here too" check against workouts already in the space.
- a preview/confirm sheet, one undo toast for the whole import, and "remove" per import later.
- entry points: account screen, the progress tab's empty state, and `.csv` in the existing
  "import file" picker.

out (non-goals):
- importing routines/templates from these apps as programs (their CSV has none; Hevy's routines
  need its paid API).
- other apps' formats beyond a **FitNotes** stretch slice; **Jefit** only if asked (see open
  question 8); Fitbod, StrongLifts, Apple Health and Google Fit (the last two are wearables
  data, a stated non-goal).
- body measurements and body weight from these apps (separate export files; could feed phases 7
  and 22 later, open question 9).
- updating a workout that was edited in the other app after it was imported (skipped as already
  here; open question 4).
- a live connection to any app's API, or exporting to their formats.
- distance as a measured value (the model has none): kept as text in the set's note.
- assisted-exercise semantics (Strong's "Pull Up (Assisted)" weight is help, not load): imported
  as plain weight under its own name.

## user stories
- as a lifter switching from Strong, I export my data there, open account → import from another
  app, pick the file, see "412 workouts · Mar 2022 – Nov 2026", and tap import.
- as a lifter, my progress tab then shows bench press with four years of history, and my next
  heavy set here gets a PR toast only if it beats what I did in Strong.
- as a lifter, I see "Bench Press (Barbell) → bench press" in the preview and can change a match
  that's wrong, or keep an exercise under the name it had.
- as a lifter who imported last month and exports again, importing the new file adds only the
  workouts since then.
- as a lifter who imported the wrong file, I tap undo on the toast, or later remove that import
  from the account screen.
- as a client, I import my Hevy history into my trainer's space; the sheet tells me my trainer
  will see it, and my trainer sees my real starting weights when writing my program.
- as a trainer onboarding a client who emailed me their Strong export, I import it into their
  space from the clients' space I'm showing.

## the files
Researched December 2026. Neither app publishes a format spec; what follows comes from open-source
importers that read real exports (see sources) and agrees across them. The headers differ by
platform and app version, so the readers go **by header name, never by column position**, and the
first slice is checked once against a real export (kept in `local-assets/`, never committed;
tests use synthetic fixtures written to these headers).

### Strong (one row per set)
| variant | header |
|---|---|
| older / iOS, comma | `Date,Workout Name,Duration,Exercise Name,Set Order,Weight,Reps,Distance,Seconds,Notes,Workout Notes,RPE` |
| newer / Android, semicolon | `Date;Workout Name;Duration (sec);Exercise Name;Set Order;Weight (kg);Reps;Distance (m);Seconds;Notes;Workout Notes;RPE` (`Weight (lbs)` when set to pounds) |
| some versions | an extra `Weight Unit` column (`kg` / `lbs`) |

- delimiter: `,` on iOS and `;` on Android: pick the one that splits the header into more fields.
- `Date`: the workout's **start**, local wall time, no zone: `2024-08-01 18:23:30`, repeated on every
  row of the workout. A workout is the rows sharing `Date` + `Workout Name`.
- `Duration`: the workout's length, `"1h 5m"`, `"45m"`, `"1h 5m 30s"`; `Duration (sec)`: seconds.
- `Set Order`: `1`, `2`, … or `W` (warm-up), `D` (drop), `F` (failure). Rows whose Set Order is
  `Rest Timer` or `Note` aren't sets: skipped (a `Note` row's text joins the exercise note).
- `Weight`: number, empty for bodyweight; unit from `Weight (kg)`/`Weight (lbs)`, else `Weight
  Unit`, else unknown (asked). `Reps`, `Seconds`, `Distance` (unit from `Distance (m)`, else
  unknown → written as a plain number in the note), `RPE` (may be empty).
- `Notes`: the exercise's note in that workout (repeated per set, or only on some rows);
  `Workout Notes`: the workout's.
- only completed sets are exported.

### Hevy (one row per set)
`title,start_time,end_time,description,exercise_title,superset_id,exercise_notes,set_index,set_type,weight_kg,reps,distance_km,duration_seconds,rpe`
- `weight_lbs` instead of `weight_kg`, and `distance_miles` instead of `distance_km`, when the
  account uses imperial units: the header names the unit.
- `start_time` / `end_time`: localized text, e.g. `22 Dec 2025, 08:00`; the month is in the app's
  language (`21 août 2024, 18:00`). English, French, German, Spanish, Portuguese, Italian and Dutch
  month words are read; anything else stops with a clear error naming the value and row.
- a workout is the rows sharing `start_time` + `title`; `description` is the workout's note.
- `set_index`: 0-based order; `set_type`: `normal`, `warmup`, `dropset`, `failure`.
- `superset_id`: a number shared by exercises done as one superset in that workout; empty = none.
- `exercise_notes`, `description`: a line break is written as the two characters `\n`.
- names carry equipment in parentheses: `Leg Press (Machine)`, `Bench Press (Barbell)`.
- export path: Profile → Settings → Export & Import Data → Export Data → Export Workouts.

### FitNotes (stretch, slice 4)
- Android: `Date,Exercise,Category,Weight,Weight Unit,Reps,Distance,Distance Unit,Time,Comment`
- iOS (FitNotes 2): `Date,Exercise,Category,Weight (kg),Weight (lbs),Reps,Distance,Distance Unit,Time,Notes,Kind`
- `Date` is a day only (`2014-08-03`): every set of that day is one workout, started at local
  noon, no length. `Time` is a set's own time, `0:01:30`. Names can hold an unescaped `"` (`Step
  Ups 16"`): the CSV reader takes a quote that doesn't open a field as text.

### Jefit (open question 8)
Not one table: a file with sections (`### WORKOUT SESSIONS ###`, `### EXERCISE LOGS ###`, …),
each with its own header. Exercise logs have `ename`, `mydate`, `belongsession` and a `logs` cell
like `135x8,155x6`; sessions have a Unix `starttime` and `total_time`. A reader is a separate
piece of work; not in this phase unless the owner wants it.

## where imported history lands (decision)
**As finished one-off workouts**, one per workout in the file, in the shown space.

Why, against the alternative of an "imported program" per file (each workout a day, ended):
- **clients can do it.** In a trainer's space a client may only create the `one-offs` program
  and its days (`supabase/schema.sql` ~line 889 and ~line 934): an imported program would be
  refused on push. A client bringing their history to their trainer is the main case.
- **it already feeds everything.** Progress, records, the PR toast and the history panel read
  logs by exercise name across all programs (`buildHistories`, `historyKey`); the calendar and
  streak read `Workout` rows (`trainingByDay` in `src/domain/calendar.ts`, `weekStreak`) and
  already label one-offs. One-off days already have one exercise record per day, which is what
  `buildHistories` needs to make one session per workout (it groups by `exerciseId|week`).
- **nothing to hide.** The `one-offs` program never shows in program lists, has no state, never
  ends or regenerates goals that matter, and has no "week" to invent. An imported program would
  sit in "past programs" with hundreds of days in its editor and week numbers that mean nothing.
- **"start like an earlier one"** (`pastOneOffs`, `startOneOff` in `src/db/oneOff.ts`) works on
  imported workouts for free: aim at last time's heaviest weight.

Cost: one-offs have no grouping of their own, so "remove this import" needs a marker on the day
(`Day.source`, below).

## mapping
Per workout in the file (all in `ONE_OFF_WEEK` = 1, like every one-off):

| file | becomes |
|---|---|
| workout (start + name) | a `Day` of `one-offs`: `name` = the file's workout name (trimmed to `LIMITS.name`, "workout" if empty), `type` `cardio` if every exercise is time-only with a distance, else `strength`, `notes` = workout notes, `source` = `{ app, importId }` |
| start, length | a `Workout`: `startedAt` = start (local wall time read in the phone's zone), `endedAt` = start + length, `activeMs` = length (no pauses known). No length (FitNotes, empty `Duration`): `endedAt = startedAt`, `activeMs = 0`. A length outside `0 … 7 days` (the `workouts` check) is treated as none. |
| exercise in that workout | one `Exercise` per distinct (matched) name in the workout, in file order; rows of the same name that aren't next to each other are merged, sets kept in order |
| set | a `SetPlan` (`planIdFor(exerciseId, 1, n)`) whose goals are what was done, no override, and a `SetLog` with `done: true` |
| Hevy `superset_id` | the same fresh `supersetId` on that workout's exercises with that number (only if they end up next to each other, as `superset.ts` requires; otherwise dropped) |

exercise fields:
- `name`: the matched catalog name, or the file's name as is (see "names").
- `metric`: the catalog entry's, if the sets fit it (`weight_reps` needs a weight on some set;
  `reps_only` none; `time` seconds); otherwise from the sets: any weight > 0 → `weight_reps`;
  seconds and no reps → `time`; reps only → `reps_only`. A match whose metric doesn't fit is
  kept under the catalog name only if the lifter confirms (it would file under a different
  history key, see edge cases).
- `repRange`: from the work sets, `"8-12"` / `"10"` for reps, `"30s-60s"` / `"45s"` for time
  (`parseRepRange` formats); `defaultSets`: the number of sets.
- `progression`: `{ type: 'none', increment: 5 lb | 2.5 kg, unit }`; `restSeconds`: 90 (the
  exercise form's default, `ExerciseForm.tsx:24`); `weekSetCounts: {}`; `activeFromWeek: 1`.
- `startWeight`: the first set's weight (what "start like this" copies if nothing is done).
- `perSide`, `bar`: unset (guessed from the name, as today).

set fields:
- `actualWeight` / `goalWeight`: as in the file, in the file's unit (rounded to 0.01). Empty or 0
  → none. Negative (some apps' assisted sets) → none, counted in "not kept".
- `actualReps` / `goalReps`: rounded to a whole number; `actualTime` / `goalTime`: seconds.
- `date`: the workout's start + the set's position × 1 s, so sets keep their order
  (`buildHistories` sorts by `date`) and all fall inside the workout.
- set type: with phase 25, `SetLog.type` = `warmup | drop | failure` (Strong `W`/`D`/`F`, Hevy
  `warmup`/`dropset`/`failure`). Before phase 25: warm-up sets are **left out** by default (they'd
  become the "top set" and inflate volume), with a preview checkbox "include warm-up sets";
  drop and failure sets import as normal sets.
- RPE: with phase 21, `SetLog.rpe`, rounded to the nearest half and kept only in 1–10 (the
  phase 21 check). Before phase 21: not kept, counted in "not kept" (open question 3).
- `note`: the set's own note, if the file has one per set; distance as text (`"3.2 km"`, `"2 mi"`,
  `"400 m"`); joined with " · ", trimmed to 1000 (the `setLogs` check).

notes:
- an exercise's note in that workout → a workout note, `ExerciseNote` with id
  `exerciseNoteIdFor(exerciseId, 1)`, trimmed to `LIMITS.exerciseNote`. Strong repeats it per set
  row: the distinct texts, in order, joined by a newline. Hevy's `\n` → a real line break.
- in a client's space shown by the trainer, workout notes are refused by the server (only the
  client writes them, `schema.sql` ~line 950): they're left out, and the sheet says so.
- the workout's note → `Day.notes` (trimmed to `LIMITS.notes`).

### names
`matchName(fileName, entries, remembered): Match` (pure), first hit wins:
1. **remembered**: a choice the lifter made for this exact file name before (per app).
2. **exact**: `findInLibrary(name, mergeLibrary(shared))` — name or alias, case and spacing
   ignored ("Plank", "Pull Up" is an alias of pull-up).
3. **"Name (Equipment)"**: split `Bench Press (Barbell)` into base and qualifier. The qualifier
   maps to the library's equipment words (`Barbell` → barbell, `Dumbbell` → dumbbell, `Cable`,
   `Cable - Straight Bar`, `Cable - Rope` → cable, `Machine` / `Smith Machine` → machine,
   `Kettlebell`, `Band`, `Bodyweight` → none). Try `"<equipment> <base>"` and then `"<base>"`,
   each compared with `looseKey` (`src/domain/catalog.ts`) against every entry's name, aliases and
   equipment-prefixed name (the same comparison `importedEntries` uses). `<base>` alone only
   matches an entry whose `equipment` includes the qualifier, so "Curl (Machine)" doesn't land on
   dumbbell curls. Qualifiers that change the exercise (`Assisted`, `Weighted`, `Single Arm`)
   aren't stripped.
4. **table**: `APP_NAMES` in `src/import/history/names.ts`, a short hand-written map for the
   common names whose words differ, e.g. (to be checked against the real export in slice 1):

   | file name | catalog |
   |---|---|
   | Squat (Barbell) | back squat |
   | Bench Press (Barbell) | bench press |
   | Deadlift (Barbell) | deadlift |
   | Overhead Press (Barbell) | overhead press |
   | Bent Over Row (Barbell) | barbell row |
   | Seated Row (Cable) / Seated Cable Row - V Grip (Cable) | seated cable row |
   | Lat Pulldown (Cable) | lat pulldown |
   | Bicep Curl (Dumbbell) | bicep curl |
   | Triceps Pushdown (Cable - Straight Bar) | tricep pushdown |
   | Lying Leg Curl (Machine) | leg curl |
   | Romanian Deadlift (Barbell) | romanian deadlift |
   | Hip Thrust (Barbell) | hip thrust |
   | Running (Treadmill) / Treadmill | treadmill |
   | Rowing (Machine) | rowing machine |

   A unit test checks every target is a `BUILT_IN` name with the metric the app logs it with.
5. **kept as named**: the file's name, tidied (`tidyName`). Its history is its own until the
   lifter picks a match.

Every match is shown in the preview and can be changed; a change applies to that name in every
workout of the file. Changes are remembered in the local `settings` table under
`import.names.<app>` (JSON: file name → catalog name or `null` for "keep"), so the next import of
a newer export matches the same way. Local only: they're a convenience, not data (open question 6).

### units
- weight unit: from the header (`Weight (kg)`, `weight_lbs`, …) or a `Weight Unit` column (per row:
  an exercise takes its rows' unit; mixed rows within one exercise use the first row's unit and
  convert the rest with `convert`, rounded to 0.01). Unknown (Strong's plain `Weight`): the
  preview asks "Strong was set to: lb · kg", preselected with the account's unit (`AccountSettings.unit`).
- distance unit: from the header (`Distance (m)`, `distance_km`, `distance_miles`) or `Distance
  Unit`; unknown → the number alone in the note.
- weights are stored as the file has them; history and the PR toast already convert between an
  exercise's unit and the history's (`buildHistories`, `weightIn`).

## dedupe and undo
**ids.** Each imported workout's records get ids derived from the workout, like set plans
(`planIdFor`), so the same workout always makes the same records:
- `key = <app>|<start wall time, YYYY-MM-DDTHH:mm:ss>|<workout name, libraryKey'd>`
  (wall time, not epoch: the same file imported in another time zone is the same workout).
- day id `imp-<app>-<hash(key)>`, where `hash` is FNV-1a 64-bit in base 36 (pure, sync, 13 chars).
- exercise `<dayId>:e<n>` (n = position in the workout), set plan `planIdFor(exerciseId, 1, s)`,
  set log `<planId>:log`, workout `<dayId>:workout`; note `exerciseNoteIdFor(exerciseId, 1)`.
  All well under `LIMITS.id` (100).

Two phones in one space importing the same file make the same records: sync merges them.

**re-import.** Planning looks each workout's day id up locally:
- live → "already here", skipped.
- soft-deleted (removed earlier, or undone) → "removed earlier", skipped unless the lifter ticks
  "bring them back"; then all of that workout's records are written fresh (new `updatedAt`, no
  `deletedAt`), so the restore wins on every phone.
- missing → new.

**looks logged here already.** A new workout whose local day already has a finished workout or
done sets in this space (any program, or another import) training at least half of its
exercises (by `historyKey`) is listed as "looks like you logged it here too", **skipped by
default**, with "import them anyway". This catches the weeks someone logged in both apps while
switching, and a Hevy export that contains workouts Hevy itself imported from Strong.

**undo.** The whole import runs in one `withUndo` (`src/ui/toast.ts:60`, `undoable` in
`src/db/undo.ts`): toast "imported 412 workouts from Strong · undo". Undo soft-deletes the
rows it created and restores the ones it brought back, as edits that sync.

**remove later.** Every day of one import shares `Day.source.importId`. Account → import shows
one row per import (app, count, date, from `Day.source`); "remove" soft-deletes those days and
their exercises, set plans, set logs, workout notes and workouts, in one `withUndo`. Re-importing
afterwards offers them as "removed earlier".

## data model
No new record kind, no Dexie version bump, no migration, no server change. One optional field
on an existing kind; everything else is records the app already writes for one-offs.

`src/domain/types.ts`
```ts
export type SourceApp = 'strong' | 'hevy' | 'fitnotes';
interface Day { …; /** Set on a one-off made by importing another app's export (phase 28). */
  source?: { app: SourceApp; /** Shared by every day of one import, to remove it. */ importId: ID } }
```

validation (`src/domain/kinds.ts`, days): `opt(d['source'], (v) => isObj(v) && oneOf(v['app'],
SOURCE_APPS) && id(v['importId']))`. `validate.ts` doesn't reject unknown fields, so an older
phone stores and passes the field along unchanged.

local setting (not synced): `import.names.<app>` (remembered name choices).

record counts: an import writes about 2 records per set plus ~2 per exercise and 2 per workout.
Four years at 4 workouts a week, 6 exercises × 4 sets is ~800 workouts, ~19k sets, **~44k
records**. The server caps a space at **100,000 records** (`schema.sql` ~line 929, deleted rows
included). The preview shows the estimate against the room left (local count of this space's
rows as a stand-in for the server's) and refuses an import that would leave under 10,000, with a
"from" filter to import less (open question 2).

## server (supabase/schema.sql)
No change. Checked:
- a client may create the `one-offs` program and its days, and write exercises, set plans, set
  logs, workouts and workout notes (`push_records`, ~lines 884–943).
- a trainer may write all of these into a client's space except workout notes (~line 950): the
  import leaves notes out there.
- the server doesn't check record shapes, so `Day.source` needs nothing.
- pushes go 400 rows at a time (`PUSH_BATCH`, `src/sync/replicator.ts:129`): 44k rows is ~110
  pushes, a minute or two; the storage line (phase 24) shows them as waiting meanwhile.

## domain logic
All pure, under `src/import/history/`, loaded on demand like the xlsx reader (`programs.tsx:530`).

`csv.ts`
- `parseCsv(text): string[][]`: RFC 4180 (quoted fields, `""`, CR/LF/CRLF, newlines inside
  quotes), strips a UTF-8 BOM, picks `,` or `;` by which splits the header into more fields; a
  `"` that doesn't start a field is text (FitNotes). Caps: 20 MB, 300,000 rows, 64 columns.

`formats.ts`
```ts
export interface ImportedSet { weight?: number; reps?: number; seconds?: number;
  distance?: { value: number; unit?: 'm' | 'km' | 'mi' }; type?: 'warmup' | 'drop' | 'failure';
  rpe?: number; note?: string }
export interface ImportedExercise { name: string; unit?: Unit; sets: ImportedSet[]; note?: string; superset?: string }
export interface ImportedWorkout { app: SourceApp; /** Local wall time, YYYY-MM-DDTHH:mm:ss. */ start: string;
  name: string; seconds?: number; note?: string; exercises: ImportedExercise[] }
export interface ReadFile { app: SourceApp; workouts: ImportedWorkout[]; unitKnown: boolean;
  /** Rows not read, by reason: rest timer, note row, no exercise name, bad number… */ skipped: Record<string, number> }
export function detectApp(header: string[]): SourceApp | undefined;
export function readExport(rows: string[][]): ReadFile; // throws HistoryImportError with a message for the sheet
```
- `detectApp`: Hevy if the header has `exercise_title` and `set_index`; Strong if `Exercise Name`
  and `Set Order`; FitNotes if `Exercise` and `Category`. Headers compared lower-cased, trimmed.
- `parseDuration("1h 5m 30s" | "45m" | "3900" | "01:05:00")` → seconds.
- `parseWhen(text)` → wall time string or undefined: ISO date-time, ISO date (→ 12:00), and
  `D Mon YYYY, HH:mm` with the month words listed above.

`names.ts`: `APP_NAMES`, `splitQualifier`, `matchName` (see "names").

`plan.ts`
```ts
export interface ImportOptions { unit: Unit; since?: string; warmups: boolean; notes: boolean;
  bringBack: boolean; anyway: boolean; names: Map<string, string | null>; asTrainerInClientSpace: boolean;
  setTypes: boolean /* phase 25 shipped */; rpe: boolean /* phase 21 shipped */ }
export interface ImportPlan { put: { kind: RecordKind; row: BaseRecord }[];
  counts: { workouts: number; sets: number; records: number; alreadyHere: number; removedEarlier: number;
    looksLogged: number; notKept: Record<string, number> }; range?: [string, string] }
export function planHistoryImport(file: ReadFile, local: LocalFacts, o: ImportOptions, t: { now: number; importId: ID }): ImportPlan;
```
`LocalFacts` is what planning reads from the phone: which import day ids exist (live or
deleted), and per local day the history keys already trained. Every row in `put` passes
`isValidRecord` (asserted in tests), the same rule as sync and program import.

`src/db/historyImport.ts`
- `localFacts(): Promise<LocalFacts>`.
- `applyHistoryImport(plan): Promise<number>`: in one `tx`, `ensureOneOffsProgram` (exported
  from `src/db/oneOff.ts`, puts back a deleted `one-offs` program), then `bulkPut` per kind.
  Run inside `withUndo` by the sheet.
- `imports(): Promise<{ importId; app; workouts; at }[]>` and `removeImport(importId)`.

## ux
All at 390px, thumb zone, theme tokens only, one sheet level.

**account** (`src/ui/screens/Sync.tsx`, after the backup section, line 53): a section "import"
with "import from Strong or Hevy" (`Button`) and a hidden file input `accept=".csv,text/csv"`.
Under it, one row per earlier import: "Strong · 412 workouts · Dec 9" with a "remove" ghost
button (`withUndo`, toast "removed 412 imported workouts · undo"). Hint text: "your file is read
on this phone; it isn't uploaded."

**progress** (`src/ui/screens/Progress.tsx:95`): the empty state gains a line "used Strong or
Hevy? import your history ›", opening the same picker.

**programs** (`src/ui/components/programs.tsx:562`, `AddProgram`): `accept` adds `.csv`; a
`.csv` opens the history import sheet instead of the program import.

**import sheet** (`src/ui/components/HistoryImport.tsx`, a `BottomSheet`, like `RestoreSheet`
in `Backup.tsx`)
- title "import from Strong" (the detected app); sub "into: <space name>".
- a client in a trainer's space: "your trainer will see these workouts, like the ones you log."
  A trainer in a client's space: "workout notes are left out: in a client's space only they
  write them."
- summary list: "412 workouts · Mar 2022 – Nov 2026 · 9,840 sets"; "already here: 12";
  "removed earlier: 3 [bring them back]"; "looks like you logged it here too: 3 [import anyway]".
- unit `Segmented` "Strong was set to: lb · kg", only when the file doesn't say.
- "from" `Segmented`: all · last 12 months · last 3 months (filters by start).
- exercises row: "38 exercises · 31 matched · 7 kept as named ›". Tapping swaps the sheet's
  content (same level, a "back" link) for the list: each row "Bench Press (Barbell) → bench
  press" (unmatched: "kept as named" in `text-dim`), tap → `LibraryPicker` inline with "keep
  as named" first. Sorted: kept-as-named first, then by set count.
- checkboxes: "warm-up sets" (only before phase 25; off), "notes" (on).
- "not kept" line in `text-dim`, only when non-empty: "RPE on 120 sets · 3 negative weights ·
  14 rest timer rows".
- room: "adds about 31,200 records; this space has room for 64,000." Over the limit: the line in
  `text-miss` and the button disabled with "too big: import less with “from”".
- primary button "import 412 workouts" (disabled "nothing new" when 0); while writing, "importing…".
- errors replace the body, `role="alert"`: "this doesn't look like a Strong or Hevy export: it needs
  their header row", "couldn't read the date “…” on row 1,204", "the file is over 20 MB".

**calendar** (`src/ui/screens/Calendar.tsx:147`): an imported workout's row shows a small
"strong" / "hevy" tag after the day name, from `Day.source` (needs `source` in `TrainingInput`'s
days, `src/domain/calendar.ts:21`).

Nothing changes in logging: still ≤2 taps for a hit set.

## edge cases
1. **metric mismatch**: Strong "Pull Up" logged with added weight. The catalog's pull-up is
   `reps_only`; `historyKey` only merges the same metric, so it would be a separate line. The
   preview shows "pull-up (with weight: kept apart)"; the lifter can pick "weighted pull-up" or
   keep it. Never silently drops the weights.
2. **same exercise twice in one workout**, not adjacent: merged into one exercise, sets in file
   order, so history has one session (two would chart two points on one date).
3. **more than 50 sets** of one exercise in a workout (`LIMITS.sets`): the first 50 kept, the rest
   counted in "not kept".
4. **two workouts at the same minute with the same name**: one key; their rows are one workout.
5. **past midnight**: start 23:40, length 1h → `endedAt` next day; the calendar files it under the
   end day as for any workout (`dayKey(w.endedAt)`).
6. **time zones and DST**: wall times read in the phone's zone. The key uses the wall time, so a
   file re-imported after travelling still dedupes.
7. **localized Hevy dates** in an unlisted language: error naming the value; no partial import.
8. **empty workout** (no sets after skipping rest timers and, before phase 25, warm-ups): not
   imported, counted.
9. **only warm-ups** in an exercise: the exercise is dropped (before phase 25) or kept with
   warm-up sets that don't count (phase 25 rules).
10. **the `one-offs` program was deleted**: `ensureOneOffsProgram` puts it back, as `startOneOff`
    does; otherwise `buildHistories` would hide everything imported.
11. **a workout in progress** on the phone: the import doesn't touch it (different day).
12. **space record cap**: also counts deleted rows, so removing an import doesn't free room on
    the server; the preview's room estimate says "about".
13. **sync conflict**: another phone deletes an imported day while this one brings it back:
    last write wins per record, as everywhere.
14. **big file on an old iPhone**: parsing ~20k rows is well under a second; the write is one
    IndexedDB transaction of ~44k `bulkPut` rows (seconds). Planning runs before the transaction
    (no awaits on non-IndexedDB work inside it, which would end it).
15. **backup** (phase 24): imported records are space records, so they're in backups and
    restores like any one-off.
16. **an exercise name over 200 characters** or empty: trimmed / row skipped.
17. **formula-looking text** (`=SUM(…)` as a note): stored as text; the CSV export already quotes
    it (`csvCell`).

## files to touch
- `src/domain/types.ts`: `SourceApp`, `Day.source`.
- `src/domain/kinds.ts`: days check for `source`.
- `src/import/history/csv.ts` (+ test): CSV reader.
- `src/import/history/formats.ts` (+ test): detection, Strong/Hevy (FitNotes in slice 4) readers,
  `parseDuration`, `parseWhen`.
- `src/import/history/names.ts` (+ test): `APP_NAMES`, `matchName`.
- `src/import/history/plan.ts` (+ test): `planHistoryImport`, ids, dedupe, mapping.
- `src/import/history/fixtures/*.csv`: synthetic files (see tests).
- `src/db/oneOff.ts`: export `ensureOneOffsProgram`.
- `src/db/historyImport.ts` (+ test): `localFacts`, `applyHistoryImport`, `imports`, `removeImport`.
- `src/ui/components/HistoryImport.tsx`: picker + sheet.
- `src/ui/screens/Sync.tsx`: import section and earlier imports.
- `src/ui/screens/Progress.tsx`: empty-state link.
- `src/ui/components/programs.tsx`: `.csv` routes to the sheet.
- `src/domain/calendar.ts`, `src/ui/screens/Calendar.tsx`: source tag.
- `src/legal/privacy.html`: the import sentence.
- `e2e/history-import.spec.ts`.

## tests
All fixtures are synthetic, written by hand to the headers above (a made-up lifter, a few weeks);
nothing from `local-assets/`.
- `strong-ios.csv`: comma, `Duration` as `1h 5m`, plain `Weight` (unit asked), a `W` set, an RPE,
  per-set notes and a workout note, a plank in `Seconds`, a treadmill with `Distance`.
- `strong-android.csv`: semicolon, `Duration (sec)`, `Weight (kg)`, `Distance (m)`, `D` and `F`
  sets, `Rest Timer` and `Note` rows, a quoted note with a comma and a newline.
- `hevy-kg.csv`: `weight_kg`, a superset, `warmup`/`dropset`/`failure`, `\n` in notes, end time.
- `hevy-lbs-fr.csv`: `weight_lbs`, `distance_miles`, French month words, a workout past midnight.
- `fitnotes.csv` (slice 4): date-only, `Weight Unit` per row, `Time` `0:01:30`, `16"` in a name.

unit (vitest):
- csv: quotes, escaped quotes, CRLF, BOM, `;` detection, stray quote, caps.
- formats: each fixture reads to the expected `ImportedWorkout[]`; unknown header → error;
  `parseDuration` and `parseWhen` cases; unknown month → error with the row.
- names: exact, alias, qualifier with and without equipment fit, `Assisted` kept, table targets
  exist in `BUILT_IN` with the right metric, remembered choice wins, `null` = keep.
- plan: ids are stable for the same input and differ across apps; every `put` row passes
  `isValidRecord`; set order by `date`; goals = actuals; units (header, column, asked, mixed);
  warm-ups left out / included / typed (phase 25 flag); RPE kept / not kept (phase 21 flag);
  notes to `ExerciseNote` / `Day.notes` / `SetLog.note`, and none as trainer in a client space;
  supersets only when adjacent; already here / removed earlier / bring back / looks logged here
  (same day, ≥ half the history keys) / import anyway; "from" filter; counts and record estimate.
- stats: after applying a plan to a fake input, `buildHistories` has one session per imported
  workout per exercise, under the catalog key, merged with a native session of "squat";
  `trainingByDay` shows the imported workouts as one-offs; `weekStreak` counts them.
- db: `applyHistoryImport` then undo leaves no live rows; re-plan after apply → all "already
  here"; `removeImport` soft-deletes exactly that import's rows; deleted `one-offs` program is
  put back.

e2e (playwright, 390×844), `history-import.spec.ts`:
- account → import → set `strong-android.csv` → sheet shows the counts and matches → import →
  progress tab lists "bench press" with sessions; calendar shows the workouts with a "strong" tag.
- import the same file again → "already here: N", button "nothing new".
- undo on the toast → progress empty again.
- as a client of a trainer fixture: import `hevy-kg.csv` → the trainer's client view of that
  space shows the history (sync on the PGlite/e2e backend).

## privacy & security
- privacy policy (`src/legal/privacy.html`, "What you enter", line 30): add "and workouts you
  import from another app's export". Nothing new is collected: imported workouts are stored and
  shared exactly like logged ones (with the trainer of the space they're imported into, which the
  sheet says).
- the file is read in the browser and never sent anywhere; only the resulting records sync.
  Remembered name choices stay in this phone's local settings and go on sign-out.
- threats: the file is untrusted input. It's parsed with size, row and column caps; numbers
  are checked (`Number.isFinite`, bounds of `value`); every record goes through `isValidRecord`
  before it's written, so a crafted file can't write anything a synced record couldn't. Text is
  only ever rendered as text (React), and CSV export already neutralises formula prefixes. Ids
  are derived from file content but prefixed and hashed, so a file can't address an existing
  non-import record.
- account deletion already strips a user's set logs to ids (`schema.sql` ~line 384), imported
  ones included.

## glossary (proposed for `GLOSSARY.md`)
- **History import**: workouts from another app's export file added to a space as finished
  one-off workouts, matched to the library by name. Not a program import (no program is made)
  nor a restore (it's not this app's backup). _Avoid_: migration, sync.
- **Source app**: the app an export file came from (Strong, Hevy). Kept on each imported
  workout's day. _Avoid_: provider, origin.
- **Name match**: which library exercise an imported exercise name files under, or none (kept as
  named). _Avoid_: mapping (fine in code), alias (that's the library's).

## open questions
1. Land imports as one-off workouts, not as an "imported program"? **Recommend one-offs** (see
   "where imported history lands"): it's the only shape a client can write to a trainer's space,
   and every reader already treats one-offs as training.
2. The 100,000-record space cap: a long history can take half of it. **Recommend** keeping the
   cap for now with the preview's estimate and "from" filter, and raising it (one constant in
   `schema.sql`) if real imports hit it. Alternative: don't write set plans for imported sets;
   rejected, since `regenerate` on another phone would create them anyway.
3. Ship before phases 21 (RPE) and 25 (set types)? **Recommend after both**: otherwise RPE and set
   types are dropped, and a later re-import can't add them (the workouts are "already here").
   If it ships first, drop them with a count rather than writing "RPE 8" into notes.
4. A workout edited in Strong after it was imported: **recommend skip** (already here). A
   "replace changed ones" option needs a content hash on the day; add it if asked.
5. Let a client import into their trainer's space? **Recommend yes**, with the sheet's notice;
   it's the case that helps the trainer most. Alternative: personal space only.
6. Remember name choices per phone (local setting) or on the account (synced)? **Recommend per
   phone**: imports are rare, and it keeps account records free of app-specific data.
7. Distance: **recommend** text in the set's note ("3.2 km") over dropping it; a real distance
   metric is its own phase.
8. FitNotes and Jefit: **recommend** FitNotes as slice 4 (same one-table shape, small), Jefit
   only if someone asks (multi-section file, its own reader, unknown name list).
9. Strong's and Hevy's body measurement exports: separate files; worth a small follow-up into
   body weight (phase 7) and measurements (phase 22)?
10. No stated non-goal conflicts: reading a file the user chose is local-first and needs no
    app store. Apple Health / Google Fit import stays out (wearables non-goal).

## suggested slices
1. **Strong and Hevy, auto-matched**: `csv.ts`, `formats.ts` (Strong, Hevy), `names.ts` (steps
   2–5), `plan.ts`, `historyImport.ts` apply, `Day.source`, account entry, sheet without the
   name list, already-here dedupe, undo, privacy line; check headers against one real export
   from `local-assets/` by hand; `history-import.spec.ts` first three cases.
2. **names and entry points**: the matches list with `LibraryPicker`, remembered choices, metric
   mismatch handling, progress empty-state link, `.csv` in "import file", calendar tag.
3. **safety**: "looks logged here already", "removed earlier"/bring back, earlier imports list and
   remove, record-cap estimate and "from" filter, client/trainer notices and the client e2e case.
4. **FitNotes** (stretch): reader and fixture.

## sources
- Strong and Hevy headers, set-order codes, `Rest Timer`/`Note` rows, delimiters and Hevy
  quirks, as read by open-source importers of real exports:
  [openGym `import-csv.js`](https://github.com/DuarteSantos8/openGym/blob/main/frontend/src/lib/import-csv.js)
  ("verified against real exports": Strong, Hevy, FitNotes Android/iOS),
  [ryot Strong importer](https://github.com/IgnisDa/ryot/blob/main/crates/services/importer/strong-app/src/lib.rs)
  (`;` on Android, `,` on iOS; `Duration (sec)`, `Weight (kg)`, `Distance (m)`; W/F/D),
  [lifttrace `strong.js`](https://github.com/TraceApps/lifttrace/blob/main/src/lib/workout-import/strong.js)
  (`Weight Unit` column), [lyftr `parse.go`](https://github.com/Cawlumm/lyftr/blob/main/backend/importer/parse.go)
  (Hevy `weight_lbs`, `distance_miles`, date layouts).
- Strong header (older): [intervals.icu forum](https://forum.intervals.icu/t/import-strong-data-weightlifting-app/5531).
- Export menu paths: [Vora blog](https://askvora.com/blog/import-strong-hevy-fitbod-workout-history).
- Jefit file sections and `logs` cell: [JeFit2Hevy converter](https://github.com/sondrealf/JeFit2Hevy).
- Not reachable when researched: Strong's and Hevy's own help pages on exporting (Hevy's
  returned 403), so slice 1 checks one real export before merging.
