# phase 25: set types

## goal
Let a logged set say what kind of set it was, so the numbers stay honest. Today every done
set is a work set: a warm-up logged as set 1 lowers the "top set", adds to volume and sets per
muscle, and blocks a double-progression bump. A drop set at 80% shows as an amber miss. An
"as many reps as possible" last set can't be told apart from a set that just overshot its goal.

After this phase a set can be tagged **warm-up**, **drop**, **failure** or **AMRAP** (as Hevy
and Strong do), each with one fixed rule for what it counts toward. A trainer can plan the
**last set** of an exercise as AMRAP, drop or to failure, and the lifter doesn't have to do
anything. Tagging is an optional extra tap. The ≤2-tap "hit the goal" path (open exercise,
✓ set complete) doesn't change.

Phase 21 (effort and autoregulation) isn't built yet (`SetLog` has no `rpe` in
`src/domain/types.ts`). This phase doesn't depend on it. Where the two meet (RPE, effort
progression's top set, stall detection) the rules below apply whichever ships first.

## scope
in:
- `SetLog.type`: how a set was logged: `warmup | drop | failure | amrap`; unset = a normal work set.
- `Exercise.lastSet`: the trainer's plan for the last set of every week: `amrap | drop | failure`.
- logger: a type badge on the set, a type sheet behind the set's label, "+ drop set" after the
  last set, no rest before a planned drop set, "185 × 8+" goals for AMRAP.
- one counting rule per type for records, e1RM, volume, sets per muscle, weekly sets,
  progression (double, effort), start-weight recommendations, the report, the calendar and the
  clients overview, CSV export and program export (see the table).
- exercise form: a "last set" option. Exercise detail: the type shown on planned sets.

out (non-goals):
- **planned warm-up sets.** Phase 20's warm-up ramp is the planned warm-up. Planning warm-up
  *sets* needs warm-up goals generated from the work weight and progression chains keyed by
  work-set index instead of `setNumber` (see open question 1).
- **logging the warm-up ramp.** The ramp stays ticked and never logged, as phase 20 decided.
  A ramp step has no `SetPlan`, and every log needs one (open question 2).
- a type on a planned set other than the last; per-week type exceptions ("AMRAP in week 4 only").
- multi-drop sets (a "drop" with three weights in one row). Each drop is its own set.
- AMRAP-driven progression (5/3/1-style "add weight if the + set got n reps"). The data allows it later.
- set types on `interval` exercises. An AMRAP *timer* is already a timer exercise that logs
  rounds + reps (phase 13); it isn't an AMRAP *set*.
- supersets, rest-pause, cluster and myo-rep set types.

## user stories
- as a lifter, I log my sets with ✓ exactly as before. Nothing new is in my way.
- as a lifter who logs a light first set as a warm-up, I tap "set 1", pick warm-up, then ✓.
  It's greyed with a "W", it doesn't count as my top set, and it doesn't stop next week's bump.
- as a lifter, after my last set I tap "+ drop set". I get a set at ~80% of the weight, already
  tagged drop, no rest timer running. I tap ✓.
- as a lifter, my last set shows "goal 185 × 8+". I do 11 and it reads as an AMRAP, not a miss
  or a fluke.
- as a lifter, I mark a set "to failure" so my trainer knows the 6 reps weren't a bad day.
- as a trainer, I set "last set: AMRAP" on the bench press, and every week's last set shows it
  without me editing goals.
- as a trainer, the CSV and the client's history show which sets were warm-ups, drops, failure or AMRAP.

## what each type counts toward
One table, applied everywhere. "Normal" is an untagged done set (unchanged from today).

| | normal | warm-up | drop | failure | AMRAP |
|---|---|---|---|---|---|
| PRs (heaviest, est. 1RM, most reps, longest), PR toast | yes | **no** | yes | yes | yes |
| top set, est. 1RM on charts, stall (phase 21) | yes | **no** | yes¹ | yes | yes |
| volume (weight × reps) | yes | **no** | yes | yes | yes |
| sets per muscle, weekly "sets" tile | yes | **no** | yes | yes | yes |
| double progression ("every set hit the top") | must hit | **ignored** | **ignored** | must hit | must hit (≥ top) |
| effort progression top set (phase 21) | yes | **no** | **no** | yes | yes |
| next-program start weight (`recommendStartWeight`) | yes | **no** | **no** | yes | yes |
| report: above / at / below goal | yes | **no** | **no** | yes | yes |
| logger color (hit green / miss amber) | yes | neutral | neutral | yes | yes |
| calendar and clients overview (sets logged without a workout) | yes | **no**² | yes | yes | yes |
| day complete (`isDayComplete`) | yes | yes | yes | yes | yes |
| CSV export | row | row, `type` = `warm-up` | `drop` | `failure` | `amrap` |
| program export / backup | whole record | whole record | … | … | … |

¹ A drop set is lighter than the set before it, so it almost never becomes the top set. If it
does (for example, the set before it was skipped), it was really lifted, so it counts.
² A day with only warm-ups logged and no finished workout isn't a training day. A finished
workout still marks the day, whatever was logged.

Why: warm-ups aren't training stimulus in any of these measures, and Hevy and Strong leave them
out of PRs and volume too. Drop sets are real work (volume, muscle sets, PRs), but they aren't
meant to hit the planned goal, so they must neither block nor earn a progression bump.
Failure and AMRAP are work sets with a note on how they were done.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `border-line`, `bg-hit/10`,
`text-miss`…) so the 26 themes and high contrast keep working. A type is never shown by color
alone: there's always a letter or word.

Badges (`SetTypeBadge`, a small pill in `src/ui/format.ts` / a component beside it):
`W` warm-up, `D` drop, `F` failure, `+` AMRAP. Each has `aria-label` "warm-up set", "drop set",
"to failure", "as many reps as possible".

**logger** (`src/ui/screens/Logger.tsx`)
- `ActiveSet` header (`Logger.tsx:252`): the "set 3" label becomes a button (≥44px tall, visible
  as a chip with a `▾`): "set 3 ▾", or "set 3 · drop ▾" when a type is chosen. Tap → a
  `BottomSheet` "set 3 is a…" with five big buttons: normal · warm-up · drop · to failure ·
  AMRAP, each with a one-line hint ("not counted in PRs or volume", "lighter, right after a
  set", "went as far as possible", "as many reps as possible"). Picking one closes the sheet
  and sets the form's type. Nothing is logged until ✓. One sheet level, as the ux rules require.
- Types offered by metric: `weight_reps` all; `reps_only` warm-up, failure, AMRAP; `time`
  warm-up, failure; `interval` none (no label button at all).
- Starting type: the log's type when editing; otherwise the planned type (`plannedType`,
  below); otherwise normal. **✓ set complete with no change logs the planned type.** A hit
  set is still 2 taps, and a planned AMRAP or drop set too.
- Goal line: AMRAP shows "goal 185 × 8+" (the reps are a floor). A planned drop set shows "goal
  drop · ~150" (the prefilled weight, see below). A warm-up keeps its goal text in `text-dim`.
- Prefill (`goalValues`, `src/domain/goals.ts`): a set whose starting type is drop gets weight =
  `dropWeight(previous set's logged weight ?? its goal weight, ex)` and reps = its goal reps.
  Changing the type in the sheet doesn't touch the steppers (like "reset to goal" doesn't touch
  effort in phase 21).
- `SetRow` (`Logger.tsx:173`): the badge after "set N". Warm-up and drop rows use the neutral
  logged style (`border-line bg-panel`, no ✓/!), so a drop at 80% is not an amber miss. AMRAP
  rows read "185 × 11 · goal 8+".
- "+ drop set": beside "+ add set" (`Logger.tsx:111`), as two half-width buttons, shown for
  `weight_reps` once the week's last planned set is logged. Tap = `changeSetCount(ex.id, week,
  1, 'week')` (as "+ add set"), `stopRest()`, and the new set opens with type drop. The new
  plan's id is known up front (`planIdFor(ex.id, week, n + 1)`, `src/domain/ids.ts:7`), so the
  logger keeps `{planId: 'drop'}` in component state until that plan appears. Then ✓: 2 taps for
  a drop set.
- Rest (`src/domain/afterSet.ts`): when the next open set of the same exercise is planned as a
  drop (`lastSet: 'drop'`), `afterSet` returns `rest: 'stop'` instead of the exercise's rest, and
  the "next" focus stays on this exercise. In a superset the round rule wins (no change).
  Logging a warm-up set starts the normal rest. Lifters rest between warm-ups too, and they can
  tap through.
- Celebrate (`Logger.tsx:310`): a warm-up never shows a PR toast or a cheer. A drop set gets
  no goal cheer (`goal` is `'skipped'`-like, see `goalResult`) but can still get a PR toast.
- Warm-up ramp (`WarmupRow`, `src/ui/components/Plates.tsx:182`): unchanged. It's hidden once a
  set is logged (`Logger.tsx:68`). With this phase, "logged" means a set that isn't a warm-up.
  A lifter who logs warm-up sets *and* opens the ramp keeps seeing the ramp until the first work
  set.
- Phase 21 interplay: choosing "to failure" on an exercise that tracks effort preselects the
  RPE 10 chip (they can still change it). A warm-up shows no RPE row.

**exercise form** (`src/ui/screens/ExerciseForm.tsx`)
- Under progression, a "last set" `Segmented`: normal · AMRAP · drop · failure (`weight_reps`).
  `reps_only` gets normal · AMRAP · failure, `time` gets normal · failure, `interval` gets
  nothing. Help text, one line per choice: "the last set each week is as many reps as possible
  (goal reps are the minimum)", "the last set each week is a drop set: lighter, no rest before
  it", "the last set each week goes to failure".
- Changing the metric clears an option the new metric doesn't allow.
- `fmtProgression` is unchanged. The exercise's detail line adds "· last set AMRAP".

**exercise detail** (`src/ui/screens/ExerciseDetail.tsx:151`)
- Planned set rows show the badge from `plannedType`, logged ones the log's type.
- `GoalSheet` for an AMRAP set: the reps field is labelled "reps (at least)". For a planned
  drop set: the goal fields are shown but a note says "the logger fills ~80% of the set before".

**history and progress** (`src/ui/history.tsx:136`, `src/ui/screens/Progress.tsx`)
- A session's sets line marks types: "W 95×5, 185×8, 185×8, 185×11+, D 150×9". Warm-ups are
  listed first in `text-dim`. The session's top set, e1RM and volume ignore them (from `summarize`).
- The weekly sets tile, sets per muscle and charts follow the table. No new controls.

**report** (`src/ui/screens/ProgramResults.tsx:18`): warm-up and drop sets are left out of the
above/at/below/skipped counts and out of `rowFor`'s top set. Under the breakdown, when any exist,
a dim line: "+ 12 warm-up and 4 drop sets not counted".

**today / calendar**: nothing visible. The calendar counts follow the table.

## data model
Two optional fields on existing kinds. No new record kind, no Dexie version bump, no index, no
migration (missing = normal / no planned last set). Space records only. Nothing is added to
account records.

`src/domain/types.ts`
```ts
/** What kind of set a set was. Unset: a normal work set. */
export const SET_TYPES = ['warmup', 'drop', 'failure', 'amrap'] as const;
export type SetType = (typeof SET_TYPES)[number];
export type LastSetType = Exclude<SetType, 'warmup'>;

interface Exercise { …; /** The last set of every week is planned as this. Unset: normal. */ lastSet?: LastSetType }
interface Actuals  { …; type?: SetType }
interface SetLog   { …; /** As logged (the planned type unless the lifter changed it). Unset: normal. */ type?: SetType }
```

Why the log carries the type, even when it was planned: stats, CSV, calendar and the clients
overview read logs without plans (`buildHistories`, `trainingByDay`, `setsCsv`). The plan can
also change later: a set added after the AMRAP set makes the new set the last one. The log keeps
what the set *was*. The planned type is only read for sets not yet logged, and by progression for
skipped sets.

Why the plan lives on the exercise and not on `SetPlan`: `generatePlans` makes plans per week
and set number. A per-plan type would need generating, diffing (`sameGoals`), copying
(`programCopy.ts` copies only overridden plans) and a server rule. "The last set" is a function
of the week's plans, so it needs none of that and follows "+ add set" / "remove set" for free.

`src/domain/setTypes.ts` (new, pure)
- `allowedTypes(metric: Metric): SetType[]` and `allowedLastSet(metric): LastSetType[]` (see ux).
- `plannedType(ex: Exercise, plan: SetPlan, weekPlans: SetPlan[]): SetType | undefined`:
  `ex.lastSet` when `plan.setNumber` is the greatest `setNumber` among `weekPlans` (this exercise
  and week, live) and `allowedLastSet(ex.metric)` includes it. Otherwise undefined.
- `typeOf(ex, plan, weekPlans, log?)` = `log ? log.type : plannedType(…)`. A logged normal set
  is normal even if the plan says AMRAP.
- `countsAsWork(t?: SetType)` = `t !== 'warmup'` (records, volume, muscle sets, calendar).
- `judgedAgainstGoal(t?: SetType)` = `t !== 'warmup' && t !== 'drop'` (progression, report,
  logger color, recommendation).
- `dropWeight(from: number, ex: Exercise): number`: `from × 0.8`, rounded down to the exercise's
  step (`ex.progression.increment > 0 ? increment : 5 lb / 2.5 kg`, as the logger stepper's step
  at `Logger.tsx:261`), never below 0. 185 lb step 5 → 148 → 145. 100 kg step 2.5 → 80. A
  per-side weight (`perSide.weight`) is one side's, as everywhere.
- `SET_TYPE_LABELS`: `warm-up`, `drop`, `failure`, `amrap` (CSV and aria), and the badge letters.

validation (`src/domain/kinds.ts`, shared by sync, import and restore):
- `setLogs` (`kinds.ts:153`): `opt(d['type'], (v) => oneOf(v, SET_TYPES))`.
- `exercises` (`kinds.ts:98`): `opt(d['lastSet'], (v) => oneOf(v, ['amrap', 'drop', 'failure']))`.
  The check doesn't cross-check the metric. A `lastSet` the metric doesn't allow is ignored by
  `plannedType` (an import or an old edit can't break the logger).

writes (`src/db/repo.ts`):
- `logSet` (`repo.ts:623`): `fields` gains `type: actual.type`, in both branches, so changing a
  logged AMRAP back to normal clears it. `logSet` is already one undoable operation (phase 19),
  so the type undoes with the set.
- `finishDay` (`repo.ts:653`) writes skipped logs with no type (skips have none).
- `addExercise` / `updateExercise` take `lastSet` in `ExerciseInput` (`repo.ts:482`).
  `updateExercise` already regenerates, which matters for progression (below).
- `logSetWithOutcome` (`src/db/stats.ts`): passes `type`. When `!countsAsWork(type)`, records
  aren't read (`check` undefined) and `goal` is `'skipped'`, so no toast. When
  `!judgedAgainstGoal(type)`, `goal` is `'skipped'` (no cheer) but records are still checked.

copy, assign and export:
- `copyProgram` (`src/domain/programCopy.ts:69`) spreads the exercise, so `lastSet` carries into
  duplicates, templates, the next program and clients (it's program structure, like `bar`).
  Logs aren't copied, so `SetLog.type` doesn't arise.
- Built-in templates (`src/db/templates.ts`): none get a `lastSet` this phase.
- Program export (`src/db/io.ts:12`): records are exported whole, so both fields ride along.
  `importProgram` checks them with `isValidRecord`. `EXPORT_VERSION` stays 1. Old files import
  unchanged (no types), and new files import into old apps with the fields ignored.
  `EXPORTED_KINDS` / `NOT_EXPORTED` don't change (no new kind).
- Backup / restore (phase 24): whole records, nothing to do.
- CSV (`setsCsv`, `src/domain/stats.ts`): append a `type` column at the **end** (after `rpe` if
  phase 21 has shipped; whichever phase ships second appends after the other), so existing
  sheets keep their columns. Values `warm-up`, `drop`, `failure`, `amrap`, empty for normal and
  for skipped sets.

mixed app versions: unknown fields pass an older app's `isValidRecord`, and the replicator
re-sends records whole, so an old phone keeps the fields intact. An old phone *counts* a warm-up
as a work set (PRs, volume, a progression bump that only it computes). `regenerate` runs on the
phone that logs, and the newer phone's plans win by last-write, so goals can flip between phones
in a mixed space until all update. The update toast covers it. Release note: "update every phone".

## server (supabase/schema.sql)
No change.
- The server doesn't check record shapes, so `SetLog.type` and `Exercise.lastSet` need nothing.
- Clients write set logs (`setLogs` is in the client list, `schema.sql:885`), so a client tags
  their own sets.
- A client's edit to a trainer's exercise keeps only `weekSetCounts` (`schema.sql:972`), so a
  client can't change `lastSet`. Their "+ drop set" is a `weekSetCounts` change, which is allowed.
- No new kind, so `records_kind_check` (`schema.sql:67`) and `schema.test.ts` don't change.

## domain logic
`src/domain/stats.ts`
- `LoggedSet` gains `type?: SetType`. `buildHistories` copies `l.type` into it.
- `summarize`: a set with `!countsAsWork(s.type)` is skipped entirely (no top, e1RM, mostReps,
  longest, volume). It stays in `Session.sets` for display. A session where every set is a
  warm-up still exists (it shows in the history list) but has no top, so it never becomes a
  record and `quickFills` (`src/domain/history.ts:33`) skips its top.
- `newRecords(metric, before, set)`: returns `[]` for a warm-up (belt and braces with
  `logSetWithOutcome`).
- `weeklySummary` sets and `muscleWeek`: skip warm-up logs, next to the `!l.done` check.
- Interval logs never have a type (the logger offers none). If an import carries one, `summarize`
  still treats the interval set by its rounds as today, except a warm-up, which is skipped.

`src/domain/goals.ts`
- `weekEarnedBump(plans, logs, range, ex)`: judge only plans whose `typeOf(...)` is
  `judgedAgainstGoal`. Those must all be logged done with reps ≥ `range.max`, as today. If none
  are left, no bump. A planned drop set that was skipped doesn't block the bump. A warm-up-tagged
  set 1 at 50% × 5 doesn't block it either. An AMRAP set at 8+ with 11 reps on an 8–12 range
  doesn't hit 12, so it blocks, as any set would. Callers in `generatePlans` pass `ex`.
- Progression chains are unchanged. A set's chain weight still comes from its generated goal,
  not from what was lifted, so a set tagged warm-up or drop doesn't drag next week's goal down.
- `goalValues(ex, plan, lastWeight, opts?: { type?: SetType; previous?: number })`: the drop
  prefill above. Everything else unchanged.
- `goalResult`: unchanged. Callers that must not judge a type (the report, the logger's
  `statusOf`, `logSetWithOutcome`) check `judgedAgainstGoal` first.

phase 21 (when it lands, or here if this ships second)
- `topSet` (`effort.ts`): among done logs with `judgedAgainstGoal(type)`.
- `stallOf`: uses `Session.best1rm` / `top`, which already ignore warm-ups. No change.
- Deload weeks: a planned last-set type still applies in a deload week (a deload AMRAP is a
  trainer's call). Open question 5.

`src/domain/recommend.ts` / `recommendationsFor` (`src/db/repo.ts:417`): the mapped
`LoggedSet` gains `type`. `recommendStartWeight`'s `usable` filter drops sets with
`!judgedAgainstGoal(type)`. Otherwise the working weight ("most common weight") would count 50%
warm-ups, and the "half reached the bottom of the range" rule would count drops.

`src/domain/calendar.ts` (`trainingByDay`, ~line 79): `if (!l.done || !countsAsWork(l.type))
continue;`, so a warm-up-only day isn't a training day and a `Done.sets` count ignores warm-ups.
`clients.ts` reads `trainingByDay`, so the overview's last-trained date and missed-days flag
follow.

`src/domain/afterSet.ts`: `afterSet` gets the exercise's `lastSet` (from `day`) and returns
`rest: 'stop'` when the next open plan of this exercise has `plannedType` drop. This needs
`AfterSetInput` to carry the plans, which `DayState` already does.

## worked examples
(3 sets, 8–12, double progression +5, start 100 lb unless said)
1. lifter tags set 1 as warm-up: W1 logs W 60×8, 100×12, 100×12 → judged sets 2–3 both 12 →
   W2 goals 105 (all three sets, set 1 included: tagging doesn't change the plan). The top set is
   100×12, volume 2,400 (not 2,880).
2. AMRAP last set (`lastSet: 'amrap'`): goals show "100 × 12", "100 × 12", "100 × 12+". Logged
   12, 12, 15 → bump. Logged 12, 12, 10 → the AMRAP set missed its floor → no bump, amber row.
3. planned drop last set, 4 sets: sets 1–3 at 100, set 4 "drop · ~80". After set 3, no rest.
   Logged 100×12 ×3, D 80×9 → bump (drop ignored). Set 4 skipped → still bump.
4. "+ drop set" after a normal set 3: the week now has 4 plans. The new plan 4 is normal by plan
   (no `lastSet`) but opens as drop. Logged D 80×10. `weekSetCounts[1] = 4` as with any added
   set. Later weeks keep 3 sets.
5. `lastSet: 'amrap'`, lifter adds a 4th set mid-workout after logging the AMRAP set 3: set 3's log
   keeps `type: 'amrap'`, set 4 is now the planned AMRAP. Both can be AMRAP. That's what happened.
6. PR: best e1RM before is 140. A warm-up 135×3 (e1RM 148.5) → no PR toast, not in records. A
   failure set 125×6 (150) → PR toast "best estimated 1RM".
7. calendar: no workout started; the lifter logs two warm-ups and stops → nothing on the
   calendar. Logs one work set too → the day shows "1 set".
8. reps-only pull-ups, `lastSet: 'amrap'`, goal 8: shows "8 reps+". Logged 11 → "most reps" PR
   if it beats it.
9. timed plank, `lastSet: 'failure'`: badge F on the last set. Counts like a normal set.
10. CSV row: `2026-12-09,18:04,strength 5x,2,push,bench press,145,lb,9,,,,,drop` (empty rpe
    column if phase 21 shipped first).

## edge cases
- Editing a logged set's type only: open the row, tap the label, pick, ✓ save. `logSet` writes
  the same values with the new type, so records and the next week's goals recompute
  (`regenerate`).
- Changing `lastSet` mid-program: `updateExercise` regenerates, so future unlogged weeks change.
  Logged weeks keep their logs' types. Frozen-but-unlogged sets of the current week show the new
  planned type (it's read at render time). Fine: nothing was logged.
- Set removed so the AMRAP moves: `plannedType` follows the new last set.
- Week with zero sets: no last set, nothing planned.
- Quick swap (`src/domain/swap.ts`): the replacement exercise doesn't copy `lastSet` (it's a
  stand-in with `progression.type: 'none'`). Its logs can still be tagged.
- One-off workouts (`one-offs` program): tagging works the same. They have no progression, so
  only the stats rules apply.
- Superset: each exercise has its own types. A planned drop inside a superset doesn't change the
  round's rest (the round rule decides).
- Deleted programs: their logs are already hidden by `liveTraining`, types included. Restore
  brings them back.
- Two phones tag the same set differently offline: last write wins on the log, as for the values
  (`latestPerPlan`).
- A trainer logging for a client (allowed) can tag too. A trainer can't change a client's tags
  in any special way: it's the same log record.
- Account deletion strips a user's set logs to ids (phase 5), type included.

## files to touch
- `src/domain/types.ts`: `SET_TYPES`, `SetType`, `LastSetType`, `SetLog.type`, `Actuals.type`, `Exercise.lastSet`.
- `src/domain/setTypes.ts` (+ test): `allowedTypes`, `plannedType`, `typeOf`, `countsAsWork`,
  `judgedAgainstGoal`, `dropWeight`, labels.
- `src/domain/kinds.ts` (+ `kinds.test.ts`): the two checks.
- `src/domain/stats.ts` (+ test): `LoggedSet.type`, `summarize`, `newRecords`, `weeklySummary`,
  `muscleWeek`, CSV `type` column.
- `src/domain/goals.ts` (+ test): `weekEarnedBump` with types, `goalValues` drop prefill.
- `src/domain/afterSet.ts` (+ test): no rest before a planned drop.
- `src/domain/calendar.ts` (+ test): warm-ups don't make a training day.
- `src/domain/recommend.ts` (+ test), `src/db/repo.ts` `recommendationsFor`: skip warm-ups and drops.
- `src/db/repo.ts` (+ test): `logSet` type, `ExerciseInput.lastSet`.
- `src/db/stats.ts` (+ test): `logSetWithOutcome` rules per type.
- `src/ui/screens/Logger.tsx`: label button + type sheet, badges, neutral rows, "+ drop set",
  AMRAP goal text, celebrate rules, warm-up-ramp hide rule.
- `src/ui/format.ts`: `fmtGoal` AMRAP "+" (an `amrap` flag argument), badge text, `fmtSetType`.
- `src/ui/screens/ExerciseForm.tsx`: "last set" option.
- `src/ui/screens/ExerciseDetail.tsx`: badges, GoalSheet labels.
- `src/ui/history.tsx`: typed set text in sessions.
- `src/ui/screens/ProgramResults.tsx`: counts and the "not counted" line.
- `src/legal/privacy.html`: one phrase (below).
- `e2e/set-types.spec.ts`.

## tests
unit (vitest):
- setTypes: `plannedType` for last/not last, after add/remove set, metric not allowed → undefined;
  `typeOf` log wins (normal log on an AMRAP plan is normal); `dropWeight` lb/kg/increment 0/per side/small weights.
- stats: warm-ups out of top, e1RM, mostReps, longest, volume, records, `weeklySummary`,
  `muscleWeek`; a warm-up-only session has no top; drop and failure count; `newRecords` empty for
  a warm-up.
- goals: `weekEarnedBump` ignores warm-up- and drop-tagged sets and a skipped planned drop;
  none-left → no bump; AMRAP below top blocks; worked examples 1–5 through `generatePlans`.
- afterSet: rest stops before a planned drop; normal rest otherwise; superset unchanged.
- calendar: warm-up-only loose day absent; mixed day counts work sets only; finished workout unaffected.
- recommend: 50% warm-ups don't become the working weight; drops don't pull "in range" down.
- kinds/validate: accepts each type and `lastSet`; rejects `type: 'cooldown'`, `lastSet: 'warmup'`.
- repo: `logSet` stores, changes and clears `type`; undo restores it; `copyProgram` keeps
  `lastSet`; export → import round trip keeps both fields.
- db/stats: `logSetWithOutcome` gives no records for a warm-up that would beat the best, gives a
  PR for a failure set that does, and gives `goal: 'skipped'` for a drop.
- CSV: `type` is the last column, empty for normal and skipped sets.

e2e (playwright, 390×844), `e2e/set-types.spec.ts`:
- hit path unchanged: log three sets with ✓ only (2 taps each, counted with a click counter
  helper as `log-workout.spec.ts` does) → no types written (CSV `type` column empty).
- tag set 1 warm-up through the label sheet → "W" badge, neutral row. Log the rest at the top of
  the range → week 2 goal +5. The progress page's top set isn't the warm-up.
- trainer sets "last set: AMRAP" in the exercise form → logger shows "× 12+". Log 15 → row reads
  "· goal 12+", and the history line shows "+".
- "+ drop set" after the last set: rest timer not running, prefilled 80% weight, "D" badge after ✓.
- program export then import keeps the badges.

## privacy & security
- privacy policy (`src/legal/privacy.html`, the "what you log" list near line 30): "the weights,
  reps, rounds and times you log" → add "and what kind of set each was (warm-up, drop set, to
  failure, as many reps as possible)". Who sees it is unchanged: the trainer already sees the sets
  logged in their space. Nothing goes into account records.
- threats: both fields are closed enums checked by `isValidRecord` on every pull, import and
  restore. The server rule that keeps a client off a trainer's exercise (`schema.sql:972`)
  already covers `lastSet`. The CSV value is a fixed word (still through `csvCell`). No new
  query, endpoint or kind.

## glossary (proposed terms for `GLOSSARY.md`, not added here)
**Set type**:
What kind of set a logged set was: a normal work set, or a warm-up, drop set, set to failure or
AMRAP set. Stored on the set log. A planned set's type comes from the exercise's last set.
_Avoid_: set kind (a record kind is something else), tag (tags are the trainer's program labels).

**Warm-up set**:
A logged set tagged as a warm-up. It isn't counted in records, volume, sets per muscle, the
calendar or progression. Not the same as the **warm-up ramp** (phase 20), which is shown and
ticked off but never logged.

**Drop set**:
A lighter set straight after another, with no rest. It counts as work (volume, sets, records) but
isn't judged against a goal.

**AMRAP set**:
A set of as many reps as possible; its goal reps are a floor ("8+"). Not an **AMRAP timer**,
which is a timer exercise that logs rounds and extra reps in a time cap.

**Last set** (of an exercise):
The trainer's plan for the highest-numbered set of each week: AMRAP, drop or to failure.

## open questions
1. **Planned warm-up sets** (trainer-prescribed, like Hevy routines and Trainerize)? **Recommend
   no for now.** Phase 20's ramp already gives everyone a warm-up for zero taps. Planned warm-up
   sets would need `SetPlan.type` stored, warm-up goals generated from the first work set (a
   rounding rule without the account's plates), and `generatePlans` chaining by work-set index so
   adding a warm-up doesn't shift every set's progression. That's worth a phase of its own if
   trainers ask for it.
2. **Log the ramp when it's ticked**, so warm-ups show in history? **Recommend no.** Phase 20
   decided "never logged". A log needs a `SetPlan` (`latestPerPlan`, `isDayComplete`, `frozenWeeksFor`
   and the calendar all key on `setPlanId`), so it would mean plan-less logs or hidden plans,
   for data that counts toward nothing. A lifter who wants a warm-up on record tags a set.
3. Do drop sets count as a full set for sets per muscle? **Recommend yes** (Hevy does). Some
   coaches count a drop as part of the set before it; a ½ weight would be a later tweak in `muscleWeek`.
4. Drop prefill 80%? **Recommend 80%, fixed**, like the fixed ramp. A setting is a later phase if asked.
5. Planned last-set type in a phase-21 deload week: keep it, or make deload weeks all normal?
   **Recommend keep**, since the trainer chose it. A deload AMRAP is common (a "rep-out" at
   light weight). Revisit if trainers find it surprising.
6. Should "+ drop set" exist when the exercise isn't at its last set (a drop after set 2 of 4)?
   **Recommend no.** The button appears after the last planned set, where drops happen. "+ add set"
   then the type sheet covers the rest.
7. Conflict with non-goals: none. No social, video, calorie, native or wearable surface. The
   ≤2-tap rule holds: no tap is added to ✓, and planned types need no tap.

## suggested slices
1. **set types in the log**: types, `setTypes.ts`, kinds checks, `logSet` type, logger label +
   sheet + badges + neutral rows, stats/calendar/records/CSV rules, `logSetWithOutcome`,
   history text, report line, privacy line; e2e tagging and hit-path parts.
2. **progression and recommendations**: `weekEarnedBump` with types, `recommendStartWeight`
   filter, unit tests for the worked examples.
3. **planned last set**: `Exercise.lastSet`, form option, `plannedType` in logger/detail, AMRAP
   goal text, planned-drop prefill and no-rest, "+ drop set"; the rest of the e2e.
