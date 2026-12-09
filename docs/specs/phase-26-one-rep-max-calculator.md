# phase 26: one-rep max calculator

## goal
Answer "what's my max, and what do I load for 80%?" without leaving the app or opening a
spreadsheet. Enter a weight and reps, or start from an exercise's best set, and see the estimated
one-rep max and a table of percentages, each rounded to a weight the bar can actually be loaded
to, with the plates. The calculator uses the progress tab's formula and rounding, so the number it
shows for a lift's best set is the same number as the lift's "best est. 1RM" record.

Nothing new is stored. The calculator is a read-only tool over what's already logged and the plates
already in the account settings (phase 20).

## scope
in:
- one pure module, `src/domain/oneRm.ts`: the estimate (the existing Epley `e1rm` from
  `src/domain/stats.ts`, unchanged), the inverse (the weight for n reps), the percentage table
  and the rep-max table, each row rounded to a loadable weight with `loadFor`
  (`src/domain/plates.ts`).
- `Records.best1rm` keeps the set it came from (weight × reps), so the calculator can be
  prefilled from an exercise's best set and show where the number came from.
- one UI component, `OneRmCalculator`, used in three places:
  - a screen of its own, `#/1rm`, opened from the progress tab (any lift, any numbers);
  - a sheet on an exercise's progress page (`ExerciseProgress`), prefilled from that lift's best
    set;
  - a sheet from the logger (`ExerciseLogger`), prefilled the same way. Tapping a row there puts
    that weight on the open set.
- bar choice in the calculator (the exercise's bar, the other common bars, or none), as in the
  plates sheet. It's for a look and isn't saved, like `PlatesSheet`.
- one label fix: the progress tab and the calculator get the 1RM from one helper, so a value
  that rounds differently once at one decimal and once to a whole number can't show two
  different numbers.

out (non-goals):
- **program goals as a % of 1RM** (e.g. "5 × 5 @ 75%" that follows the lifter's max). It changes
  how goals are generated and would need a stored training max. See open question 1. This phase
  only lets the trainer *look up* a percentage while writing (the calculator sheet from the
  exercise page) and type the result in as a start weight or goal, as today.
- other formulas (Brzycki, Lombardi, Wathan…) or a formula picker. One formula keeps the progress
  tab and the calculator in agreement. See open question 2.
- saving calculations, a "max history" separate from the logged sets, or a tested (actual) 1RM
  record kind. A single logged at 1 rep already counts as its own max (`e1rm(w, 1) === w`).
- RPE-adjusted estimates (phase 21 also keeps RPE-based e1RM out of scope).
- estimates past 12 reps. `e1rm` returns nothing past 12, and the calculator says so instead of
  making up a number.
- 1RM for time, reps-only and interval exercises. They have no weight × reps.
- a calculator on the clients overview, or comparing two lifters.

## user stories
- as a lifter between sets, I tap "% 1RM" in the logger, see that 80% of my best squat is 175 lb
  (45 · 10 · 10 a side), tap that row, and the open set's weight is 175.
- as a lifter, I check my bench on the progress tab: the record says "best est. 1RM 216 lb". I tap
  it and get the table starting from the 185 × 5 that set it.
- as a lifter at someone else's gym, I open the calculator from the progress tab, type 100 kg × 3,
  and switch the bar to 15 kg to see the plates.
- as a trainer writing a program, I open my client's history for an exercise, look up 70% of their
  best, and type it in as the start weight. Nothing links the goal to the percentage afterwards.
- as a lifter, I put in 135 × 15 and the calculator tells me sets over 12 reps are too long to
  estimate from, instead of giving me a number I'd trust.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `border-line`, `bg-panel`,
`text-miss`, `text-hit`…) so every theme and high contrast still works. No sheet opens another
sheet (the calculator shows plates inline instead of opening `PlatesSheet`).

### the calculator (`src/ui/components/OneRm.tsx`, `OneRmCalculator`)
Props: `{ unit: Unit; bar: PlateSet | undefined; perSide: boolean; start?: { weight: number;
reps: number; label: string }; fills?: QuickFill-like chips; onPick?: (weight: number) => void }`.

Top to bottom:
1. **inputs**: two `Stepper`s (`src/ui/components/ui.tsx:133`), the same ones as the logger:
   "weight" (suffix `lb`/`kg`, plus `SIDE` when per side; step 5 lb / 2.5 kg, or the
   exercise's increment when it has one, as in `ActiveSet`) and "reps" (step 1, 1–30). Typed
   values are allowed (the stepper's number field), with up to two decimals for weight.
2. **prefill chips** (only with history): `best 185 × 5 · Nov 12` (the set behind the best
   est. 1RM) and `last 175 × 6` (the last session's top set, from `quickFills`'s "last"), styled
   like `QuickFills` (`src/ui/history.tsx`). The chip that matches the inputs is pressed
   (`aria-pressed`). On first open the inputs hold `start` (the best), so the table shows
   with no taps.
3. **result**: one big line, `est. 1RM 216 lb` (`text-4xl font-bold tabular-nums`), with a
   one-line caption `Epley formula · from 185 × 5`. When the reps are 1: `216 lb is a single:
   that's your 1RM` (the estimate is the weight). When the reps are over 12: no number, in
   `text-miss`: "over 12 reps is too many to estimate a max from. use a heavier set." With no
   weight: "enter a weight and reps."
4. **bar** (only when `bar` is given, i.e. `usesBar(ex)` or the standalone screen): a chip row
   like the bar group in `PlatesSheet` (`src/ui/components/Plates.tsx`): the exercise's bar,
   `COMMON_BARS[unit]`, and "no bar". Not saved.
5. **table**, with a `Segmented` above it: "% of max" | "rep maxes".
   - **% of max**: rows 100, 95, 90 … 50 (11 rows). Each row is a full-width button
     (`min-h-12`) with three columns: `80%` · `175 lb` (bold) · `≈ 7 reps`, and a second line in
     `text-dim` with the plates: `bar + 45 · 10 · 10 / side` (`loadText` from `Plates.tsx`).
     With no bar the plates line is left out. When the weight shown isn't the exact
     percentage, the weight carries a small `≈` (the aria label says "80% is 172.6, load 175").
   - **rep maxes**: rows 1 to 12 reps: `5 reps` · `185 lb` · plates line, the weight for that
     many reps at this max (the inverse of the same formula), rounded the same way.
   - The row closest to the set entered (e.g. 85% / 5 reps for 185 × 5 at 216) is outlined
     (`border-ink`) so the lifter can see where they are.
   - Rows are buttons only when `onPick` is given (the logger). Elsewhere they're plain list
     items (`<li>`, no press state), so nothing looks tappable that isn't.
6. Small print at the bottom: "estimates are a guide. rounded to what your plates can load."
   (or "rounded to 5 lb" with no bar).

### standalone screen (`#/1rm`)
- `Route` gains `{ name: '1rm'; key?: string }` (`src/ui/router.ts`): `#/1rm` empty,
  `#/1rm/<historyKey>` prefilled from that history. `App.tsx` renders `OneRmScreen`.
- Header "1RM calculator", back to the progress tab.
- Above the calculator, an **exercise picker row**: "for an exercise: none ›". It opens a
  `BottomSheet` listing the space's histories with an est. 1RM (`searchHistories`, a search box
  as in `HistorySheet`), newest trained first, each with its best 1RM. Picking one sets the unit,
  bar (`barOf` the newest live exercise with that key, or the guess from its name), per side and
  the prefill chips, and replaces the URL with `#/1rm/<key>`. "none" clears it.
- With no exercise: unit is the account's (`AccountSettings.unit`, default lb), with a
  `Segmented` lb | kg; bar is the account's barbell for that unit (`plateSetFor('barbell', …)`).
- Entry: on the progress tab, a ghost `Button` "1RM calculator" under the "exercises" heading,
  right-aligned (beside the heading, not in the list). Shown even with no history.

### exercise progress page (`ExerciseProgress`, `src/ui/screens/Progress.tsx:252`)
- Only for `metric === 'weight_reps'` histories with a `best1rm` record.
- The "best est. 1RM" record tile (`recordRows`, `src/ui/history.tsx`) becomes a button with a
  `›` and a second line `from 185 × 5`. Tapping opens the calculator in a `BottomSheet`
  titled with the exercise's name, prefilled with that set. No `onPick`.
- Under the chart's Epley caption (`Progress.tsx:280`), when the e1RM series is shown: "open the
  1RM calculator ›" link to `#/1rm/<key>`, for people who want the full screen.

### logger (`ExerciseLogger` / `ActiveSet`, `src/ui/screens/Logger.tsx`)
- In the bottom ghost-button row (`Logger.tsx:127`, beside "↔ swap" and the exercise link), a
  third button "% 1RM", only for `weight_reps` exercises. It isn't in the way of logging: a hit set
  is still open exercise → ✓ (2 taps).
- It opens the calculator in a `BottomSheet` titled `${ex.name} · 1RM`, with:
  - `unit` = `ex.progression.unit`; `bar` = `usePlateSet(ex)` when `usesBar(ex)`, else
    undefined; `perSide` = `perSideOf(ex).weight`.
  - `start` = this exercise's best set from its history (`historyFor(histories, ex.name,
    ex.metric)`, converted with `weightIn` when the history's unit differs). No history: the
    open set's goal weight and the top of the rep range (`effectiveGoal(plan)`), labelled
    "goal", so the sheet still opens on something.
  - `onPick` when there's an open set and the workout isn't paused: tapping a row sets the
    open set's weight (not reps; the lifter picked a load) and closes the sheet. The set isn't
    logged; the lifter still taps ✓. A `toast` isn't needed: the stepper visibly changes.
- Plumbing: `ExerciseLogger` keeps `picked?: { planId; weight }` state. `ActiveSet` takes it as a
  prop and applies it with `setV({ ...v, weight })` in an effect keyed on the pick, as `PlateLine`'s
  `onWeight` already does. With every set logged, the rows aren't buttons.
- Superset: each exercise's logger has its own button; the pick goes to that exercise's open set.
- Quick-swapped exercise (`ex.swapOf`): history is the swap's own name (that's what's lifted).

### exercise page in the editor (`ExerciseDetail`, `src/ui/screens/ExerciseDetail.tsx`)
- The `HistoryCard` (line 113) gets one more line for `weight_reps` histories with a best 1RM:
  `est. 1RM 216 lb ›`, opening the calculator sheet (no `onPick`), prefilled from the best set.
  The trainer looks up a percentage and types it into the start weight or `GoalSheet` as today.
  `HistoryPanel` (wide screens) gets the same line.
- On a trainer's view of a client's space, this is the client's history, as the card already is.

## data model
No new record kind, no new fields on any stored record, no Dexie version bump, no migration.
Calculator inputs live in component state and are gone when the screen or sheet closes.

### `src/domain/stats.ts` (derived, not stored)
- `Session.best1rmSet?: { weight: number; reps: number }`: the set `summarize` took `best1rm`
  from (ties: the first, as today's `>` keeps the first).
- `Records.best1rm?: { value: number; date: number; weight: number; reps: number }`
  (`recordsOf` copies `best1rmSet` with the value). Every current reader only uses
  `value` and `date`, so this is additive.
- `export const estimate1rm = (w: number, r: number): number | undefined` =
  `round1(e1rm(w, r))` (undefined stays undefined). `summarize` and `newRecords` switch to it
  (they already compute exactly this, inline), so there's one definition of "the e1RM of a
  set" for charts, records, PR toasts and the calculator.
- `export const show1rm = (v: number): number => Math.round(v)`: the whole-number display that
  `recordRows` (`history.tsx:52`) and the chart's `fmt` (`Progress.tsx:211`) do inline today.
  Both move to it, and the calculator uses it. A value is always rounded once to one decimal,
  then to a whole number for display, never straight from the raw estimate: 100.45 is 100.5 →
  101 everywhere.

### `src/domain/oneRm.ts` (new, pure)
```ts
export const PERCENTS = [100, 95, 90, 85, 80, 75, 70, 65, 60, 55, 50] as const;
export const MAX_EST_REPS = 12; // same limit as e1rm

/** The weight that `reps` reps estimates to `oneRm` (Epley inverted). 1 rep: the max itself. */
export function weightForReps(oneRm: number, reps: number): number; // reps === 1 ? oneRm : oneRm / (1 + reps / 30)

/** About how many reps a % of max is good for: floor(30 × (100/pct − 1)), 1 at 100%, capped "12+". */
export function repsAtPercent(pct: number): number | '12+';

export interface Rounding { set?: PlateSet; step: number } // set: on a bar; step: without one
export interface TableRow { label: string; exact: number; weight: number; perSide?: number[]; reps?: number | '12+'; pct?: number }

/** The loadable weight nearest `w`: on a bar the nearer of loadFor's below/above (ties: below);
 *  under the bar: the bar; past MAX_TOTAL: below. Without a bar: nearest multiple of step. */
export function roundToLoad(w: number, r: Rounding): { weight: number; perSide?: number[] };

export function percentTable(oneRm: number, r: Rounding): TableRow[];
export function repMaxTable(oneRm: number, r: Rounding): TableRow[]; // reps 1..12
/** The row to outline: % table, the row whose pct is nearest weight/oneRm; rep table, the reps entered (≤12). */
export function nearestRow(rows: TableRow[], set: { weight: number; reps: number }, oneRm: number): number;

/** Default step when not on a bar: the exercise's increment if > 0, else 5 lb / 2.5 kg. */
export function stepFor(unit: Unit, increment?: number): number;
```
The tables are built from the one-decimal estimate (`estimate1rm`), not the whole number
shown, so the 100% row can read 215 when the header says 216 (215.8 isn't loadable; 215 is
nearer than 220). That's what the `≈` mark is for.

worked examples (lb, barbell 45, default plates 45 35 25 10 5 2.5):
1. 185 × 5 → e1rm 215.83 → `estimate1rm` 215.8 → shown **216**, the same as the progress tab's
   record for that set. 100% → 215.8 → 215 (45 · 35 · 5), `≈`. 80% → 172.64 → below 170 / above
   175, 175 is nearer → **175** (45 · 10 · 10), `≈`, about 7 reps. 50% → 107.9 → 105 or 110,
   110 is nearer → **110** (25 · 5 · 2.5), `≈`.
2. 225 × 1 → 225, "a single: that's your 1RM". 90% → 202.5 can't be loaded (5 lb steps);
   200 and 205 are equally near → the tie goes down → **200** (45 · 25 · 5 · 2.5).
3. 100 kg × 3 (kg plates 25 20 15 10 5 2.5 1.25, bar 20) → 110 → 90% 99 → **100** (25 · 15),
   rep maxes: 1 → 110, 3 → 100 (99.999… in floating point: `loadFor` works in hundredths, so it's
   exact, no `≈`), 5 → 94.3 → **95** (25 · 10 · 2.5).
4. dumbbell press, per side, 30 lb × 10 → 40 lb / side; no bar, step 5 → 80% 32 → 30, `≈`.
   Plates aren't shown (`usesBar` is false for per-side weights).
5. 135 × 13 → no estimate, no table.
6. 0 × 5, or reps 0 → "enter a weight and reps".
7. 2,500 lb × 1 (silly) → plates line says "too heavy to work out" (`loadFor` stops at
   `MAX_TOTAL`); weights still shown, rounded to step.

### `src/ui/router.ts`
- `Route` adds `{ name: '1rm'; key?: string }`; `parseRoute` `case '1rm'`; `href` `#/1rm` /
  `#/1rm/<encoded key>`. Old links aren't affected.

## schema / sync
None. No record kinds, no `supabase/schema.sql` change, nothing in `kinds.ts`, no
`records_kind_check` or `schema.test.ts` changes, `EXPORT_VERSION` unchanged, nothing in the
CSV. A trainer opening a client's space computes from the client's logs on the trainer's phone,
which the trainer could already see (phase 6).

## edge cases
- **units**: the history's unit is the newest exercise's (`ExerciseHistory.unit`); the logger
  shows the exercise's own unit. Prefill converts with `weightIn` (whole lb, half kg), so a kg
  history read on a lb exercise gives a rounded best. The caption says `from 84 kg × 5 (185 lb)`
  when it converted.
- **no history**: no chips; the logger falls back to the goal; the progress page has no tile
  (no best1rm) so no entry; the standalone screen starts empty.
- **only high-rep sets** (every set > 12 reps): no `best1rm` record, so no prefill from best;
  the "last" chip still fills, and the calculator shows the over-12 message.
- **bodyweight-ish weight_reps logged at 0**: `e1rm` needs weight > 0, so no estimate.
- **deleted programs**: `buildHistories` already skips them, so the best set can't come from a
  deleted program; restoring brings it back.
- **templates**: no logs, nothing to prefill.
- **bar under the % weight**: 50% of a 60 lb max on a 45 lb bar → 30 → "less than the bar"; the
  weight row shows 45 (the bar) with `≈`, plates line "just the bar".
- **custom plates without small plates** (e.g. only 45s): rows collapse to the same few weights;
  that's correct and shows why. Adjacent rows with the same weight are kept (the % differs).
- **kg plates with 1.25s** give 2.5 kg steps; lb with 2.5s give 5 lb steps; the calculator
  doesn't invent smaller jumps.
- **typed decimals**: 102.5 × 4 → fine. Weight is clamped to 0–`MAX_TOTAL`, reps to 1–30.
- **paused workout**: rows aren't buttons in the logger sheet (nothing can be changed while
  paused, same as the steppers).
- **set already logged**: tapping a logged set to edit it makes it the active set, so a pick
  goes to it, as editing via steppers does today.
- **interval / time / reps-only**: no "% 1RM" button, no record tile, not listed in the
  standalone picker.
- **trainer in a client's space, logger**: a trainer can open the logger on a client's space
  today; the sheet works the same (and a pick only edits the stepper).
- **a phone on an older version**: nothing synced changes, so nothing to reconcile.

## files to touch
- `src/domain/stats.ts` (+ test): `estimate1rm`, `show1rm`, `Session.best1rmSet`,
  `Records.best1rm.weight/reps`; `summarize` and `newRecords` use `estimate1rm`.
- `src/domain/oneRm.ts` (+ `oneRm.test.ts`): tables, inverse, rounding.
- `src/domain/history.ts` (+ test): `bestFill(h, unit): QuickFill | undefined`, the
  best-1RM set as a chip (beside `quickFills`).
- `src/ui/components/OneRm.tsx`: `OneRmCalculator`, `OneRmSheet` (a `BottomSheet` around it).
- `src/ui/screens/OneRm.tsx`: `OneRmScreen` with the exercise picker.
- `src/ui/router.ts`, `src/App.tsx`: the `1rm` route.
- `src/ui/screens/Progress.tsx`: button on the tab; tile + link on `ExerciseProgress`; chart
  `fmt` uses `show1rm`.
- `src/ui/history.tsx`: `recordRows` uses `show1rm` and adds `from 185 × 5`; the 1RM line on
  `HistoryCard` / `HistoryPanel`.
- `src/ui/screens/Logger.tsx`: "% 1RM" button, the sheet, `picked` → `ActiveSet`.
- `src/ui/screens/ExerciseDetail.tsx`: nothing beyond `HistoryCard` (shared).
- `e2e/one-rep-max.spec.ts`.
- `workouts-plan.md` (phases list) and `GLOSSARY.md` (terms below) when the phase lands.

## tests
unit (vitest):
- stats: `estimate1rm` equals what `summarize` stored before the refactor on the existing
  fixtures; `show1rm(round1(100.45))` is 101 (the double rounding is pinned); `best1rmSet` and
  `Records.best1rm.weight/reps` point at the right set, ties keep the earlier set, across
  sessions and unit conversion.
- oneRm: `weightForReps` inverts `e1rm` for 1–12 reps (`estimate1rm(weightForReps(x, r), r)`
  within 0.1 of `x`); `repsAtPercent` values (100 → 1, 90 → 3, 80 → 7, 70 → 12, 65 → "12+");
  `roundToLoad` exact, nearest above, nearest below, tie goes below, under the bar, past
  `MAX_TOTAL`, no bar with step 5 / 2.5 / an exercise's 2.5 increment; the worked examples above
  as table snapshots; `nearestRow`.
- history: `bestFill` in the history's unit and converted; none when no `best1rm`.
- agreement: for a synthetic history, the calculator's header for the prefilled best set
  (`show1rm(estimate1rm(best.weight, best.reps))`) equals `recordRows`'s "best est. 1RM" value,
  for lb, kg and converted histories. This is the test that keeps the two screens in step.
- router: `#/1rm` and `#/1rm/<key>` parse and round-trip through `href`.

e2e (playwright, 390×844, synthetic data only):
- `one-rep-max.spec.ts`:
  1. log 185 × 5 on a barbell squat in a fresh program; progress tab → the exercise → the
     "best est. 1RM" tile reads 216 lb → tap → sheet shows `est. 1RM 216 lb`, the 80% row
     `175 lb` and `45 · 10 · 10 / side`.
  2. next week's logger → "% 1RM" → tap the 80% row → the open set's weight stepper shows 175,
     nothing is logged; ✓ logs 175. Logging a hit set without opening the sheet is still 2 taps.
  3. progress tab → "1RM calculator" → type 100 kg × 3 (switch to kg) → 110 kg; switch the bar
     to 15 kg → the plates line changes; reload `#/1rm` → inputs are empty again (nothing saved).
  4. type 135 × 13 → the over-12 message and no table.

## privacy & security
- Nothing new is stored or sent: no record kinds, no fields, no network calls. The privacy
  policy (`src/legal/privacy.html`) doesn't change. The tool reads logs the person (or their
  trainer) can already see.
- The route key is a `historyKey` (a normalised exercise name), same as `#/progress/<key>`;
  no new data in URLs.
- Inputs are clamped numbers rendered as text; no HTML from input.

## glossary (proposed; to add to `GLOSSARY.md` when this ships)
- **Estimated 1RM** (e1RM): the most someone could lift once, estimated from a set of 12 reps
  or fewer with the Epley formula and kept to one decimal; shown as a whole number. A single
  is its own estimate. _Avoid_: max (on its own), PR (a PR is any record).
- **Best set** (of a lift): the logged set with the highest estimated 1RM; what "best est. 1RM"
  and the calculator start from. Not the heaviest set (that's the "heaviest" record).
- **Percentage table**: an estimated 1RM's 50–100% in 5% steps, each rounded to a weight the
  bar can be loaded to, with the plates.
- **Rep maxes**: the weight estimated for 1 to 12 reps at an estimated 1RM.
- **Training max** (only if open question 1 is taken up): a number a program's percentages are
  taken from, set by the trainer (often 90% of an estimated 1RM). _Avoid_: 1RM for this.

## open questions
1. **Program goals as % of 1RM?** (e.g. 5/3/1, "4 × 6 @ 75%"). Recommend **no, not as stored
   goals, in this phase.** Goals today are absolute weights generated by `generatePlans`
   (`src/domain/goals.ts`) from a start weight and a progression; a percentage goal needs (a) a
   stored training max per lifter and lift (a new field on `Exercise` or a new record kind,
   kinds/SQL/sync/import changes), (b) a rule for when the max moves (every new e1RM? only when
   the trainer says?), which competes with double progression and phase 21's effort
   progression, and (c) a decision on assigned copies: the trainer's program would be in %,
   each client's copy needs its own max. The plan's ≤2-tap logging and "goals are generated
   unless overridden" rules both still hold with it, but it's a phase of its own (a "percentage
   progression" type with `trainingMax`). The cheap middle ground, if wanted sooner: a "fill from
   % of best 1RM" row in `GoalSheet` and the start-weight field (70 · 75 · 80 · 85 %), which
   writes an ordinary absolute weight. Owner to pick: none / the fill row / a full percentage
   progression phase.
2. **One formula or a choice?** Recommend **Epley only**: the progress chart, the PR toast
   (`newRecords`) and the records already use it, and a picker would make the calculator
   disagree with them or need all three to follow a setting. Brzycki and Epley differ by under
   2% up to ~6 reps. If a choice is wanted, it should be an account setting that every e1RM
   reader uses, not a calculator toggle.
3. **Round to nearest, or always down?** Recommend **nearest, ties down.** Warm-ups round down
   (a warm-up should never be heavier than planned), but a % row is a target; always-down
   would make 80% of 215.8 read 170 when 175 is closer. The `≈` mark shows it isn't exact.
4. **Where does the standalone entry live?** Recommend the progress tab (it's about your
   numbers) rather than the workout tab's "⏱ timers" row (`Today.tsx:101`), which is about
   doing a workout. The logger covers the mid-workout case.
5. **Should the logger's pick also set reps** (e.g. the 85% row sets 5 reps)? Recommend
   **weight only**: reps are the program's goal, and the lifter picked a load, not a new plan.

## suggested slices
1. **one estimate**: `estimate1rm`, `show1rm`, `best1rmSet` and `Records.best1rm.weight/reps`;
   `summarize`, `newRecords`, `recordRows` and the chart use them; the agreement test. No UI
   change beyond "from 185 × 5" on the record tile.
2. **calculator**: `oneRm.ts` + tests, `OneRmCalculator`, the `#/1rm` screen and the progress
   tab button, the tile → sheet on `ExerciseProgress`, e2e parts 1, 3 and 4.
3. **in the logger and the editor**: "% 1RM" in the logger with picks into the open set, the
   1RM line on `HistoryCard`/`HistoryPanel`, e2e part 2.
