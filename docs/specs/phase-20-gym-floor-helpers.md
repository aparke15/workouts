# phase 20: gym-floor helpers

## goal
Three small things for the **lifter at the gym**, all on the set logger (`src/ui/screens/Logger.tsx`):
the plates to load per side, an optional warm-up ramp before the first work set, and a quick
swap when the planned machine is taken. The **trainer** sees a swap linked back to the
exercise they planned, so their program stays the same and the history stays honest. Nothing
here may add a tap to the ≤2-tap "hit the goal" path.

## scope
in:
- plate breakdown for barbell weights on the logger, with a bottom sheet for detail; bar weight
  and plates per unit as account settings.
- warm-up ramp generated from the first work set's weight, shown above set 1, ticked off
  locally, never written as set logs.
- quick swap from the logger: this exercise, this week only, picked from library suggestions,
  logged under the replacement's own name, linked back to the planned exercise.

out (non-goals for this phase):
- limited plate counts ("I only have two 45s"): plates are unlimited pairs. (open question 2)
- a safety bar or other bars beyond barbell / EZ / trap (open question 3: the exercise's bar is stored).
- plate math for dumbbells, kettlebells, cable stacks or plate-loaded machines without a bar.
- logging warm-ups, counting them anywhere (volume, PRs, calendar, sets per muscle, report).
- editable warm-up ramp percentages (fixed ramp this phase; open question 4).
- swapping an `interval` exercise (a timer), or swapping "for all future weeks" from the
  logger: that's the existing permanent swap in `ExerciseDetail.tsx` (`swapExercise`, `src/db/repo.ts`).

## user stories
- as a lifter, I see "45 + 25 / side" under the weight so I don't do math between sets.
- as a lifter on a 35 lb bar, I set my bar once in account settings and every number is right.
- as a lifter, when 137.5 lb can't be loaded, I'm told the nearest loads I can make (135 / 140).
- as a lifter, I open "warm-up" and get bar × 10, 50% × 5, 70% × 3, 85% × 1 with plates, ticking each.
- as a lifter, my warm-ups never show up as PRs or volume.
- as a lifter, when the leg press is taken, I tap "swap", pick "hack squat", and log my sets there today.
- as a lifter, I can undo a swap I made by mistake (toast, then "undo swap" while nothing is logged).
- as a trainer, I see "swapped for hack squat in week 3" on the planned exercise, and next
  week's goals for the leg press are unaffected by hack squat numbers.

## ux
All at 390px, thumb zone, dark/high contrast, theme tokens only (`text-dim`, `border-line`,
`bg-panel`, `text-hit` …, as in `Logger.tsx`); no hover; sheets via `BottomSheet`
(`src/ui/components/ui.tsx`), never nested.

### logger: plate line (ActiveSet, weight_reps only)
- Under the weight `Stepper`, one line, only when `usesBar(ex)` (see domain) and the weight
  is not per side (`perSideOf(ex).weight`): `bar + 45 · 25 / side ›` (bar only: `just the bar ›`).
  It updates live as +/- changes the weight. Zero taps to see it; the ≤2-tap path is unchanged.
- The weight field itself stays a `NumberInput` (tapping it edits the number), so the line,
  not the number, is the tap target ("tap the weight" in the plan, adjusted). Min 44px tall.
- Not makeable: `can't load 137.5 · nearest 135 or 140 ›` in `text-miss`. Under the bar:
  `less than the bar (45)`; no sheet.
- Tap → **plates sheet**: big plate list per side, heaviest first (`45 · 25`), a simple
  drawn bar (colored blocks sized by weight, labels in text for contrast), the total, and
  bar chips for this view only (account bar, plus the unit's common bars: lb 45/35/15,
  kg 20/15/10, and "no bar"). For unmakeable weights, the two nearest loads are buttons:
  tapping one sets the stepper to it and closes the sheet. Footer link "change plates in
  settings" → account screen.
- Unit: the exercise's own `progression.unit` picks the plate set (an exercise in kg uses the
  kg bar and plates even when the account default is lb).

### logger: warm-up row (above set 1)
- Shown only for weight_reps exercises with `usesBar(ex)`, on the exercise's first open
  set of the week, and when the first work set's weight is above the bar. Collapsed by
  default: `warm-up · 4 sets ›`. Unopened, it costs nothing.
- Open: one compact row per step, `bar × 10`, `65 × 5 · 10 / side`, `95 × 3`, `115 × 1`, each a
  checkbox-style button (✓ when tapped). No rest timer, no toast, no logging. Ticks live in
  component state keyed by `exerciseId|week` in `sessionStorage`, so jumping around a
  superset keeps them; they vanish when the workout ends or the app is closed.
- Hidden once any work set of the week is logged. Steps that round to the same load or to
  the work weight are dropped (see `warmupRamp`).
- Supersets: each exercise of the superset shows its own warm-up; the superset strip is unchanged.

### logger: quick swap
- A `swap` button in the logger's secondary row (next to "edit exercise / goals"; ghost,
  bottom of the screen in thumb reach). Hidden for `interval` exercises, for ended programs,
  and once every set of the week is logged.
- Tap → **swap sheet** "swap for today": up to 5 suggestions from `similarTo(ex.name, library)`
  (`src/domain/library.ts`, as `SimilarExercises` in `ExerciseDetail.tsx`) as big buttons, each
  with "last 95 × 10" from history if there is one; below, a `NameField` for anything else.
  One tap on a suggestion = swap done (2 taps from the logger). Sheet copy: "today only.
  logged as the new exercise; {planned} stays in the program."
- After a swap: navigate (replace) to the replacement's logger; toast "swapped to hack squat
  for today" with undo (`withUndo`, `src/ui/toast.ts`). The replacement's header shows
  `instead of leg press` and, while it has no logs, an `undo swap` ghost button.
- Partial swap: sets already logged on the planned exercise stay; only the open sets move.
- Workout list (`Today.tsx`): the replacement sits where the planned exercise was, with a
  small `↔ instead of leg press` line; a planned exercise with no sets left that week is gone
  from the list (already true: `sortedExercisesFor` lists only exercises with plans).
- Exercise page / day editor (trainer): the planned exercise shows "week 3: swapped for hack
  squat" (read from replacements' `swapOf`), not as missed sets.
- Swapping the replacement again: if it has no logs, it's renamed in place; otherwise its open
  sets move on like any swap (`swapOf` still points at the original planned exercise).
- Offline: all local; syncs later like any exercise edit.

## data model
"No schema change" mostly holds: **no new record kind, no Dexie version bump, no change to
`supabase/schema.sql`**. It is not literally zero: two synced records gain optional fields, so
`kinds.ts` checks and the privacy policy change.

- `AccountSettings` (account record, `accountSettings`, `src/domain/types.ts`):
  ```ts
  export interface PlateSet { bar: number; plates: number[] }   // plates: one of each size, any number of pairs
  plates?: Partial<Record<Unit, PlateSet>>;                     // missing unit = default
  ```
  Defaults (in `src/db/account.ts` `DEFAULT_SETTINGS`, merged per unit in `getAccountSettings`):
  lb `{ bar: 45, plates: [45, 35, 25, 10, 5, 2.5] }`, kg `{ bar: 20, plates: [25, 20, 15, 10, 5, 2.5, 1.25] }`.
  `Settings` gets `plates: Record<Unit, PlateSet>` (always filled). `updateAccountSettings`
  already spreads the current record, so saving one unit keeps the other.
- `Exercise` (space record, `exercises`): `swapOf?: ID`: "a one-workout replacement for this
  planned exercise". Always paired with `activeFromWeek === activeUntilWeek === week`. Copies
  `metric`, `repRange`, `restSeconds`, `supersetId`, `progression.unit` from the planned
  exercise; `progression.type: 'none'`; `defaultSets` = open planned sets; `startWeight` from
  the replacement's history (`quickFills`, `src/domain/history.ts`) else undefined;
  `order = planned.order + 0.5` (keeps it in the planned slot and in the superset).
- The planned exercise: `weekSetCounts[week]` = its logged set count that week (the same
  edit as "remove set, this week only"), so its open plans go away via `regenerate`.
- Warm-ups: no data at all.
- Validation (`src/domain/kinds.ts`, used by `validate.ts` and import):
  `accountSettings`: `opt(d.plates, platesCheck)`: an object with only `lb`/`kg` keys, each
  `bar` `num(0, 1000)`, `plates` an array of 1–12 distinct `num(>0, 200)`. `exercises`: `opt(d.swapOf, id)`.
  Add `platesCheck` to `src/domain/checks.ts`. Unknown fields already pass on older app
  versions, so an older phone keeps (and re-sends) them untouched.
- Migration: none. Old records have neither field; defaults apply.
- Export/import (`src/db/io.ts`): exercises carry `swapOf`; `importProgram` must remap it like
  `replacedById` (`swapOf: e.swapOf ? map(e.swapOf) : undefined`). Account settings aren't in
  program exports (phase 24's full export will carry them).
- Copying (`copyProgram`, `src/db/repo.ts`; `copyForAssigning`, `src/domain/assign.ts`): skip
  exercises with `swapOf` (a today-only swap is not part of the program). Note: both already
  copy *any* one-off exercise (`activeUntilWeek === activeFromWeek`) as a permanent one, since
  they reset `activeUntilWeek: undefined`; worth fixing in the same PR (open question 5).
- Undo: `withUndo` around `swapForToday` restores both rows (planned `weekSetCounts`, the new
  exercise) and the plans `regenerate` touched (`src/db/undo.ts` records changed rows).
  "undo swap" after the toast is gone = `unswap`: soft-delete the replacement (no logs) and
  restore the planned `weekSetCounts[week]`.
- Discard workout (`discardWorkout`, `src/db/workout.ts`): it already deletes one-off exercises
  created during the workout; it must also restore the planned exercise's `weekSetCounts[week]`
  for each deleted replacement with `swapOf`.
- Deleted programs: the replacement is an exercise of the program, so the read-time
  hiding rule from phase 16 covers it; restore brings it back. No change.

## server (supabase/schema.sql)
None. Why: `push_records` checks only `id`, `updatedAt` and size inside `data` (schema.sql
~L838–848), not field names; `exercises` is already in what a client may push (~L814); a
client's edit to a trainer's exercise keeps only `weekSetCounts` (~L874–879), which is exactly
the field a swap changes on the planned exercise; the replacement is created by whoever swaps,
so `created_by` is them and they may write it whole. `push_account_records` doesn't look at
settings fields. `delete_account`'s anonymizing keeps `id`/`programId`/`dayId`/… only (~L386),
so `swapOf` is dropped like other content. `schema.test.ts` (kinds vs SQL) is unaffected.
Who may write: trainer and client may both swap (both can log). Edge: a client can't undo a
swap the *trainer* made (the trainer's replacement isn't theirs: the server keeps the stored
copy); the "undo swap" button is shown only on replacements this account created, or when
`useCanEdit()`. No new SQL, so no new `where` clauses; if any SQL is touched later, every
update/delete keeps a `where` (pg-safeupdate).

## domain logic
New `src/domain/plates.ts` (pure, no Dexie):
- `export const DEFAULT_PLATES: Record<Unit, PlateSet>`; `export const COMMON_BARS: Record<Unit, number[]>` (lb `[45, 35, 15]`, kg `[20, 15, 10]`).
- `export function loadFor(total: number, set: PlateSet): PlateResult` where
  `PlateResult = { kind: 'exact'; perSide: number[] } | { kind: 'nearest'; below?: Load; above?: Load } | { kind: 'underBar'; bar: number }`,
  `Load = { total: number; perSide: number[] }`. Rules: work in hundredths (`Math.round(x*100)`);
  per-side target = (total − bar) / 2; fewest plates by DP over the target (unlimited pairs),
  ties → heaviest plates first; `perSide` sorted heaviest first. Unmakeable → nearest makeable
  totals below and above (search the DP table outward; `above` capped at target + largest plate).
  `bar: 0` = no bar (plates only).
- `export function usesBar(ex: Pick<Exercise,'name'|'metric'|'perSide'>, library): boolean`: weight_reps,
  not per-side weight, and the library entry's equipment includes `'barbell'` or the name says
  barbell/bar/squat/deadlift/bench press (as `guessPerSide` does in `perSide.ts`).
- `export function warmupRamp(work: number, set: PlateSet, steps = WARMUP_STEPS): WarmupSet[]`;
  `WARMUP_STEPS = [{pct: 0, reps: 10}, {pct: .5, reps: 5}, {pct: .7, reps: 3}, {pct: .85, reps: 1}]`
  (`pct: 0` = the empty bar). Each step's weight rounds *down* to a makeable load (`loadFor`
  → exact or `below`), floored at the bar; steps equal to a previous step or ≥ work are dropped.
  `WarmupSet = { weight: number; reps: number; perSide: number[] }`. Work ≤ bar → `[]`.

Worked examples (lb, bar 45, default plates; kg, bar 20):
| input | result |
| --- | --- |
| 135 lb | exact, `[45]` |
| 185 lb | exact, `[45, 25]` |
| 45 lb | exact, `[]` (just the bar) |
| 40 lb | underBar 45 |
| 137.5 lb | nearest 135 `[45]` / 140 `[45, 2.5]` |
| 100 kg | exact, `[25, 15]` |
| 61 kg | nearest 60 `[20]` / 62.5 `[20, 1.25]` |
| plates [20, 15], bar 20, 80 kg | exact `[15, 15]` (greedy would fail: DP) |
| 135 lb, bar 0 (no bar) | exact `[45, 10, 10, 2.5]` (4 plates; ties `[35, 25, 5, 2.5]`, heaviest first wins) |
| ramp from 225 lb | 45×10 `[]`, 110×5 `[25, 5, 2.5]` (112.5 rounds down), 155×3 `[45, 10]` (157.5↓), 190×1 `[45, 25, 2.5]` (191.25↓) |
| ramp from 65 lb | bar×10; 50% → 32.5 → floored at bar, duplicate → dropped; 70% 45.5 → 45 dup → dropped; 85% 55.25 → 55 `[5]`×1 |
| ramp from 40 lb | `[]` |

The plate lists in the table are what the tests assert.

New `src/domain/swap.ts` (pure):
- `export function todaySwap(planned: Exercise, week: number, loggedCount: number, openCount: number, name: string, startWeight?: number): Omit<Exercise, 'id'|'createdAt'|'updatedAt'>`
  builds the replacement per the data model above. Throws for `interval`, `openCount === 0`.
- `export function swapsOf(exercises: Exercise[], plannedId: ID): Map<number, Exercise>`: week → live replacement (for the "swapped for X in week 3" line).

New in `src/db/repo.ts` (in `tx`, then `regenerate`): `swapForToday(exerciseId, week, name): Promise<ID>`
(renames in place if `exerciseId` is itself a replacement with no logs) and `unswap(replacementId)`.

Interaction rules:
- Double progression on the planned exercise: a week whose plans were cut to the logged count
  is judged on those sets only (`weekEarnedBump`, `src/domain/goals.ts`); with 0 logged the week has
  no plans and passes the chain through with no bump. Acceptable; tested. Fixed increment still adds per week.
- `isDayComplete`/`currentWeek` (`src/domain/progress.ts`) work unchanged: the planned open plans
  are gone, the replacement's plans need logs.
- Stats (`buildHistories`, `src/domain/stats.ts`): the replacement's logs group under its own
  `historyKey`, so PRs/volume/history go to "hack squat". The planned exercise's history simply
  has no session that week. Sets per muscle count the replacement's muscles (correct).
- PR toast on the first-ever log of a replacement: `newRecords` already returns none when
  there's no history.
- Timed / reps-only planned exercise: swap allowed, same metric; plate line and warm-ups don't apply.
- Per-side: the replacement's `perSide` is left unset (guessed from its name), as `swapExercise` does.

## files to touch
- `src/domain/types.ts`: `PlateSet`, `AccountSettings.plates`, `Exercise.swapOf`.
- `src/domain/checks.ts`: `platesCheck`.
- `src/domain/kinds.ts`: checks for `plates` and `swapOf`.
- `src/domain/plates.ts` (+ `plates.test.ts`): `loadFor`, `warmupRamp`, `usesBar`, defaults.
- `src/domain/swap.ts` (+ `swap.test.ts`): `todaySwap`, `swapsOf`.
- `src/db/account.ts`: `Settings.plates`, defaults, merge per unit.
- `src/db/repo.ts`: `swapForToday`, `unswap`; `copyProgram` skips `swapOf` (and one-offs, Q5).
- `src/domain/assign.ts`: `copyForAssigning` skips `swapOf`.
- `src/db/io.ts`: remap `swapOf` on import.
- `src/db/workout.ts`: `discardWorkout` restores planned `weekSetCounts` for discarded swaps.
- `src/ui/screens/Logger.tsx`: plate line, plates sheet, warm-up row, swap button/sheet, "instead of" header.
- `src/ui/screens/Today.tsx`: "instead of" line in the exercise list.
- `src/ui/screens/ExerciseDetail.tsx` / `DayEditor.tsx`: "week n: swapped for X".
- `src/ui/components/AccountSettingsCard.tsx`: "plates" section (unit tabs, bar chips + number, plate toggles).
- `src/legal/privacy.html`: settings line.
- `e2e/gym-floor.spec.ts`: new.

## tests
unit (vitest):
- `plates.test.ts`: every row of the table; kg vs lb sets; bar 0; a plate set where greedy
  fails; total = bar; huge total (1000 lb) runs fast; floats (2.5 / 1.25) never drift.
- `warmupRamp`: 225 lb, 65 lb, 40 lb, kg 100; custom bar 35; dedupe; never ≥ work.
- `usesBar`: barbell squat yes, dumbbell bench no (per-side weight), leg press no, "squat" yes.
- `swap.test.ts`: fields copied (supersetId, unit, metric, order + .5, week window), progression none,
  interval refused, `swapsOf`.
- `src/db/*.test.ts` (fake-indexeddb, as `superset.test.ts`): swap with 0 and 2 logged sets →
  planned plans cut, replacement has open-count plans; undo restores; `unswap`; re-swap renames;
  discard workout restores counts; copy and assign leave the replacement out; export → import
  keeps `swapOf` remapped; next week's double-progression goal on the planned exercise.
- `superset`: replacement stays in the group (groupSupersets over `sortedExercisesFor`).
- `stats.test.ts`: replacement logs land under its name; warm-ups absent by construction.
- `validate.test.ts`: plates bad shapes (negative, 13 plates, unknown unit key, duplicates) refused; `swapOf` non-id refused.
- `account.test.ts`: defaults per unit, saving kg keeps lb.
- sync: a client swapping in a trainer's space pushes without refusal (PGlite, ADR 0001).

e2e (playwright, 390×844, `e2e/gym-floor.spec.ts`, helpers from `e2e/helpers.ts`):
- plates: start a workout from the template, open a barbell exercise, set 135 → "45 / side";
  type 137.5 → "nearest 135 or 140"; open sheet, tap 140 → stepper shows 140.
- settings: change lb bar to 35 → logger line updates; kg exercise uses kg plates.
- warm-up: open row, see 4 steps for 225, tick two, log set 1 → row hidden; set 1 PR/volume unaffected.
- swap: tap swap, pick first suggestion → replacement logger, "instead of …"; undo toast restores;
  swap again, log a set, back to workout list shows the replacement in the slot; finish; the
  trainer's exercise page shows "swapped for …".
- two phones (`sync.spec.ts` pattern): client swaps in a trainer's space; trainer sees it.

## privacy & security
- privacy policy (`src/legal/privacy.html`, "Your settings" line ~L40): add "your bar weight
  and plates". A swap is an exercise already covered by "exercises" (~L30); no new data category.
- Threats: plate settings are size-bounded by `platesCheck` (≤12 numbers) and the server's
  100 KB record cap; DP size is bounded by capping the target (`value` limit 100 000 → per-side
  target in hundredths over plate gcd; cap at e.g. 2 000 lb/kg and return underBar/nearest
  beyond). A client can already add exercises and change `weekSetCounts` in a trainer's space,
  so swaps grant nothing new. `swapOf` pointing at a missing or other-program id is ignored on read.

## open questions (decided)
The owner settled these before building; the rest of this spec reads with them applied.
1. Swap by cutting the planned exercise's `weekSetCounts` for that week, or logging its open sets as
   skipped? **Decided: cut `weekSetCounts`.**
2. Limited plate counts (pairs per size)? **Decided: no**, unlimited pairs per size.
3. Bar per exercise? **Decided: yes, stored on the exercise** (overrides "not yet" above):
   `Exercise.bar?: 'barbell' | 'ez' | 'trap' | 'none'`, unset = guessed from the name and library
   (`guessBar`, like `guessPerSide`). The barbell weighs the account's bar for the exercise's unit
   (45 lb / 20 kg unless changed); the EZ bar 25 lb / 10 kg and the trap bar 55 lb / 25 kg
   (`BAR_WEIGHTS`, `src/domain/plates.ts`). `none` = no plates shown. The plate line uses the
   exercise's bar without picking; the sheet's bar chips change it for that view only. Chosen in
   the exercise form; copied, assigned and exported with the exercise (they copy every field),
   left behind by a swap (the new exercise gets its own guess), checked by `kinds.ts`.
4. Warm-ups: **decided: always available, collapsed above set 1, fixed ramp (bar, 50%, 70%, 85%), no setting.**
5. One-off exercises in copies: **already done** in PR #29 (`staysInCopy`, `src/domain/assign.ts`):
   copies skip exercises with an `activeUntilWeek`. A swap's replacement (`swapOf`) has one, so
   it follows that rule.
6. Plate line placement: **decided: always visible under the weight.**

Since this spec: one-off workouts outside a program (PR #28, hidden program `one-offs`) get the
plate line, warm-ups and quick swap too (they're ordinary exercises of a hidden program; "ended
programs" never applies to it).

## suggested slices
1. **plates domain + settings**: `plates.ts` + tests, `PlateSet`/`plates` type, `platesCheck`,
   kinds check, `account.ts` defaults, settings card section, privacy line. Shippable alone.
2. **plate line + sheet on the logger**: `usesBar`, plate line, plates sheet, e2e plates flow.
3. **warm-ups**: `warmupRamp` + tests, warm-up row with session ticks, e2e warm-up flow.
4. **quick swap**: `swapOf`, `swap.ts`, `swapForToday`/`unswap`, discard/copy/assign/import
   changes (+ one-off copy fix), logger/today/editor UI, unit + e2e (incl. two phones).
