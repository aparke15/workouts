# phase 21: effort and autoregulation

## goal
Let a program react to how training actually went, not only to whether the reps were hit. The
lifter can say how hard a set was (RPE) on the exercises where the trainer wants it, without
slowing down a normal set. The trainer gets one more progression type driven by that effort,
deload weeks that don't knock goals off course, and a flag on the progress tab when a lift has
stopped moving.

## scope
in:
- `SetLog.rpe`: optional effort per set, entered on the logger when the exercise asks for it.
- `Exercise.effort`: per-exercise toggle (off by default); always on for effort progression.
- progression type `effort`: next week +increment when last work week's top set hit its goal at
  or under `Progression.targetRpe`; otherwise hold.
- deload weeks on the program (`Program.deloadWeeks`, `deloadWeightPct`, `deloadSetsPct`);
  generated goals follow them; the weight chain and progression skip over them.
- stall detection (pure, computed on the phone) on the progress tab and the exercise's progress
  page, with suggestions: deload, change rep range, swap.
- RPE in the CSV export and beside logged sets.

out (non-goals):
- load drops when RPE runs high ("back off"), RPE-based e1RM, RPE charts.
- half steps (7.5) in the logger UI; the data allows them (imports, later phases).
- one-tap "apply" of a stall suggestion (it links to the editor instead).
- stall flags on the clients overview (phase 23 reuses `stallOf`), dismissing flags, push alerts.
- per-exercise deload percentages; deloading reps or time (only weight and set count).

## user stories
- as a lifter, I tap ✓ set complete as before; on an effort exercise I may tap one chip first.
- as a lifter, I see "deload week · 60%" at the top of the day so lighter goals aren't a surprise.
- as a trainer, I turn on RPE for the exercises where I care, and leave it off elsewhere.
- as a trainer, I pick "effort" progression with target RPE 8 so weight goes up only when the top
  set felt manageable.
- as a trainer, I mark week 4 (and week 8 after adding a cycle) as a deload, and week 5 picks up
  where week 3 left off.
- as a trainer, the progress tab of my client's space tells me which lifts haven't moved in three
  weeks and what to try.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `border-line`, `bg-hit/10`,
`text-miss` …) so the 26 themes and high contrast keep working.

**logger** (`src/ui/screens/Logger.tsx`, `ActiveSet`)
- When `tracksEffort(ex)`: under the steppers, a labelled row "how hard? (RPE)" with five chips
  6 7 8 9 10 (each ≥48px tall, `aria-pressed`), a small caption under each: "4 left" … "0 left"
  (reps in reserve = 10 − RPE), so RIR people read it too.
- Nothing is preselected. ✓ set complete with no chip logs `rpe: undefined`: a hit set is still
  2 taps (open exercise, ✓). Tapping the pressed chip unselects it.
- Editing a logged set preselects its `rpe`; "reset to goal" doesn't touch effort.
- Skip logs no effort (the row is ignored). Interval metric: no row (`tracksEffort` false).
- Effort progression with no chip: a one-line hint under the row, "no RPE: next week holds", only
  on the top-weight set of the week (cheap to compute from the plans), never a blocker.
- `SetRow`: a logged set with effort shows "@8" after the actual ("185 × 5 @8").
- Superset: each exercise's active set has its own row; the chip doesn't change the round flow.
- Deload week: header sub reads "week 4 · deload"; goals are the deload goals, nothing else differs.

**exercise form** (`ExerciseForm.tsx`)
- progression `Segmented` gains a fourth option "effort" (labels: none · weekly + · double ·
  effort; fits 4×~80px). Weighted only, like today.
- With "effort": a "target RPE" `Segmented` 6 · 7 · 8 · 9 (default 8) under increment; help text
  "adds weight next week when the top set hits its goal at RPE 8 or easier."
- A "log effort (RPE)" checkbox for every non-interval metric, styled like `PerSideField` rows,
  hint "an optional tap per set". Checked and disabled while progression is "effort".
- `fmtProgression` (`src/ui/format.ts`): "effort, +5 lb at RPE ≤ 8".

**program editor** (`ProgramEditor.tsx`, weeks section; only when `canEdit`)
- Under the − week / + week row: "deload weeks" and a horizontal strip of week chips like the
  week tablist in `ExerciseDetail.tsx:112` (`h-11 min-w-11`, `aria-pressed`). Tap toggles; a
  deload chip is filled with the `miss` color and a "D" subscript, so it isn't color-only.
- Under the strip, when any week is marked: "60% weight · half the sets ›" opens a `BottomSheet`
  (one level) with two `Segmented`: weight 50 · 60 · 70 · 80 %, sets half · ⅔ · all.
- Toggling regenerates goals (`regenerate`). Not destructive: tap again to undo, no toast. A note
  under the strip: "logged weeks keep their goals."
- Client in a trainer's space: strip shown read-only (marked weeks only), no sheet.

**exercise detail** (`ExerciseDetail.tsx`)
- Week chips show the "D" mark on deload weeks; the week header says "deload · 60% · half the sets".
- `GoalSheet` in a deload week offers only "this week only" (a deload value must not propagate).

**today** (`Today.tsx`): the week line reads "week 4 of 8 · deload" when it is one.

**progress tab** (`Progress.tsx`)
- Above "exercises", for whoever can edit programs in the shown space (`sp.role === 'trainer'`,
  personal spaces included; see `Progress.tsx:143` for the role check): a "stalled" section, one
  row per stalled lift: name, "no rise in est. 1RM since Nov 12 · 4 sessions", the first
  suggestion in `text-miss`. Tap → that exercise's progress page. Hidden when none stall.
- The exercise row in the list gets a small "stalled" pill.
- `ExerciseProgress` page: a card "stalled since Nov 12" listing all suggestions; "swap" lists up
  to three `similarTo` names; "open in program" goes to `ExerciseDetail` for the newest live
  exercise with this history key in an active program (hidden if none).
- Clients in a trainer's space don't see the flags (open question 3).

## data model
All new fields are optional on existing kinds: no new record kind, no Dexie version bump, no
migration (missing = off / not deload / no effort). Space records only; nothing in account records.

`src/domain/types.ts`
```ts
export type ProgressionType = 'none' | 'fixed_increment' | 'double_progression' | 'effort';
interface Progression { …; /** For 'effort': RPE the top set must be at or under. Default 8. */ targetRpe?: number }
interface Exercise    { …; /** Ask for RPE on each set. Effort progression implies it. */ effort?: boolean }
interface SetLog      { …; /** RPE 1–10 (halves allowed). Unset: not given. */ rpe?: number }
interface Program     { …; /** Deload weeks, ascending, unique, each ≤ weeks. */ deloadWeeks?: number[];
                         /** % of the goal weight in a deload week. Default 60. */ deloadWeightPct?: number;
                         /** % of the sets in a deload week (rounded up, at least 1). Default 50. */ deloadSetsPct?: number }
```

validation (`src/domain/kinds.ts`, shared by sync and import):
- exercises: `oneOf(p.type, [...,'effort'])`, `opt(p.targetRpe, v => num(v, 5, 10))`,
  `opt(d.effort, boolean)`.
- setLogs: `opt(d.rpe, v => num(v, 1, 10) && Number.isInteger(v * 2))`.
- programs: `opt(d.deloadWeeks, v => Array.isArray(v) && v.length <= LIMITS.weeks && v.every(week)
  && strictly ascending)`, `opt(d.deloadWeightPct, v => int(v, 30, 100))`,
  `opt(d.deloadSetsPct, v => int(v, 25, 100))`.

writes (`src/db/repo.ts`):
- `Actuals.rpe`; `logSet` writes `rpe` in `fields` (both branches, so clearing works).
- `setDeloadWeek(programId, week, on)`, `setDeloadAmounts(programId, weightPct, setsPct)`: update
  the program, then `regenerate`.
- `addCycles`: repeat deload weeks: `w` is deload if `w − cycle` is (same as `weekSetCounts`).
  `addWeek` does not copy. `removeLastWeek` drops weeks > new length.
- `copyProgram` / `createProgram` input carry the three deload fields; `copyForAssigning`
  (`src/domain/assign.ts:43`) already spreads the program, so assigning keeps them.
- `regenerate` passes `deloadOf(program)` into `generatePlans`; so does `assign.ts:77`.

export/import (`src/db/io.ts`): records are exported whole, so the fields ride along; import
checks them with `isValidRecord`. `EXPORT_VERSION` stays 1 (old files import unchanged). CSV
(`setsCsv` in `stats.ts`): append an `rpe` column at the end, so existing sheets keep their columns.

undo / deleted programs: `logSet` is already one undoable operation recording changed rows
(phase 19), so `rpe` undoes with the set; deload toggles aren't wrapped. Stall detection reads
`buildHistories`, which already drops deleted programs (`stats.ts`, and `liveTraining` in
`loadStatsInput`), so a deleted program's sessions never cause or hide a stall; restoring it
brings them back.

mixed app versions: an old app's `isValidRecord` rejects `progression.type: 'effort'`
(`replicator.ts:131` skips it), and ignores deload fields, so an old phone in the same space would
regenerate deload weeks' plans back to full goals. The existing update toast covers this; the
release note says "update every phone".

## server (supabase/schema.sql)
One change. The server doesn't check record shapes, so `rpe`, `effort`, `targetRpe` and the
deload fields need nothing: trainers write programs and exercises; clients write set logs.
- Client exercise edits are already cut down to `weekSetCounts` for exercises the client didn't
  create (`push_records`, ~line 873), so a client can't turn effort on or change the target.
- Client program edits keep only a longer `weeks` and `cycleWeeks` (~line 862). That would drop
  the deload weeks a client's `addCycles` repeats into new cycles. Extend that `jsonb_build_object`
  with `'deloadWeeks'`: the stored array plus only incoming numbers > the stored `weeks` and ≤ the
  new `weeks` (each `jsonb_typeof = 'number'`, sorted, distinct); `null` (stripped) when empty.
  A client still can't add or remove a deload week inside the existing program. The statement
  keeps its `where i.kind = 'programs' and r.space_id = p_space and r.kind = 'programs' and r.id = i.id`.
- No new kind, so `records_kind_check` and `schema.test.ts`'s kind lists don't change. Re-run the
  file before deploying (idempotent `create or replace`/`drop … if exists` as today).

## domain logic
`src/domain/effort.ts` (new, pure)
- `tracksEffort(ex: Exercise): boolean` = `ex.metric !== 'interval' && (ex.effort === true ||
  ex.progression.type === 'effort')`.
- `rirOf(rpe: number): number` = `10 − rpe` (caption only).
- `topSet(plans: SetPlan[], logs: SetLog[]): { plan: SetPlan; log: SetLog } | undefined`: among
  done logs, heaviest `actualWeight`, ties → more reps, then higher `setNumber`.
- `effortEarnedBump(plans, logs, metric, targetRpe = 8): boolean`: top set exists, `hitGoal(metric,
  effectiveGoal(plan), log)`, `log.rpe !== undefined && log.rpe <= targetRpe`.

`src/domain/deload.ts` (new, pure)
- `interface Deload { weeks: ReadonlySet<number>; weightPct: number; setsPct: number }`;
  `deloadOf(p: Program): Deload | undefined` (defaults 60/50; undefined when no weeks).
- `deloadWeight(w: number, pct: number, unit: Unit): number`: `w × pct/100` rounded to the nearest
  step: lb 5 (1 under 45), kg 2.5 (0.5 under 20). `105 lb @60%` → 63 → 65; `20 lb` → 12.
- `deloadSets(n: number, pct: number): number` = `n === 0 ? 0 : max(1, ceil(n × pct/100))`.

`src/domain/goals.ts`
- `setCountForWeek(ex, week, deload?)`: `ex.weekSetCounts[week] ?? (deload week ?
  deloadSets(ex.defaultSets, pct) : ex.defaultSets)`. An explicit per-week count wins, so adding a
  set mid-workout in a deload week (`changeSetCount`, `repo.ts:591`) still works.
- `GenerateInput.deload?: Deload`. In `generatePlans`, for a week `w` in `deload.weeks`:
  - goals: base chain as for any week but **no bump**; weight → `deloadWeight(base.weight, pct,
    progression.unit)`; reps/time unchanged (top of range or carried); count from `setCountForWeek`.
  - chain: the week is transparent: `prev` is **not** replaced (frozen or not), and a `propagate`
    override in it doesn't carry (`nextChain` isn't consulted).
  - frozen deload weeks keep their goals as today and still follow set-count changes when ≥
    `currentWeek`.
- For a non-deload week, the bump looks at `lastWork(w)`: the greatest week in `[from, w)` not in
  `deload.weeks` (no such week → no bump). Double progression calls `weekEarnedBump` on that
  week's plans/logs; effort calls `effortEarnedBump`; fixed increment bumps once.
- Only `weight_reps` progresses (unchanged); `effort` on other metrics behaves like `none`.

worked examples (3 sets, 8-12, start 100 lb, +5):
1. double, deload week 4 (60%, half): W1 all 12 → W2 105; W2 a miss → W3 105; W3 all 12 → W4
   deload 2 × 65 × 12 (from 105, not 110); W5 checks W3 → 110 × 12, 3 sets. If W3 had a miss,
   W5 = 105. W4's logs never matter.
2. deload week 1 (= `from`): W1 2 × 60; W2 starts from `initial` 100, no bump (no work week before).
3. two deloads in a row (4, 5): both 65; W6 checks W3.
4. override: W3 set 1 edited to 110, propagate → W4 deload 65/65 (from 110 → 66 → 65 for set 1,
   63 → 65 for others); W5 set 1 starts from 110 (+bump if W3 earned it). An override made in W4
   only changes W4.
5. effort, target 8, 3-5, start 200: W1 top 200 × 5 @7 → W2 205. W2 top 205 × 5 @9 → W3 205. W3
   top 205 × 5, no RPE → W4 205. W4 top 205 × 4 @6 (goal 5) → W5 205. W5 all skipped → W6 205.
6. effort with per-set overrides: W1 set 3 overridden to 210 × 3; top set is set 3; hit 210 × 3 @8
   → bump (+5 on the chain, so W2 sets 1–2 205; set 3 210+5 only if the override propagated).
7. per side: weights are one side's (`perSide.weight`); bumps and deload % apply to that number.
8. superset: each exercise progresses on its own; deload halves each exercise's sets, so rounds
   shrink together when counts match.
9. timed / reps-only: deload halves sets, goals unchanged; effort progression ignored; RPE may
   still be logged.
10. marking a past logged week as deload after the fact: its goals don't change (frozen), but it
    stops feeding the chain, so future unlogged weeks regenerate from the week before it.

`src/domain/stats.ts`
- `Session.deload?: boolean` (from the program's `deloadWeeks` in `buildHistories`);
  `LoggedSet.rpe?: number` (for "@8" on the sessions list).

`src/domain/stall.ts` (new, pure)
```ts
export const STALL_DAYS = 21, LOOKBACK_DAYS = 56, STILL_TRAINING_DAYS = 14;
export type StallSuggestion = 'deload' | 'repRange' | 'swap';
export interface Stall { since: number; best: number; sessionsSince: number; suggestions: StallSuggestion[] }
export function measureOf(metric: Metric, s: Session): number | undefined; // weight_reps: best1rm ?? top.weight; reps_only: mostReps; time: longest; interval: undefined
export function stallOf(h: ExerciseHistory, now: number): Stall | undefined;
export function stalledLifts(hs: Iterable<ExerciseHistory>, now: number): { h: ExerciseHistory; stall: Stall }[]; // oldest `since` first
```
rules for `stallOf`:
- sessions in the last `LOOKBACK_DAYS`, not `deload`, with a measure; oldest first.
- walk with a running best; `since` = date of the last session that beat it (the first counts).
- stalled iff `now − since ≥ STALL_DAYS`, ≥3 sessions after `since`, and the newest session is
  within `STILL_TRAINING_DAYS` (a lift that's been dropped isn't "stalled").
- suggestions: `deload` first if no deload session of this history in the lookback; then
  `repRange` (weight_reps / reps_only / time); then `swap`.
- examples: e1RM 100, 104, 104, 103, 104 weekly → since = 2nd session; flagged on the 5th if it's
  ≥21 days later. 100, 104, 104, 105 → not stalled. A deload session at 70 is ignored, not a drop.
  Four sessions all 100 over 4 weeks → since = 1st, flagged. Reps 15 (no e1RM) → top weight used.

## files to touch
- `src/domain/types.ts`: new fields and progression type.
- `src/domain/kinds.ts`: checks for the new fields.
- `src/domain/effort.ts` (+ test): `tracksEffort`, `topSet`, `effortEarnedBump`, `rirOf`.
- `src/domain/deload.ts` (+ test): `deloadOf`, `deloadWeight`, `deloadSets`.
- `src/domain/goals.ts` (+ test): deload weeks, `lastWork`, effort bump, `setCountForWeek`.
- `src/domain/assign.ts`: pass `deloadOf(program)` to `generatePlans`.
- `src/domain/stats.ts` (+ test): `Session.deload`, `LoggedSet.rpe`, CSV `rpe` column.
- `src/domain/stall.ts` (+ test): stall detection and suggestions.
- `src/db/repo.ts` (+ test): `Actuals.rpe`, deload setters, `addCycles`/`removeLastWeek`/`copyProgram`.
- `src/db/stats.ts`: pass `rpe` through `logSetWithOutcome`.
- `src/ui/screens/Logger.tsx`: effort chips, "@8", deload header.
- `src/ui/screens/ExerciseForm.tsx`: effort option, target RPE, log-effort checkbox.
- `src/ui/format.ts`: `fmtProgression` for effort; "@8" helper.
- `src/ui/screens/ProgramEditor.tsx`: deload strip and amounts sheet.
- `src/ui/screens/ExerciseDetail.tsx`: deload marks; week-only goal edits in deload weeks.
- `src/ui/screens/Today.tsx`: "deload" on the week line.
- `src/ui/screens/Progress.tsx`: stalled section, pill, card on `ExerciseProgress`.
- `supabase/schema.sql`: client cycle merge keeps new deload weeks.
- `src/sync/schema.test.ts` (or the PGlite sync tests): client merge of `deloadWeeks`.
- `src/legal/privacy.html`: mention effort.
- `e2e/effort.spec.ts`, `e2e/deload.spec.ts`, `e2e/stall.spec.ts`; `GLOSSARY.md`: add **deload
  week**, **effort (RPE)**, **stalled lift**.

## tests
unit (vitest):
- goals: deload week goals (weight %, rounding, half sets, 0 sets stays 0, explicit week count
  wins); week after deload uses the last work week for double/fixed/effort; deload at `from`;
  consecutive deloads; propagate override in a deload week doesn't carry; frozen deload week is
  pass-through; marking a past week deload regenerates only unfrozen weeks; non-weight metrics.
- effort: `topSet` ties; bump at = target, hold above, hold with missing RPE, hold on missed reps,
  hold when nothing logged; overridden goal is the bar.
- deload: `deloadWeight` steps for lb/kg and small weights; `deloadSets`.
- stall: the examples above; deload sessions skipped; dropped lift not flagged; reps > 12 uses top
  weight; time and reps-only; deleted program's sessions don't count (via `buildHistories`).
- kinds/validate: accepts new fields; rejects `rpe: 11`, `rpe: 7.3`, `targetRpe: 4`, unsorted or
  out-of-range `deloadWeeks`, `deloadWeightPct: 20`.
- repo: `logSet` stores and clears `rpe`; undo restores it; `addCycles` repeats deload weeks;
  `removeLastWeek` prunes; `copyProgram` keeps deload; export → import round trip keeps fields.
- sync (PGlite, ADR 0001): a client's cycle push keeps stored deload weeks and adds only new-week
  ones; a client can't add one inside the program; trainer pushes deload fields unchanged.
- CSV: `rpe` is the last column, empty when unset.

e2e (playwright, 390×844):
- `effort.spec.ts`: add an exercise with effort progression (target 8, start 100); week 1: log
  set 1 with chip 7 and the rest with ✓ only (2 taps, no chip) → week 2 goal holds; log a week
  with RPE ≤ 8 on the top set → next week +5. "@7" shows on the set row.
- `deload.spec.ts`: from a template, mark week 2 deload in the editor → week 2 shows "deload",
  60% goals and half the sets; log week 1 hitting the top, log week 2 → week 3 is week 1 + 5.
- `stall.spec.ts`: import a synthetic program export with logs over five weeks (`page.clock` fixed
  "now"), open progress → "stalled" row → page shows the suggestions; as a client of that space
  (trainer fixture), the section is absent.

## privacy & security
- privacy policy (`src/legal/privacy.html` line 30): "the weights, reps, rounds and times you log"
  → add "and how hard a set felt (RPE)". Who sees it is unchanged: the trainer already sees the
  sets logged in their space. Stall flags are computed on the phone and not stored.
- account deletion already strips a user's set logs to ids (`schema.sql` ~line 384), RPE included.
- threats: new values are bounded numbers checked by `isValidRecord` on every pull and import; the
  SQL change touches only the client branch and can only add deload weeks past the stored length
  (no way to clear or move a trainer's deload); CSV `rpe` is numeric (still goes through `csvCell`).

## open questions
1. RPE or RIR as the one effort scale, or per trainer? **Recommend RPE stored, one scale for
   everyone**, with "n left" (RIR) printed under each chip. A per-trainer choice means a setting
   that follows the program across spaces and two code paths for a 1:1 mapping (RIR = 10 − RPE).
2. Half steps (7.5, 8.5) in the logger? **Recommend no for now**: five chips fit one row at 390px
   with 48px targets; nine don't. The data accepts halves.
3. Should a client see their own stall flags? **Recommend no** in a trainer's space (they can't
   change the program; the trainer acts), yes in personal spaces.
4. Deload weight based on the pre-bump or the bumped weight? **Recommend pre-bump** (example 1):
   simpler, and the earned bump lands after the deload.
5. Effort progression: require the goal reps on the top set? **Recommend yes**, or a short set at
   low RPE would add weight.
6. Client-added cycles and deload weeks: **recommend the server change** above over leaving new
   cycles without deloads.

## suggested slices
1. **effort logging**: `SetLog.rpe`, `Exercise.effort`, kinds checks, logger chips + "@8", form
   checkbox, CSV column, privacy line, `effort.spec.ts` (logging part). No progression yet.
2. **effort progression**: `effort.ts`, `ProgressionType 'effort'`, `targetRpe`, `generatePlans`
   bump, form option, `fmtProgression`; unit tests and the rest of `effort.spec.ts`.
3. **deload weeks**: `deload.ts`, program fields, `generatePlans` pass-through and `lastWork`,
   repo setters, editor strip + sheet, today/logger/detail labels, `addCycles` and the
   `schema.sql` client merge with its PGlite test, `deload.spec.ts`.
4. **stall detection**: `Session.deload`, `stall.ts`, progress tab section/pill/card,
   `stall.spec.ts`, GLOSSARY terms.
