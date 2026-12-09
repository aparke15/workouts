# phase 30: recaps

## goal
Give the lifter a look back at a whole month or year ("your November", "your 2026"): how often
they trained, for how long, how much they lifted, which records fell, what they trained most,
their longest run of weeks, how their body weight moved, and how it all compares with the
period before. Every number is one the app already shows somewhere (calendar, progress tab,
an exercise's records), worked out by the same code, so a recap never disagrees with the
screen it summarizes. A trainer can open the same recap for a client. Nothing new is stored or
synced: a recap is computed on the phone from records that are already there.

## scope
in:
- `src/domain/recap.ts` (new, pure): periods (calendar month, calendar year), `recapOf` built on
  `trainingByDay` (`calendar.ts`), `weeklySummary`'s rules, `buildHistories` / `recordsOf` /
  `newRecords` and `muscleWeek`'s counting (`stats.ts`), `weekStart`, and `bodyTrend` (`body.ts`).
- a recap page, `#/recap/2026-11` or `#/recap/2026`, reachable any time from the progress tab
  and from the calendar's month header; past periods and the current one ("so far").
- a dismissable card at the top of the progress tab (and, see open question 2, the workout tab)
  in the first 7 days after a month or year ends, when that period had any training.
- comparison with the period before (previous month / previous year) for the headline numbers.
- a trainer's view of a client's recap, in the client's space, same page, same numbers; body
  weight only when the client shares it (as on the progress tab today).
- room for a shareable image: the page's headline is one `RecapCard` view model, so a later
  renderer can draw it without recomputing anything (the renderer itself is slice 4, optional).
- set types (phase 25), if it has landed: warm-up sets don't count (see "rules").

out (non-goals):
- the "shareable workout summary image" for a single workout (`workouts-plan.md`, "possible in the
  future"): separate idea; this phase only keeps the recap's image path reusable for it.
- anything social: no feed, no public link, no upload; an image (slice 4) leaves the phone only
  through the OS share sheet, by the user's own tap (plan non-goal "social features").
- weekly recaps (the progress tab's "this week" tiles and 12-week chart already are one), custom
  date ranges, "wrapped"-style animated stories.
- a recap across spaces (personal + trainer's space together): records live per space; each
  space has its own recap (open question 5).
- stored or frozen recaps: a recap is recomputed every time, so fixing a workout's times later
  changes the recap (open question 6).
- recaps on the clients overview (a link per client row is open question 4), push or email
  notifications at month end (phase 35 could add one later), achievements / badges.

## user stories
- as a lifter, on December 1 the progress tab shows "your November ›"; one tap shows 14 workouts
  on 13 days, 11h 20m, 182,400 lb, 6 records, bench and squat most trained, a 9-week streak, and
  "+3 workouts vs October".
- as a lifter, on January 3 I open "your 2026" and see my year: 151 workouts, longest streak 22
  weeks (Mar 1 – Jul 26), body weight −8.4 lb.
- as a lifter, in March I go back to the calendar, step to last September, and tap "September
  recap ›" to see that month.
- as a lifter who did one-off workouts between programs, they count in my recap like any workout.
- as a lifter who deleted a program, its training isn't in any recap; restoring it brings it back
  (the same rule as the calendar and progress tab).
- as a trainer, in my client's space I open "Sam's November" before our monthly check-in and see
  the same recap Sam sees, with Sam's body weight if Sam shares it.
- as a client who logs sets without starting a workout, my days still count.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `border-line`, `bg-panel`,
`text-hit`, `text-miss` …) so the 26 themes and high contrast keep working. Lowercase copy like
the rest of the app.

**progress tab** (`src/ui/screens/Progress.tsx`, `ProgressScreen`)
- New first child of `<main>`, above the "this week" tiles: a `RecapNudge` card in the first 7
  local days after a month ends (December 1–7 for November), when that month had at least one
  workout. Copy: "**your November** · 14 workouts · 6 records ›" (the second line is the first
  two headline numbers that aren't zero). The whole card is one button (≥48px) to the recap
  page, with a small "×" (`aria-label="hide November recap"`, 44×44) that hides it for that
  period. In January the year's card ("your 2026") replaces December's for January 1–31; the
  December recap is still one tap away on the year page and the list below.
- Below the exercises list, above "export every set": a "recaps" section, a `<ul>` like the
  exercises list: this month ("December so far"), the last 12 months that had training, and each
  earlier year that had training ("2025"). Months with no training aren't listed. Each row: name,
  "n workouts · time", "›". Hidden when the space has no training at all.
- In a client's space for a trainer (`sp.role === 'trainer' && !sp.personal`, the check
  `BodySection` already does), the same card and list, titled with the client's name ("Sam's
  November"); the card's dismissal is the trainer's own (local setting, open question 4).

**calendar** (`src/ui/screens/Calendar.tsx`, `CalendarScreen`)
- Under the month grid, when the shown month has any training (`count > 0`): a ghost `Button`
  "November recap ›" (or "December so far ›" for the current month). Months after the current
  one have no training, so no link. Nothing else on the calendar changes.

**recap page** (`src/ui/screens/Recap.tsx`, new; route `recap`)
- `Header` title "your November" (year: "your 2026"; client's space: "Sam's November"), sub
  "Nov 1 – 30, 2026" (in progress: "so far · Dec 1 – 9"), back to `progress`. A month page has
  ‹ › steppers like the calendar's (`Button size="sm" variant="ghost"`, labels "previous month",
  "next month"); › is disabled on the current period. A year page steps by year.
- **headline** (`RecapCard`, the shareable part): a 2×3 grid of the progress tab's `Tile`
  (export it from `Progress.tsx` or move it to `components/ui.tsx`):
  workouts · days trained · time · sets · volume · records. Each tile's sub line is the
  comparison, e.g. "+3 vs October", "−1h 05m vs October", "same as October"; `text-hit` for
  more, `text-dim` for same or less (less training isn't a failure: no `text-miss`). With no
  training in the previous period: "first month" / no sub. Comparisons are hidden on an
  in-progress period (open question 3).
- **records**: "records" heading, one row per exercise that set a new record in the period
  (most recent first, at most 10 with "n more" expanding): name, the best new value in the app's
  existing words ("heaviest 205 lb × 3", "best est. 1RM 231 lb", "most reps 22", "longest 2:10",
  "most rounds 14 + 3", via `setText` / `roundsText` / `formatSeconds` in `src/ui/history.tsx`),
  "was 195 lb × 3", date. Tap → that exercise's progress page (`{ name: 'exercise', key }`).
  None: "no new records this month. records count from an exercise's second session."
- **most trained**: top 5 exercises by sets done, a bar per row like the muscles section's (bar
  width relative to the first), "38 sets · 9 sessions". Then top 5 muscles by the same counting
  as the muscles section ("a set counts in full for an exercise's main muscle and as half for the
  others it works"), with the same "n sets not counted" footnote for unknown exercises. If phase 29
  (heatmap) has landed, its body diagram for the period goes here instead of the muscle bars.
- **streak**: month: "9 weeks in a row at the end of November" (the progress header's streak as of
  the month's last day). Year: "longest streak: 22 weeks · Mar 1 – Jul 26", plus "trained in 44
  of 52 weeks". Weeks are Sunday–Saturday, as everywhere.
- **programs**: one row per program trained in the period, "Upper/Lower 4x · 12 workouts", with
  one-offs as "one-offs · 2 workouts". Tap → that program's report (`{ name: 'report' }`) for
  programs; no link for one-offs.
- **body weight** (only where the progress tab's `BodySection` would show it, and only when the
  change can be worked out): "−1.2 lb · 7-day average, Nov 2 → Nov 29" and a `Sparkline` of the
  7-day averages in the period. On a client's space for a trainer, read via `clientBodyEntries()`
  like `ClientBodyWeight`; offline or not shared: the section is left out (no error on the recap).
- **empty**: a period with no training: `Empty` "nothing logged in November." with the steppers
  still working. The year page of a year with training lists its months (each a row → month page).
- **share** (slice 4 only, own space only): a "share" `Button` under the headline, see "shareable
  image".
- Not during a workout? The page is read-only, so it can be opened any time; the nudge cards are
  hidden while a workout is in progress (as `BackupNudge` is), so they never sit above the logger.

**format** (`src/ui/format.ts`)
- Move `fmtDuration` from `Progress.tsx` here (the calendar imports another from `WorkoutBar`;
  the recap uses the progress tab's: "11h 20m"). `fmtVolume(n, unit)`: "182,400 lb", over a
  million "1.2M lb". `fmtDelta(n, fmt)`: "+3", "−1h 05m", "same".

## the numbers and their rules
One input for everything: `loadStatsInput()` (`src/db/stats.ts`) plus the raw `days` and
`exercises` the calendar reads, so deleted programs, deleted logs and re-logged sets are handled
exactly as on the progress tab. Body entries come in separately (account records, not space
records).

| number | definition | agrees with |
|---|---|---|
| workouts | `Done` entries from `trainingByDay` on days in the period: finished workouts plus "sets logged without a workout", once per program day and week | calendar header "n workouts this month" |
| days trained | days in the period with at least one `Done` | calendar dots |
| time | sum of `activeMs` of finished workouts whose `endedAt` is in the period | progress tab "time" tile / chart (`weeklySummary`), calendar rows |
| sets | done logs (`latestPerPlan`, live) with `date` in the period | progress tab "sets" (`weeklySummary`) |
| volume | Σ weight × reps of those sets, each converted to the viewer's unit (`convert`, account `unit`) | an exercise's "volume" series (`Session.volume`), summed |
| records | see below | exercise page "personal records" (`recordsOf`) and the logger's record toast (`newRecords`) |
| most trained | sets per `historyKey`, name from `buildHistories`' latest exercise | exercises list on progress tab |
| muscles | `muscleWeek`'s counting over the period | progress tab muscles section |
| streak | weeks with training, `weekStart` weeks | progress header "n weeks in a row" (`weekStreak`) |
| body weight | `bodyTrend` 7-day averages | body weight section (`trendChange`) |

rules:
- **deleted programs**: their workouts and logs never count (`liveTraining`, used by
  `loadStatsInput` and `trainingByDay`); restoring a program brings them back. Templates never
  count (`buildHistories` drops them; nothing is logged in them).
- **one-off workouts** count like any workout: they live in the hidden `ONE_OFFS_ID` program
  (`src/domain/oneOff.ts`), which is never deleted, so `trainingByDay` and `buildHistories` already
  include them. The programs list shows them as "one-offs".
- **period boundaries**: local calendar days (`dayKey`), like the calendar. A workout belongs to
  the day of its `endedAt` (the calendar's rule); a set to the day of its `date`. So a workout
  finished at 00:20 on Dec 1 is December's, while its sets logged at 23:50 on Nov 30 are
  November's (edge cases).
- **skipped sets** (`done: false`) count for nothing.
- **set types (phase 25)**: if phase 25 has landed, warm-up sets are not sets, volume, records or
  "most trained"; drop, failure and AMRAP sets count as work sets. Use the one predicate phase 25
  defines for this (whatever it names it; "`countsAsWork(log)`" here) in `recapOf`'s set filter
  only, and only if phase 25 has applied the same predicate to `weeklySummary`, `muscleWeek` and
  `buildHistories`, so the recap still agrees with the progress tab. Until it lands: all done sets.
- **effort / deload (phase 21)**: deload sessions count like any other; records can't fall in them
  in practice. No RPE numbers in the recap.
- **per-side weights**: volume uses the logged weight as `Session.volume` does (one hand's
  dumbbell), so it matches the exercise page; not doubled (open question 7).
- **bodyweight exercises** (weight 0 or unset) add sets but no volume, as today.

### records in a period
`newRecords` (`stats.ts`) decides what a record is for the logger: per metric (heaviest and best
est. 1RM for weight × reps, most reps, longest, most rounds), and never on an exercise's first
ever session. The recap uses the same kinds (`NewRecord`) and rules, per exercise history:
- `before` = `recordsOf` of the sessions dated before the period's start; `after` = `recordsOf`
  of the sessions up to the period's end.
- for each kind `newRecords` tracks for the metric, the exercise set a record in the period iff
  `before` has a value for that kind (or any kind, as `newRecords`' `hadAny` check) and `after`'s
  value beats it (the same comparisons as `newRecords`: weight, then `round1` e1RM, reps,
  seconds, rounds then reps).
- one row per exercise; its headline is the first kind in `NewRecord` order that fell, the others
  listed under it ("also: best est. 1RM"). The "records" tile counts exercises, not kinds, and not
  each time the logger said "record!" (a lifter who beat their bench three times in November has
  one bench row). Volume records ("most volume" on the exercise page) aren't counted, as the
  logger doesn't call them either.

### streak
- weeks are `weekStart` weeks; a week counts when it has at least one `Done` from `trainingByDay`
  (so a client who logs without starting workouts has a streak; open question 1 on the progress
  header, which today counts finished workouts only).
- month: the run of counted weeks ending at the week containing the month's last day, counting
  back as `weekStreak` does with "now" = the end of the last day (an unfinished last week doesn't
  break it). This number is what the progress header said on that day.
- year: the longest run of counted weeks whose Sunday is in the year (a run crossing into the next
  or previous year is cut at the year's edge; the page says so in its footnote), with its first
  Sunday and last Saturday; ties → the latest. Plus counted weeks / weeks whose Sunday is in the
  year.

### body weight change
- points = `bodyTrend(entries, unit)` with an `average`, `at` in the period.
- change = last point's average − first point's average, shown only when they are at least 14
  days apart for a month (60 for a year); else the section is hidden (a single weigh-in isn't a
  change). Signed, one decimal, the viewer's unit. No green/red: gaining can be the goal.

### comparison
- previous period: the month before (January → December of the year before), the year before.
- compared: workouts, days trained, time, sets, volume, records. Shown as a signed difference, not
  a percentage (percentages from small numbers mislead: "+100%" for 1 → 2).
- in-progress period: no comparison (open question 3).

## data model
No new record kind, no new field on any kind, no Dexie version bump, no migration, nothing in
account records. A recap is derived data and is never stored or synced.

One local setting (`settings` table, `getSetting` / `setSetting` in `src/db/db.ts`), like the
backup nudge's snooze:
- `recapHidden`: the last period key whose nudge card was hidden on this phone ("2026-11",
  "2026"). The card shows for a period only when its key sorts after the stored one (a month key
  and a year key are compared as separate settings: `recapHiddenMonth`, `recapHiddenYear`). It's
  per phone and isn't backed up; losing it just shows the card again.

route (`src/ui/router.ts`):
```ts
| { name: 'recap'; period: string }   // "2026-11" or "2026"
```
`parseRoute`: `#/recap/<period>`; an invalid or future period falls back to the current month.
`href`: `#/recap/${period}`.

## server (supabase/schema.sql)
No change. The trainer already reads the client's space records (workouts, set logs, programs,
exercises) and, if shared, body entries through `clientBodyEntries()`; the recap reads nothing
else. No new kind, so `records_kind_check` and `schema.test.ts` don't change.

mixed app versions: nothing is written, so an old app on another phone is unaffected.

## domain logic
`src/domain/recap.ts` (new, pure)
```ts
export type Period = { kind: 'month'; year: number; month: number /* 1–12 */ } | { kind: 'year'; year: number };
export function periodKey(p: Period): string;            // "2026-11", "2026"
export function parsePeriod(s: string): Period | undefined;
export function periodRange(p: Period): { from: number; to: number }; // local midnight, [from, to)
export function previousPeriod(p: Period): Period;
export function periodOf(t: number, kind: Period['kind']): Period;
export function isInProgress(p: Period, now: number): boolean;
/** The period whose nudge shows on `now`, if any: the month just ended in its first 7 days; in January, the year. */
export function nudgePeriod(now: number): Period | undefined;

export interface RecapInput extends StatsInput { /** Raw rows, as the calendar reads them. */ training: TrainingInput }
export interface RecordRow { key: string; name: string; kinds: NewRecord[]; before: Records; after: Records; date: number }
export interface Recap {
  period: Period;
  workouts: number; days: number; activeMs: number; sets: number; volume: number; unit: Unit;
  records: RecordRow[];                                       // newest first
  exercises: { key: string; name: string; sets: number; sessions: number }[]; // top 5
  muscles: MuscleWeek;                                        // same shape as the muscles section
  streak: { weeks: number; from?: number; to?: number; trainedWeeks?: number; totalWeeks?: number };
  programs: { programId: string; name: string; oneOff: boolean; workouts: number }[];
  body?: { change: number; from: number; to: number; averages: number[] };
  previous?: Pick<Recap, 'workouts' | 'days' | 'activeMs' | 'sets' | 'volume'> & { records: number };
}
export function recapOf(input: RecapInput, period: Period, opts: {
  unit: Unit; find: (name: string) => LibraryEntry | undefined; body?: BodyEntry[]; now: number;
}): Recap;
/** What the headline card (and a future image) shows: labels and formatted values only. */
export interface RecapCard { title: string; range: string; tiles: { label: string; value: string; delta?: string }[]; lines: string[] }
```
`recapOf` builds `trainingByDay` and `buildHistories` once; `previous` is a second `recapOf`-lite
pass over the previous period's range (numbers only, no lists). `RecapCard` is built in the UI
layer (`src/ui/recap.ts`) since it formats; keep it free of React so an image renderer can use it.

`src/domain/stats.ts` (small refactors, behavior unchanged)
- `musclesBetween(input, find, from, to): MuscleWeek` holds `muscleWeek`'s loop with a range
  check instead of `weekStart(l.date) !== start`; `muscleWeek(input, find, start)` calls it with
  `[start, start + 7 days)` (calendar days, as `addWeeks`). Phase 29 (heatmap) and phase 31
  (volume trends) can use the same range function.
- `weekRuns(weeks: Set<number>, from: number, to: number): { length: number; from: number; to: number }[]`
  (Sunday timestamps, by calendar date): used by the year's longest streak; `weekStreak` stays as
  is unless open question 1 decides otherwise.
- `setVolume(l: SetLog, from: Unit, to: Unit): number`: the weight × reps of one done set,
  converted, skipping interval sets with rounds, with `summarize`'s exact rule, so the recap's sum
  and `Session.volume` can't drift.

worked examples (all lb, month = November 2026, Sunday-start weeks):
1. three finished workouts (Nov 3, 10, 17, 45m each) and one day of loose sets (Nov 24, 6 sets of
   a program day with no finished workout): workouts 4, days 4, time 2h 15m, sets = all done sets.
2. two workouts on Nov 5 (morning and evening): workouts 2, days 1.
3. a workout in a program deleted on Nov 30: not counted; the calendar doesn't show it either.
   Restore the program → counted again.
4. a one-off on Nov 12 (the `one-offs` program, a day "Saturday swim"): counted; programs list
   "one-offs · 1 workout".
5. bench: before November, heaviest 195 × 3, e1RM 214. In November: 200 × 3 (Nov 4), 205 × 3
   (Nov 18). → one row "heaviest 205 lb × 3 · was 195 lb × 3 · Nov 18", also best est. 1RM.
   Records tile: 1.
6. a new exercise first logged Nov 2, heavier each week: no record row (first session rule).
7. Nov 30 23:50 sets, workout ended Dec 1 00:20: the sets are November's, the workout and its
   time December's. Workouts in November don't include it.
8. an exercise in kg (100 kg × 5) in a lb account: volume adds 100 / 0.45359237 × 5 ≈ 1,102 lb.
9. weeks with training: Oct 4 … Nov 22 every week, none Nov 29 – Dec 5 yet on Dec 3: November's
   streak = the run ending at the week containing Nov 30 (Nov 29), which has none, so (as
   `weekStreak` does for "this week") counting starts at Nov 22: 8 weeks.
10. body: averages 182.4 on Nov 3, 181.2 on Nov 28 → "−1.2 lb"; weigh-ins only Nov 20–28 → hidden.

## shareable image (slice 4, optional)
Leave room now, build only if the owner says yes (open question 8).
- `src/ui/recapImage.ts`: `drawRecap(card: RecapCard, theme: ResolvedColors): Promise<Blob>`,
  1080 × 1350 PNG on an `OffscreenCanvas` (fallback `<canvas>`), colors read from the current
  theme's CSS variables (`getComputedStyle`), the app's font, "workout guy" wordmark small at
  the bottom. Lines from `RecapCard` only: never exercise notes, program names, a trainer's or
  client's name or email, body weight (left out unless a "include body weight" checkbox, off by
  default, is ticked).
- share: `navigator.canShare({ files })` → `navigator.share({ files: [png], title })`; otherwise
  download it (`downloadText`'s blob path in `src/db/io.ts`). No upload, no link.
- only in the user's own space (personal, or a client's own view of their trainer's space); not
  in a trainer's view of a client (it's the client's data to share).
- the same renderer is the place a single-workout summary image (plan, "possible in the future")
  would start: a `RecapCard`-shaped view model per workout, drawn by the same function.

## edge cases
- no training ever: no card, no "recaps" section, calendar link hidden; `#/recap/...` shows the
  empty state.
- a period before the first training: `previous` undefined → no comparison line.
- the current period: "so far", no nudge, no comparison; numbers update live (`useLiveQuery`).
- future period in a URL: falls back to the current month.
- a workout edited to a different day (`EditWorkout`, `retime`): moves between months on the next
  render; a recap isn't frozen.
- re-logged sets: `latestPerPlan` keeps the newest per planned set, as on the progress tab.
- many programs at once (strength + cardio): all count; programs list has a row each.
- an exercise renamed mid-period: one history if `historyKey` matches (aliases included), else two
  rows, exactly as the exercises list.
- interval exercises: sets count; no volume; "most rounds" records count.
- daylight saving: ranges are built from `new Date(y, m, 1)` (local midnight), never by adding ms.
- trainer offline in a client's space: everything but body weight renders from local records.
- a client in a trainer's space: sees their recap of that space's training only (open question 5).
- year page in January for the year just ended: comparison with the year before only if it had
  training.
- a very long history (years of logs): one `loadStatsInput` read and one `buildHistories` per
  render, memoized on the input (`useMemo`); the year page and the progress tab card share it.
  Check on an older iPhone alongside the catalog check already in the plan.

## files to touch
- `src/domain/recap.ts` (+ `recap.test.ts`): periods, `recapOf`, records, streak, body change.
- `src/domain/stats.ts` (+ test): `musclesBetween`, `weekRuns`, `setVolume` (refactors,
  `muscleWeek` and `summarize` unchanged in behavior).
- `src/ui/router.ts` (+ test if routes are tested): `recap` route.
- `src/ui/screens/Recap.tsx` (new): the page.
- `src/ui/recap.ts` (new): `RecapCard` from a `Recap` (formatting, no React).
- `src/ui/screens/Progress.tsx`: `RecapNudge`, "recaps" list; export `Tile`.
- `src/ui/screens/Calendar.tsx`: "November recap ›" link.
- `src/ui/format.ts`: `fmtDuration` (moved), `fmtVolume`, `fmtDelta`.
- `src/App.tsx`: render `Recap` for the route.
- `src/db/recap.ts` (or inside `db/stats.ts`): `hiddenRecap()` / `hideRecap(period)` settings.
- slice 4: `src/ui/recapImage.ts`, share button; `src/legal/privacy.html`.
- `e2e/recap.spec.ts`.

## tests
unit (vitest, synthetic fixtures only; `local-assets/` is never used):
- periods: `periodRange` for every month incl. February in a leap year, DST months (March,
  November), December → January; `previousPeriod` across the year; `parsePeriod` rejects
  "2026-13", "26", "2026-1x"; `nudgePeriod` on Dec 1, Dec 7, Dec 8, Jan 1 (year), Jan 31, Feb 1
  (January's month).
- `recapOf` numbers: examples 1–4, 7, 8; equality checks against the existing functions on the
  same fixture: workouts = the calendar's count for that month (`trainingByDay`), time and sets =
  the sum of `weeklySummary` weeks fully inside a range of whole weeks, volume = Σ `Session.volume`
  of sessions whose sets all fall in the period, muscles = `muscleWeek` when the period is one
  week (`musclesBetween`).
- deleted program excluded, restored included; deleted workout excluded; skipped sets excluded;
  template ignored; one-offs included.
- records: example 5 and 6; per metric (reps-only, time, interval rounds, tabata reps); a record
  set and then matched (not beaten) again is still one row; record before the period, none in it
  → no row; kg/lb mixed history uses the history's unit.
- streak: example 9; year longest run with ties (latest wins); run cut at year edges; loose-sets
  week counts.
- body: example 10; mixed units; deleted entries ignored; no averages → undefined.
- comparison: previous period empty → `previous` with zeros vs undefined before first training.
- set types (only once phase 25 lands): warm-ups excluded from sets, volume, records, most-trained.
- `musclesBetween` / `weekRuns` / `setVolume`: `muscleWeek` tests keep passing unchanged.
- router: `#/recap/2026-11`, `#/recap/2026`, `#/recap/garbage` → current month.

e2e (playwright, 390×844, `page.clock` fixed):
- `recap.spec.ts`: import a synthetic program export with workouts over October and November
  2026 (incl. a one-off and a program that's then deleted), clock Dec 2 → progress tab shows
  "your November" card; open it → tiles match the calendar's "n workouts this month" for
  November and the comparison "vs October"; a records row opens the exercise page with the same
  value in "personal records"; × hides the card and it stays hidden after reload; calendar →
  October → "October recap ›" opens October. Restore the deleted program → numbers grow.
- trainer fixture: in the client's space, progress → "Sam's November" with the same numbers as the
  client's own; no share button.
- slice 4: share button falls back to a download when `navigator.share` is missing.

## privacy & security
- nothing new is collected, stored or synced: a recap is computed on the phone from records the
  viewer can already read. The one local setting is a period key. No privacy policy change for
  slices 1–3.
- trainer's view: the trainer already sees the client's workouts and sets in their space and the
  client's body weight only if shared (`clientBodyEntries`); the recap adds no new access.
- slice 4 (image): the privacy policy (`src/legal/privacy.html`, "What you enter" section) gains
  one sentence: "If you share a recap image, it's made on your phone and goes only where you send
  it; workout guy doesn't upload it." Body weight is off the image by default; no names or emails.
- threats: route parameter parsed strictly (`parsePeriod`) and only used for dates; no HTML from
  data (exercise and program names render as text, as everywhere); the canvas draws text only.

## open questions
1. The progress header's streak (`weekStreak`) and the "workouts" tile / chart (`weeklySummary`)
   count finished workouts only, while the calendar and clients overview also count sets logged
   without a workout. Which does the recap follow? **Recommend the calendar's rule** (`trainingByDay`)
   for workouts, days and streak, and in the same slice switch `weekStreak` and `weeklySummary`'s
   workouts to it too, so a client who logs without starting workouts gets a streak everywhere.
   The alternative (recap counts finished workouts only) keeps the progress tab as is but makes
   the recap disagree with the calendar it's reached from.
2. A nudge card on the workout tab too, or only on the progress tab? **Recommend progress tab
   only**: the workout tab already carries the week strip, backup nudge and check-in card, and its
   job is the next set. If wanted, it would sit under `CheckInCard` with the same dismissal.
3. Compare an in-progress period ("December so far") with the same days of the previous period?
   **Recommend no comparison** until it's over: partial comparisons read as "behind" every
   early-month day.
4. Trainers: a "November recap ›" link per client on the clients overview, and should the
   trainer's dismissal of a client's card be per client? **Recommend** neither for now: the
   trainer opens it from the client's progress tab; the overview stays a needs-attention list
   (phase 23).
5. A person with a personal space and a trainer's space gets two recaps. A combined "your 2026"
   would need reading several spaces' records at once (the clients overview does something
   similar for trainers). **Recommend per space** for now, said on the page ("training in my
   programs"), and revisit if asked.
6. Freeze a recap once its period ends (store the numbers) or always recompute? **Recommend
   recompute**: nothing to sync or migrate, and a fixed workout time should fix the recap.
7. Per-side volume: double a "per hand" weight in volume? **Recommend no**, to match the
   exercise page's volume; revisit together with phase 31 (volume trends), which should decide
   this once for both.
8. The shareable image (slice 4) sits close to the plan's "shareable workout summary image" in
   "possible in the future" and near the "social features" non-goal. It has no feed, account or
   upload, only the OS share sheet. **Recommend building it** as the optional last slice, own
   space only, body weight off by default; or drop slice 4 and keep only the `RecapCard` seam.
9. Year recap card: all of January, or the first 7 days like months? **Recommend all of
   January**: it's once a year, and people look back later in the month.

## glossary
Proposed terms for `GLOSSARY.md` (not added here):
- **recap**: a look back at one calendar month or year of training in a space: workouts, days,
  time, sets, volume, records, most trained, streak, body weight, compared with the period before.
  Computed, never stored.
- **recap period**: a local calendar month or year; a workout belongs to the day it ended, a set to
  the day it was logged.
- **days trained**: local calendar days with at least one workout or set logged (a calendar dot).
- **record set in a period**: an exercise whose record (heaviest, best est. 1RM, most reps,
  longest, most rounds) at the end of the period beats the one it had before the period; never
  on its first session.
- **volume**: weight × reps summed over done sets, in the viewer's unit (already used on the
  exercise page; worth defining).

## suggested slices
1. **numbers and page**: `recap.ts` (periods, totals, comparison), `musclesBetween`, `setVolume`,
   route, `Recap.tsx` headline + most trained + programs, "recaps" list on the progress tab,
   calendar link, format helpers; unit tests and the page part of `recap.spec.ts`. Decide open
   question 1 here.
2. **records, streak, body**: records rows, `weekRuns` and the year's longest streak, body weight
   change (own and shared client's); their tests.
3. **nudge**: `nudgePeriod`, `RecapNudge` with dismissal setting, trainer's view titles; the card
   part of `recap.spec.ts`.
4. **share image** (optional, open question 8): `RecapCard`, `recapImage.ts`, share button,
   privacy sentence.
