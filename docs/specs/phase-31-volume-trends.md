# phase 31: volume trends

## goal
Show whether training is going up, holding or dropping, week by week. Today the progress tab can
say how heavy a lift got (est. 1RM, top set) and how many sets were done in one week, but not
whether the work itself grew over a cycle or across programs. This phase adds weekly **tonnage**
(weight × reps) and **hard sets**, charted overall, per muscle group and per exercise, across
every program in the space, with the same rules everywhere so the numbers agree with each other.
It's read-only: computed on the phone from what's already logged, nothing new is stored.

## scope
in:
- one pure module (`src/domain/volume.ts`) that turns logged sets into **work sets** (load in one
  unit, reps, time, hard or not, muscles) and buckets them into calendar weeks.
- tonnage that counts per side correctly (phase 15): a dumbbell in each hand is two dumbbells, one
  leg at a time is twice the reps. `Session.volume` (the existing per-session "volume" series and
  the "most volume" record) switches to the same rule.
- hard sets: done work sets, minus warm-ups (if phase 25 lands) and easy sets (if phase 21 lands
  and an RPE was given).
- a "volume" screen: overall · muscle · exercise, tonnage or hard sets, 12 weeks · 6 months ·
  1 year · all, with a program-type filter.
- the progress tab: a "tonnage" option in the existing "last 12 weeks" card, a link to the volume
  screen, and the program-type filter on "muscles" (the plan's leftover idea).
- the exercise's progress page: a "weekly" card (tonnage and hard sets per week).
- deload weeks (if phase 21 lands) drawn as such and left out of averages.
- a weekly volume CSV; per-side columns on the existing set CSV.
- a trainer sees the same on a client's space (as the progress tab already works).

out (non-goals):
- body weight in tonnage (push-ups, pull-ups): it would need the body-weight records, which are
  account-level and shared with a trainer only by opt-in (phase 7). See open question 2.
- recommended set ranges per muscle ("10–20 sets/week" bands, MEV/MRV), warnings or coaching
  text about too much or too little volume.
- per-program-week charts ("week 3 of this block"): weeks here are calendar weeks so programs can
  be compared and combined. The per-program report (`ProgramResults.tsx`) is unchanged.
- tonnage on the clients overview (`Clients.tsx`) or comparing clients with each other.
- stored or synced aggregates, caches in IndexedDB, or a server-side query.
- cardio distance/pace and interval "work" totals.

## user stories
- as a lifter, I see this week's tonnage next to workouts, sets and time, and whether it's above
  or below my last four weeks.
- as a lifter, I open "volume", pick "muscle · quads", and see hard sets per week for the last six
  months, across the two programs I ran.
- as a lifter, my dumbbell bench (2 × 30 lb × 10) counts as 600 lb, not 300.
- as a lifter, my deload week shows as a deload, not as a scary drop.
- as a lifter, I export weekly volume to a spreadsheet.
- as a lifter with a strength and a mobility program, I filter "muscles" to strength only.
- as a trainer, on my client's space I see the same charts, in my own unit, to check that the
  volume I programmed actually got done.

## definitions
All in `src/domain/volume.ts`; the UI never recomputes them.

**counting set** (input): a live `SetLog` (`deletedAt` unset, `done: true`) from a live,
non-template program (`liveTraining` + `latestPerPlan`, as `loadStatsInput` already does,
`src/db/stats.ts:13`) whose exercise has a string name. Skips (`done: false`) never count.

**work set**: a counting set that is not a warm-up. Before phase 25 every counting set is a work
set (phase 20 warm-ups are never logged). If phase 25 lands (`SetLog.type`: `warmup | drop |
failure | amrap`, unset = normal; see its "what each type counts toward" table, which this
follows for volume and sets per muscle):
- warm-up → not a work set (no tonnage, no sets, no hard sets).
- drop set → a work set; tonnage counts. Each logged drop is its own `SetLog`, so it would count as
  a hard set too; see open question 4 (recommend: only the first set of a drop chain is hard).
- failure, AMRAP → work sets; failure is always hard (whatever the RPE).
The rule lives in one function, `isWorkSet(log)`, so phase 25 changes one place.

**load** of a weighted work set (metric `weight_reps`, `actualWeight > 0`), in the display unit:
`convert(actualWeight, ex.progression.unit, unit) × (perSideOf(ex).weight ? 2 : 1)`.
`perSideOf` (`src/domain/perSide.ts`) gives what was chosen or the guess, the same answer the
logger shows "/ side" from, so the chart agrees with what the lifter saw.

**reps** of a work set: `actualReps × (perSideOf(ex).amount ? 2 : 1)`; time likewise doubles.
(Walking lunges logged as "10 / side" are 20 reps of the load.)

**tonnage** of a work set = load × reps; 0 when either is missing. So:
- `weight_reps` with weight: counts. Weighted pull-ups and dips count the added weight only.
- `weight_reps` with no or 0 weight (logged as bodyweight): 0 tonnage, still a set and hard set.
- `reps_only`, `time`, `interval`: 0 tonnage; they show in sets, hard sets, reps and time.
- assisted exercises (name matches `/\bassisted\b/i`, e.g. "assisted pull-up" on a machine): the
  weight is help, not load, so 0 tonnage. One regex, beside `UNILATERAL` style patterns.

**hard set**: a work set that isn't known to be easy. Before phase 21 every work set is hard.
With phase 21's `SetLog.rpe`: a set with `rpe < HARD_RPE` (7, i.e. 4+ reps left) is not hard; no
RPE given means hard (most sets won't have one, and the lifter chose to log it as a work set).
Interval sets count as one hard set each. Phase 25 failure sets are always hard.

**week**: the calendar week of the set's own `date`, `weekStart` (`src/domain/stats.ts`, Sunday,
local time) — the same weeks as the weekly bars, the calendar and "muscles". Not the program
week: two programs running together, or one ending mid-week, land in the same bucket.

**muscles**: as `muscleWeek` already counts sets (`src/domain/stats.ts`): the library entry's
first muscle gets the whole set, each other muscle half; `cardio` is left out; an exercise the
library doesn't know counts toward overall but no muscle (listed as "not counted"). Tonnage per
muscle uses the same weights (1 and 0.5), so a muscle's tonnage and its sets move together.

**deload week** (only if phase 21 lands): a week where every work set came from a program week in
that program's `deloadWeeks` (`Session.deload` from phase 21). A week mixing a deload and a normal
program (strength deloading, a second program not) isn't a deload week. Deload weeks are drawn
marked and left out of the 4-week average and the "change" line.

**4-week average**: the mean of the four complete weeks before the shown week, skipping deload
weeks and weeks with no work sets (a holiday isn't a crash). Fewer than two such weeks → none.

**display unit**: per exercise, the history's unit (`ExerciseHistory.unit`, the latest exercise
record's, as the exercise page already uses). Overall and per muscle, the viewer's account unit
(`AccountSettings.unit`, default lb). On a client's space the trainer's own unit is used: the
client's settings aren't readable there, and it's the trainer reading. Each converted weight is
rounded once per set (`round1`), never summed then converted, so totals don't drift between units.

worked examples (account unit lb):
1. barbell squat 3 × 5 × 225 lb → 3,375 lb, 3 sets, 3 hard; quads +3, glutes +1.5 … per library.
2. dumbbell bench 2 × 10 × 30 lb, `perSide.weight` → 2 × 600 = 1,200 lb.
3. DB walking lunge 3 × 10 / side × 20 lb (weight and amount per side) → load 40, reps 20 →
   3 × 800 = 2,400 lb.
4. leg press 3 × 10 × 100 kg on a kg exercise, account in lb → 220.5 lb × 10 × 3 = 6,615 lb.
   The same lift on its own page reads 3,000 kg (its own unit).
5. pull-ups 3 × 8 (reps_only) → 0 lb, 3 hard sets, 24 reps; lats get 3 sets.
6. plank 3 × 60 s → 0 lb, 3 hard sets, 180 s.
7. phase 21: 5 × 5 squat, RPE given 6, 7, —, 8, 9 → 5 work sets, 4 hard (the RPE 6 one isn't).
8. phase 25: 2 warm-ups + 3 work sets → 3 sets; warm-up weight counts toward nothing.
9. assisted pull-up 3 × 8 × 50 lb → 0 lb, 3 hard sets.
10. a deleted program's sets → nothing (restoring brings them back); a template's → nothing.

## data model
No new record kind, no new field, no Dexie version bump, no migration, nothing synced. Every
number is derived on read. The only shapes that change are in-memory types in `src/domain`.

`src/domain/volume.ts` (new, pure)
```ts
export const HARD_RPE = 7;
/** One logged work set, normalized. Built once per load of the progress screens. */
export interface WorkSet {
  date: number;
  week: number;            // weekStart(date)
  programId: ID;
  programType: ProgramType; // missing on old programs → 'strength'
  key: string;             // historyKey(name, metric), the same key as ExerciseHistory
  metric: Metric;
  load?: number;           // in `unit`, per side doubled; undefined when not weighted
  reps?: number;           // per side doubled
  time?: number;           // seconds, per side doubled
  tonnage: number;         // load × reps, or 0
  hard: boolean;
  deload: boolean;         // phase 21; false until then
  muscles: readonly { muscle: Muscle; share: 1 | 0.5 }[]; // empty: unknown to the library
}
export function workSets(input: StatsInput, find: (name: string) => LibraryEntry | undefined, unit: Unit): WorkSet[];
export function tonnageOf(ex: Pick<Exercise, 'name' | 'metric' | 'perSide'>, weight?: number, reps?: number): number; // in the exercise's own unit

export type VolumeScope = { kind: 'overall' } | { kind: 'muscle'; muscle: Muscle } | { kind: 'exercise'; key: string };
export interface VolumeWeek { start: number; tonnage: number; sets: number; hardSets: number; reps: number; time: number; deload: boolean }
export interface VolumeFilter { types?: ReadonlySet<ProgramType> }
/** Every week from `from` to the week of `now`, oldest first; empty weeks are zeros (gaps show). */
export function volumeWeeks(sets: readonly WorkSet[], scope: VolumeScope, from: number, now: number, filter?: VolumeFilter): VolumeWeek[];
/** Months instead of weeks, for ranges past a year (see performance). */
export function volumeMonths(sets: readonly WorkSet[], scope: VolumeScope, from: number, now: number, filter?: VolumeFilter): VolumeWeek[];
export function fourWeekAverage(weeks: readonly VolumeWeek[], i: number, measure: 'tonnage' | 'hardSets'): number | undefined;
export function volumeCsv(sets: readonly WorkSet[], names: ReadonlyMap<string, string>, unit: Unit, from: number, now: number): string;
```

`src/domain/stats.ts`
- `summarize` takes the exercise's `PerSide` and computes `volume` with `tonnageOf` (in the history
  unit). `Session.volume` keeps its name; its meaning becomes "tonnage, per side counted". The
  "volume" series on `ExerciseProgress` and the "most volume" record (`src/ui/history.tsx:56`)
  follow. `NewRecord` has no volume, so no PR toast fires from the change.
- `muscleWeek` gains an optional `filter?: VolumeFilter` and is reimplemented over `WorkSet[]`
  (same output shape, same tests pass) so "muscles" and the volume screen can't disagree; it also
  stops calling `find` once per log (see performance).
- `setsCsv`: append two columns at the end, `weight_per_side` and `reps_per_side` (`yes` or
  empty), after any column an earlier phase appended (phase 21's `rpe`). Existing sheets keep
  their columns; a spreadsheet can recompute tonnage.

`src/db/stats.ts`
- `loadStatsInput` is unchanged. A new `useWorkSets(stats, unit)` hook in the UI (`useMemo` on
  the stats object, the library and the unit) builds `WorkSet[]` once per load and shares it
  between the progress tab sections and the volume screen.

## schema & sync
None. Nothing new is stored or synced, so `supabase/schema.sql`, `src/domain/kinds.ts`,
`records_kind_check`, `EXPORT_VERSION` and the backup format (phase 24) don't change. Mixed app
versions are harmless: an old phone shows the old (per-side-blind) "volume" numbers.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `border-line`, `bg-hit` …)
so the 26 themes and high contrast keep working. Charts are the hand-drawn ones in
`src/ui/components/Chart.tsx`; no chart library (the CSP and bundle stay as they are).

**progress tab** (`src/ui/screens/Progress.tsx`, `ProgressScreen`)
- The "last 12 weeks" card's `Segmented` gains a fourth option: workouts · sets · time ·
  **tonnage** (fits 4 × ~80px, as phase 21's progression control does). Tonnage bars use
  `volumeWeeks(…, { kind: 'overall' }, …)`; the readout under the chart (`describe`) adds
  "12,400 lb" to the week's line. "sets" keeps counting every done set (cardio included) as now, minus warm-ups once phase 25
  lands (its table already says so).
- A fourth tile is not added (three fit; the tiles stay workouts · sets · time).
- Under the chart, when tonnage is picked: "last full week 12,400 lb · +8% vs 4-wk avg" (or
  "−8%"; nothing when there's no average). The current week is partial, so the comparison is
  always about the last complete week, and the current bar's readout says "so far".
- The card's heading becomes a row: "last 12 weeks" and, on the right, "trends ›" (≥44px tall)
  opening the volume screen (`go({ name: 'volume' })`).

**muscles** (`Muscles` in `Progress.tsx`)
- Program-type filter: a row of chips "all · strength · cardio · mobility" above the tiles, only
  when the space has live programs of two or more types (otherwise hidden; with one type there's
  nothing to filter). Single choice, `aria-pressed`, ≥44px. Default "all". Remembered for the
  session in component state, not stored. The tiles, bars and "not counted" note all follow it.
- Each muscle row: tapping it opens the volume screen at `{ kind: 'muscle', muscle }`, hard sets,
  12 weeks. A `›` at the right end makes that discoverable; the bar and exercise list stay.
- The "a set counts in full …" footnote gains: "warm-ups don't count" once phase 25 lands.

**volume screen** (new: `src/ui/screens/Volume.tsx`, route `{ name: 'volume'; scope?: … }`,
hash `#/volume`, `#/volume/muscle/quads`, `#/volume/exercise/<key>`; not under `#/progress/`,
where any segment is an exercise key). Header "volume", back to progress.
- top: scope `Segmented` overall · muscle · exercise.
  - muscle: a horizontal scroll strip of muscle chips (only muscles with work sets in the range,
    most hard sets first).
  - exercise: a "pick an exercise" row opening a `BottomSheet` (one level) with a search box and
    the histories list (same order as the progress tab); weighted ones first when measure is
    tonnage.
- measure `Segmented`: tonnage · hard sets. For a scope with no tonnage (a muscle trained only
  with bodyweight, a reps-only exercise) tonnage is disabled with a one-line reason.
- range `Segmented`: 12 wk · 6 mo · 1 yr · all. "all" starts at the first work set in scope.
- program-type chips as on "muscles" (same rule for when they show).
- the chart: `BarChart` with one bar per week up to 1 yr (53 bars: at 390px ~7px slots, bars
  ~5px, ticks every ~6 bars); "all" past 53 weeks switches to months (`volumeMonths`), and the
  sub-header says "per month". Readout: "week of Nov 30 · 12,400 lb · 18 hard sets · 3 programs";
  for a deload week "… · deload".
- under the chart, three tiles for the range: "avg / week" (complete, non-deload weeks), "best
  week" with its date, "this week so far".
- below: a "programs" list for the range: each program that contributed, its type and its share
  ("strength a · 82%"), so a trainer sees where the volume came from. Tap → nothing (it's
  information; programs live on the workout tab).
- exercise scope adds the same "weekly" card as the exercise page (below) and a link "lift
  details ›" to `ExerciseProgress`.
- empty: "no work sets in this range." with the range control still usable.

**exercise progress** (`ExerciseProgress` in `Progress.tsx`)
- Under the existing chart card, a "weekly" card: `Segmented` tonnage · hard sets (tonnage only
  when the exercise has any), a 12-week `BarChart` in the exercise's unit, and "trends ›" to the
  volume screen at this exercise. The per-session "volume" series stays (it's per session, this
  is per week: two sessions in one week add up here).

**chart components** (`src/ui/components/Chart.tsx`)
- `Bar` gains `mark?: 'deload'`: drawn in `var(--color-line)` with a small "D" in `MUTED` above
  the column (not color-only), and the readout gets the word.
- `BarChart` gains `guide?: number`: a dashed 1px hairline at that value in `MUTED`, with no
  label (the text line under the chart names it). Used for the 4-week average.
- `BarChart` gets left-edge y ticks (reusing `niceTicks` and `compact`) when `axis` is set, so a
  53-bar tonnage chart is readable without scrubbing; the 12-week card keeps no axis as today.
- `compact` gains "1.2M" past a million (a year of a heavy lifter's tonnage per month can pass it).
- Scrubbing, the accent on the current bar, and `role="img"` + `aria-label` stay. The volume
  screen also renders a visually hidden `<table>` of the bars (week, value) for VoiceOver; one
  table per chart, ≤ 60 rows.

**trainer on a client's space**
- No new screen: `ProgressScreen` already shows whichever space is selected (`useSyncStatus`).
  The volume screen does the same. Units are the trainer's (see display unit), and the header
  sub reads "{client name} · in lb" so it's clear whose and which unit.
- The trainer's own space (programs they write, rarely logs) shows whatever is logged there; no
  special case.

## edge cases
- an exercise renamed mid-history: `historyKey` (names and aliases) joins the records for the
  exercise scope. Muscles come from each exercise record's current name, as `muscleWeek` does
  today, so renaming a record re-attributes its past sets too.
- a swapped exercise (phase 20 quick swap, `swapOf`): the stand-in's own name, key and muscles,
  as phase 20 decided for sets per muscle.
- an exercise switched from lb to kg: each set converts from its exercise record's unit at the time
  of reading (the record's current `progression.unit`, as `buildHistories` does). Known limit,
  unchanged: changing an exercise record's unit reinterprets its old logs.
- `perSide` changed on an exercise after months of logging: the whole history follows the new
  choice (it's a property of the exercise, not the log). Logged in the release note; see open
  question 3.
- a 0-weight `weight_reps` set: no tonnage, still a set and a hard set.
- implausible values (an import with 9,999 × 100): counted as logged, within whatever bounds
  `isValidRecord` (`src/domain/kinds.ts`) already enforces. No outlier trimming.
- sets logged after midnight on Saturday land in the next week (local time, like the calendar).
- time zones / DST: `weekStart` uses local dates, so a week is always 7 calendar days.
- a week with only skipped sets: zeros, not a gap in the axis.
- "all" range with one week of data: one bar, no average, no change line.
- a program type filter that leaves nothing: "no {type} work sets in this range."
- a client who left the trainer: the trainer can't open the space any more; nothing cached.
- a deleted program restored later (phase 16): its sets return to every chart on the next read.
- interval sets: counted in sets and hard sets on overall and their muscles (the library rarely
  knows a timer's muscles, so usually "not counted").

## performance
A long history is the main risk: five years, four days a week, ~25 sets a day ≈ 26,000 logs, on
an older iPhone (the plan's "smaller leftovers" already asks to check this).
- one pass: `workSets` reads logs once, with maps for exercises and programs; muscles and per-side
  are resolved **once per exercise record**, not per log. Today `muscleWeek` calls `find` (a
  library search over ~740 entries) for every log of the week; with a year of weeks that would be
  ~6,000 searches per render. The cache fixes both.
- `volumeWeeks` is a single pass over `WorkSet[]` into a `Map<weekStart, VolumeWeek>` (O(n));
  scope and filter are checked inline; no sorting of sets.
- the `WorkSet[]` is memoized per `useLiveQuery` result; changing scope, range, measure or filter
  never rebuilds it. `loadStatsInput` reloads on any change to the tables, as today; logging a set
  rebuilds once.
- bars are capped at 53 (weeks) or the number of months; SVG node count stays under ~250.
- budget (unit test with a synthetic 26,000-log fixture, not a hard CI timing gate): `workSets` +
  one `volumeWeeks` under 50 ms on a dev laptop; a log line in the test prints the time so a
  regression is visible. Manually on an older iPhone before release: the progress tab opens in
  under 300 ms with that fixture imported.
- if that budget fails on a phone, the fallback (not built now) is to compute weekly buckets per
  exercise once and keep them in memory per session, keyed by the max `updatedAt` of logs.

## csv export
- `ProgressScreen`'s "export every set (csv)" stays and gains the two per-side columns.
- New on the volume screen: "export weekly volume (csv)" → `workout-volume-YYYY-MM-DD.csv` via
  `downloadText` (`src/db/io.ts`). One row per week × scope that had work sets in the shown range,
  ignoring the scope picker (the whole picture, so a spreadsheet can pivot):
  `week_start, scope, name, unit, tonnage, sets, hard_sets, reps, seconds, deload`
  - `scope` is `overall`, `muscle` or `exercise`; `name` is the muscle, the exercise's display name
    (from the history), or empty for overall.
  - `unit` is the display unit for overall/muscle rows and the exercise's own for exercise rows.
  - muscle rows use the 1 / 0.5 shares, so they can be fractional (`7.5`).
  - the program-type filter applies (and the file name gets `-strength` etc. when one is set).
  - every cell through `csvCell`, so exercise names can't become formulas.
- On a client's space a trainer can export too (they can already export the client's sets).

## files to touch
- `src/domain/volume.ts` (+ test): `WorkSet`, `workSets`, `tonnageOf`, `isWorkSet`, `isHard`,
  `volumeWeeks`, `volumeMonths`, `fourWeekAverage`, `volumeCsv`.
- `src/domain/stats.ts` (+ test): `summarize` per side, `muscleWeek` over work sets with a filter,
  `setsCsv` per-side columns.
- `src/ui/components/Chart.tsx`: `Bar.mark`, `guide`, optional y axis, `compact` millions.
- `src/ui/screens/Progress.tsx`: tonnage option, change line, "trends ›", muscles filter and row
  links, weekly card on `ExerciseProgress`, `useWorkSets`.
- `src/ui/screens/Volume.tsx` (new): the volume screen.
- `src/ui/router.ts`: `volume` route and hash.
- `src/ui/history.tsx`: "most volume" label unchanged; check `recordRows` still reads right.
- `e2e/volume.spec.ts` (new).
- `GLOSSARY.md` and `workouts-plan.md` (when scheduled; not in this spec's change): see glossary.

## tests
unit (vitest):
- `tonnageOf` / `workSets`: the worked examples above (barbell, per-side weight, per-side weight
  and amount, kg into lb, reps-only, time, 0 weight, assisted), each converted once per set.
- skips, deleted logs, deleted programs, templates, nameless exercises → nothing.
- hard sets: no RPE → hard; phase 21 RPE 6 → not, 7 → hard; phase 25 warm-up → not a work set,
  failure → hard; drop chain per open question 4.
- `volumeWeeks`: Sunday boundaries in local time (a set at 23:59 Sat vs 00:01 Sun), empty weeks are
  zeros, range start, scope muscle with 1 / 0.5 shares, program-type filter (missing type =
  strength), exercise scope joins two programs and an alias.
- deload: a week of only deload program weeks is `deload`; mixed with a normal program it isn't;
  `fourWeekAverage` skips deload and empty weeks and needs two.
- `volumeMonths`: month boundaries; switches only past 53 weeks.
- `muscleWeek`: every existing test unchanged; new filter tests; `find` called once per exercise
  (a counting stub).
- `summarize`: per-side dumbbell volume doubles; records `volume` follows; `newRecords` unchanged.
- `setsCsv`: two new last columns; `volumeCsv`: header, fractional muscle rows, units per row,
  formula-like exercise names quoted.
- `Chart`: `niceTicks`/`compact` for 1.2M; a render test that a `mark: 'deload'` bar has its "D".
- performance: the synthetic 26,000-log fixture runs; time printed.

e2e (playwright, 390×844, synthetic fixtures only):
- `volume.spec.ts`:
  - log a program day with a barbell lift and a dumbbell lift (per side) → progress → tonnage
    shows the expected total (per side doubled); readout names the week.
  - import a synthetic export with 10 weeks of two programs (strength and mobility, `page.clock`
    fixed "now") → "trends ›" → muscle · quads · hard sets shows 10 bars; type chip "mobility"
    empties it with the message; range "all" works.
  - exercise page → "weekly" card shows two sessions in one week as one bar.
  - export weekly volume → the download has the header and an `overall` row per week.
  - as a trainer on a client's space (trainer fixture), the volume screen shows the client's
    weeks and "in lb" in the header.
  - a kg exercise with an lb account: the overall bar matches the converted sum.

## privacy & security
- nothing new is stored, synced or sent: every number is computed on the phone from sets already
  stored, so the privacy policy (`src/legal/privacy.html`) needs no change. Who sees what is
  unchanged: a trainer already sees the sets logged in their client's space, and tonnage is
  arithmetic on those.
- body weight is deliberately not used (non-goal above): using it would put account-level health
  data into numbers a trainer sees without the per-trainer opt-in.
- the CSVs are local downloads (`downloadText`); cells go through `csvCell` (formula injection).
- no new input surfaces: the only user input is the exercise search box in the picker sheet,
  matched in memory. No server, schema or RLS change, so no new threat to review there.

## glossary (proposed terms for `GLOSSARY.md`)
- **work set**: a logged, done set that isn't a warm-up. What volume counts.
- **hard set**: a work set that wasn't logged as easy (RPE under 7). Without RPE, every work set.
- **tonnage**: weight × reps summed over work sets, with "/ side" weights doubled for two
  implements and "/ side" reps doubled for one side at a time. Bodyweight and assisted sets add 0.
- **volume**: in the UI, tonnage or hard sets per week; "volume" alone in the code still names
  `Session.volume` (a session's tonnage).
- **volume week**: a calendar week, Sunday to Saturday local time, as on the calendar.
- **display unit**: the unit totals are shown in: the exercise's own unit on its page, the
  viewer's account unit everywhere else.

## open questions
1. **Per muscle, count tonnage at all, or only hard sets?** Tonnage across muscles mixes a 300 lb
   leg press with a 20 lb lateral raise, which overstates big-muscle work. **Recommend: hard sets
   are the default measure for muscles**; tonnage is offered but secondary. Overall defaults to
   tonnage, exercises to tonnage when weighted.
2. **Body weight in tonnage** for push-ups, pull-ups, dips (Hevy-style "bodyweight × reps")?
   **Recommend no** (non-goal above): it needs body-weight records that are opt-in for trainers,
   a guess at the fraction of body weight moved per exercise, and it would change past numbers
   whenever a weigh-in is added. Reps and hard sets cover these exercises.
3. **Changing `perSide` rewrites history.** Fixing a wrong guess (phase 15) doubles or halves every
   past session's tonnage for that lift. **Recommend accept it**: the change is usually a
   correction, and storing per-side on every `SetLog` is a schema change for little gain. The
   alternative is a `SetLog.perSide` snapshot written by `logSet` from now on.
4. **Drop sets and hard sets** (if phase 25 lands): one hard set per drop chain, or one per drop?
   **Recommend one per chain** (the drops are one effort), with all drops' tonnage counted.
5. **Hard-set RPE threshold**: 7 (≤3 reps left) or 6? **Recommend 7**, a common cut-off; it's one
   constant. Only matters once phase 21's RPE ships, and only for sets where RPE was given.
6. **Week start**: Sunday (the calendar's, `weekStart`) or the account's choice? **Recommend keep
   Sunday** until the calendar gets a week-start setting, then follow it everywhere at once.
7. **Should the existing "sets" option in "last 12 weeks" become hard sets?** Today it counts every
   done set (minus warm-ups with phase 25), cardio and intervals included. **Recommend leave it** (it's "how much did I do") and
   put hard sets on the volume screen; changing it would make old screenshots disagree.
8. **Trainer view in the client's unit or the trainer's?** **Recommend the trainer's** (they read
   many clients and compare them mentally); the header says which unit it is.
9. **A volume line on the clients overview** (phase 12/23)? Out of scope here; **recommend
   revisiting** after phase 21's stall flags land there, as one more flag ("volume down 30% for
   two weeks") rather than a chart.

## suggested slices
1. **per-side volume and work sets**: `volume.ts` (`WorkSet`, `workSets`, `tonnageOf`, `isWorkSet`,
   `isHard`), `summarize` per side, `muscleWeek` over work sets with the `find` cache, `setsCsv`
   per-side columns; unit tests and the performance fixture. Visible change: dumbbell volume
   doubles on the exercise page.
2. **tonnage on the progress tab**: the fourth `Segmented` option, change line vs the 4-week
   average, `BarChart` `guide`, "trends ›" stub; first part of `volume.spec.ts`.
3. **volume screen**: route, scope/measure/range controls, months past a year, y axis, `compact`
   millions, programs list, weekly card on `ExerciseProgress`, weekly volume CSV, trainer header;
   the rest of `volume.spec.ts`.
4. **program-type filter**: chips on "muscles" and the volume screen (closes the plan's leftover).
5. **with phase 21 / 25** (whichever lands later): deload marks (`Bar.mark`), RPE hard-set rule,
   warm-up and drop rules in `isWorkSet`; their unit tests.
