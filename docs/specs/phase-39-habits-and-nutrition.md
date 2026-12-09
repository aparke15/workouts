# phase 39: habits and nutrition

## goal
Coaching apps (Trainerize, TrueCoach, Everfit) coach the other 23 hours of the day too: "8,000
steps", "2 l of water", "7 h of sleep", "10 min mobility", "140 g protein". This phase lets a
person keep a few **daily habits**, tick them off or give them a number in one or two taps from
the workout tab, and see a streak and how often they keep them. A trainer can assign habits
to a client and see how they go, but only if the client shares them, as with body weight and
check-ins. Nutrition is kept light: daily totals (protein, and optionally carbs, fat and calories)
typed in once a day against targets. There's no food database, no meals and no barcodes.

Habits and nutrition are about the person, not a program, so they are **account records**
(GLOSSARY "Account records"), like weigh-ins and check-ins: they follow the person across spaces
and stay theirs when they leave a trainer.

**Conflict with a non-goal.** `workouts-plan.md` lists "calorie tracking" under non-goals. This
spec reads that as a ban on *food logging*: a food database, meals, portions, barcode scans,
logging a calorie budget meal by meal. That would be a second app's worth of work and data. What
is proposed here is smaller. You type the day's totals in one sheet, protein first, with
calories optional, all off until the person turns nutrition on. That fits how coaches use these
apps: the client logs food elsewhere, or eyeballs it, and the coach wants one number a day. It
is still "tracking calories" in a literal sense, so whether to ship it, ship protein only, or ship
targets only is **open question 1**. The habits half doesn't touch the non-goal and can ship on
its own (slices 1–3).

## scope
in:
- **habits**, an account kind. Each habit is a *check* (done / not done) or a *number* (a value
  with a unit, an optional target, "at least" or "at most"). It runs every day or on chosen
  weekdays, from a start date until it's stopped.
- **habit logs**, an account kind: one per habit per day (a tick, or a number).
- **streaks and adherence**, computed on the phone and never stored. A streak is the run of
  scheduled days kept. Adherence is the share of scheduled days kept over 7 and 28 days.
- **today's habits** on the workout tab. A check habit takes 1 tap. A number habit takes 1 tap
  per "+step" (a glass of water), or 2 taps to log the target exactly.
- **assigned habits**: a trainer writes a habit for a client. It reaches the client's account
  through a server-side table the client's phone copies from (see "how a trainer assigns"). The
  trainer never writes the client's account records.
- **nutrition (light)**: `nutritionDays` holds daily totals (protein g, carbs g, fat g, kcal; each
  optional). `nutritionTargets` holds the targets, which the person sets or the trainer assigns.
  It's off until the person turns it on in account settings.
- **sharing**: two new flags on `body_shares`, `habits` and `nutrition`. Each is per trainer, off
  until turned on, and both end when the client leaves or is removed, as check-ins do today.
- **client overview** line: "habits 82% last week · protein avg 128 / 140 g", "doesn't share
  habits", or nothing when the client has no habits. Plus a flag when last week's adherence is
  under 50%.
- trainer's client page: a habits section (what's assigned, adherence and a 28-day grid if
  shared), and nutrition targets and recent days if shared.
- backup includes the new account kinds. The privacy policy is updated.

out (non-goals):
- a food database, meals, portions, barcode scanning, recipes, micronutrients, photo logging.
- reading steps, sleep or water from Apple Health, Google Fit or a watch. The "wearables" and
  "native apps" non-goals apply, and a PWA can't read HealthKit. Steps are typed in by hand.
- "N times a week" habits, as in "mobility 3× a week" (open question 4); habits with times of
  day; reminders (phase 35 can add a habits reminder later).
- streaks for nutrition (open question 7); badges, points, leaderboards.
- assigning one habit to many clients in one go. A later slice can reuse the phase 23
  multi-assign pattern.
- habit templates or packs a trainer saves and reuses (later; the preset list covers the
  common ones).
- messages about a habit (phase 37 covers messaging).
- habits inside a program. A habit isn't a set and doesn't count towards "days trained".

## user stories
- as a lifter, I set myself "water, 8 glasses" and tap "+1" each time I finish one, without
  leaving the workout tab.
- as a lifter, I tick "10 min mobility" in one tap and see "🔥 12" next to it.
- as a client, habits my trainer assigns ("8,000 steps", "sleep 7 h") show up on my workout
  tab marked "from Sam", and I don't have to accept anything.
- as a client, I decide whether Sam sees how I'm doing on my habits. Nutrition is a separate
  choice, and both are off until I turn them on.
- as a client who leaves Sam, I keep my habits and their history. They stop updating from Sam,
  and I can now edit them.
- as a trainer, I open a client and assign "protein: at least 140 g" (nutrition target) and
  "steps: at least 8,000, every day" (habit). Next week the clients overview shows "habits 64%
  last week" for them.
- as a trainer, I see "doesn't share habits" on the overview when that's the case, so I know to
  ask instead of guessing.
- as a person who doesn't want nutrition, I never see it: it stays off and its sheet never
  appears.

## ux
All at 390px, thumb zone, no hover, theme tokens only (`text-dim`, `border-line`, `bg-hit/10`,
`text-miss` …), one sheet level (`BottomSheet`), undo toasts for anything destructive.

**workout tab** (`src/ui/screens/Today.tsx:101-108`)
- A new `TodayHabits` card (`src/ui/habits.tsx`) goes right under `<CheckInCard />`, above the
  programs. It's hidden when the account has no live habits today and nutrition is off. It
  comes before the programs because it's the one thing that changes every day, but it stays one
  row tall when everything's done.
- Each habit scheduled today is a chip row inside the card:
  - **check** habit: the whole row is a 48px toggle, "○ 10 min mobility" ↔ "✓ 10 min mobility"
    (`aria-pressed`) plus the streak "🔥 12" at the end (text, not color only). **1 tap.** A
    second tap unticks it (no toast; it isn't destructive).
  - **number** habit: "water 3 / 8 glasses" with a 48px "+1" button on the right when the habit
    has a `step`. Each tap adds `step` (**1 tap**). Tapping the label opens `HabitSheet` with a
    stepper prefilled with the target (or today's value if one is logged) and "save", so logging
    the target exactly is **2 taps**, as "same as goal" is on the logger. Met shows `text-hit`
    and ✓; unmet stays `text-dim`, never `text-miss`, because a day isn't over.
  - "at most" habits ("screen time ≤ 2 h") read "2.5 / ≤ 2 h". Over the target shows no red,
    just no ✓.
- Nutrition, when on: one row "protein 0 / 140 g" (the first target set, in the order protein →
  kcal → carbs → fat). Tapping it opens `NutritionSheet`. There's no "+" button, because totals
  are typed and not counted.
- When every scheduled habit is met, the card collapses to one line, "✓ all 4 habits today ·
  edit". Tapping it expands the card.
- A small "yesterday ›" link at the card's foot, shown only before noon, opens the same card for
  yesterday. Sleep and steps are often logged the next morning, and the 2-tap budget covers
  today only.
- Habits from a trainer carry a small "from Sam" caption the first 7 days after they arrive
  (`Habit.from.arrivedAt`), so a new one isn't a surprise.

**habit sheet** (`HabitSheet`, number habits; check habits never need it)
- The title is the habit's name; under it a big stepper (same component as the logger's weight
  stepper, `src/ui/screens/Logger.tsx`), its step being `step ?? 1`. A target line reads "target:
  at least 8,000 steps".
- A "today · yesterday" `Segmented`, defaulting to today.
- "save" (primary). "clear" removes the day's log, with an undo toast.

**nutrition sheet** (`NutritionSheet`)
- Four number inputs (inputmode decimal, 48px): protein g, carbs g, fat g, kcal. Each shows its
  target as a placeholder ("140"). Only the fields with a target, plus protein, show; "more ›"
  reveals the rest.
- "hit my targets" fills every targeted field with its target. With "save" that's **2 taps**.
- kcal is not computed from macros (people type what their other app says). A hint under kcal
  reads "4 × (protein + carbs) + 9 × fat = 2,150" when all three are set, as a check, not a
  value.
- Neutral wording throughout: "logged", never "over budget" or "cheat". No red anywhere in
  nutrition (open question 7).

**progress tab** (`src/ui/screens/Progress.tsx`)
- A new "habits" section after the body section (`BodySection`, `Progress.tsx:140-144`). It
  branches the same way: your own habits (`MyHabits`) in your own spaces and as a client, and
  `ClientHabits` when `sp.role === 'trainer' && !sp.personal`.
- `MyHabits` shows one row per live habit: name, "8,000 steps · every day" or "Mon Wed Fri",
  current streak, "7 days 86% · 28 days 79%", and a 28-dot strip (filled = met, ring = scheduled
  but missed, nothing = not scheduled; each has an `aria-label` with the date and state). Tap a
  row to open `HabitEditor`.
  - "+ habit" opens `HabitEditor` with presets. Each preset fills the form and can be changed:
    steps (number, at least 8,000, step 1,000), water (number, at least 8, unit glasses, step
    1), sleep (number, at least 7, unit h, step 0.5), mobility (check, "10 min mobility"),
    no alcohol (check), custom.
  - "stopped" habits are folded under "stopped (3) ›", and their history stays visible.
- When nutrition is on: a "nutrition" card with the last 7 days' totals as a small table and a
  28-day average per field, against target. "targets ›" opens `NutritionTargetsSheet`.

**habit editor** (`HabitEditor`, a full screen like `ExerciseForm`)
- Fields: name, kind (`Segmented` check · number), unit (number only, free text ≤ 12, with
  suggestions steps · glasses · ml · h · min · g), target (optional), direction (`Segmented` at
  least · at most), quick-add step (optional), days (seven 44px weekday chips, all on by
  default), start date (default today).
- "stop habit" (shown when editing) sets `stoppedOn = today`. An undo toast follows. Logs stay.
  "delete" (only when it has no logs) soft-deletes it with an undo toast.
- An **assigned habit** (`from` set and its space still among the client's spaces) shows its
  trainer's fields read-only with "set by Sam". Only "stop habit" and the order are the client's
  (open question 3).

**account tab** (`src/ui/screens/Sync.tsx`, where `CheckInShare` is at line 108)
- Settings card: a "nutrition" switch (`AccountSettings.nutrition`, off by default), with the
  hint "daily protein and calorie totals, no food logging."
- In a client's space, next to `CheckInShare`, there are two more toggles of the same shape
  (`src/ui/checkIn.tsx:117-150`): **share my habits with {who}** ("they see which habits you
  kept and your streaks") and **share my nutrition with {who}** ("they see your daily totals
  and targets"). The second shows only when nutrition is on. Off until ticked, saved at once.
- The first time an assigned habit arrives while habits aren't shared, `TodayHabits` shows a
  one-line prompt under the card, "Sam assigned you habits. share how you're doing? ☐", the same
  checkbox component. It's dismissed for good by ticking it or by "not now".

**clients overview** (`src/ui/screens/Clients.tsx:127-170`)
- After the check-in line, a habits line built the same way as `checkInText` and added to the
  card's `said` label:
  - shared: "habits 82% last week" (Sunday to Saturday, as `lastWeekAdherence`,
    `src/domain/clients.ts:77`), plus " · protein avg 128 / 140 g" when nutrition is shared and
    has a protein target.
  - "doesn't share habits", shown only when the trainer has assigned this client at least one
    live habit. Without assignments, an unshared client shows nothing; there's nothing to miss.
  - "no habits logged last week", when it's shared but nothing was logged.
- A new `ClientFlag` `{ kind: 'habits'; pct: number }` when shared adherence last week is under
  `HABIT_FLAG_PCT = 50` and at least 5 habit-days were scheduled. `flagText` gives "habits 40%
  last week". It sorts with the others in `sortNeedsAttention`.

**trainer: client's progress tab** (`ClientHabits`, `src/ui/habits.tsx`)
- Fetched live like `ClientBodyWeight` (`src/ui/components/Body.tsx:173-199`), with the same
  "couldn't load" and "doesn't share" empty states.
- "assigned habits": each assignment's name, target and days. If habits are shared it also shows
  the streak, 7/28-day adherence and the 28-dot strip. A habit the client stopped reads "stopped
  by {client} on Mar 3" (open question 3).
- "+ assign habit" opens `HabitEditor` in assign mode (same presets). Saving pushes straight to
  the server; the trainer must be online, as for assigning a program (`src/sync/assign.ts`).
  Offline, the save button is disabled with "you're offline".
- Edit and "stop" on an assignment are the trainer's. Stop sets the assignment's `endDate`. The
  client's copy stops the next time their phone syncs.
- If shared, the client's *own* (unassigned) habits are listed below as "their own habits",
  read-only.
- Nutrition: "nutrition targets" (edit → `NutritionTargetsSheet` in assign mode) and, if shared,
  the last 14 days' totals.

## data model
Four new **account** kinds; no space kind changes. All dates are local `YYYY-MM-DD` strings
(`DATE` in `src/domain/checks.ts:44`), as for body entries and check-ins, so a day is the
person's own day wherever the phone is.

`src/domain/types.ts`
```ts
export type HabitMeasure = 'check' | 'number';
export type Weekday = 0 | 1 | 2 | 3 | 4 | 5 | 6; // Sunday = 0, as Date#getDay

/** Where an assigned habit came from (habit_assignments on the server). */
export interface HabitSource {
  spaceId: ID;
  assignmentId: ID;
  /** The assignment's updatedAt last copied; a newer one overwrites the trainer's fields. */
  assignmentUpdatedAt: number;
  /** When this phone first copied it ("from Sam" for 7 days). */
  arrivedAt: number;
}

export interface Habit extends BaseRecord {
  name: string;
  measure: HabitMeasure;
  /** number only: "steps", "glasses", "h"… */
  unit?: string;
  /** number only. Missing: any logged value counts as kept. */
  target?: number;
  /** number only. Default 'atLeast'. */
  direction?: 'atLeast' | 'atMost';
  /** number only: what "+" adds. Missing: no "+" button. */
  step?: number;
  /** Scheduled weekdays, ascending, unique. Missing: every day. */
  days?: Weekday[];
  startDate: string;
  /** Set by the trainer on an assigned habit (assignment stopped), or by the owner on their own. */
  endDate?: string;
  /** Set by the owner only, on any habit: they stopped it. Never touched by reconcile. */
  stoppedOn?: string;
  order: number;
  from?: HabitSource;
}

export interface HabitLog extends BaseRecord {
  habitId: ID;
  date: string;
  /** check habits */
  done?: boolean;
  /** number habits */
  value?: number;
}

export interface NutritionTotals { protein?: number; carbs?: number; fat?: number; kcal?: number }

export interface NutritionDay extends BaseRecord, NutritionTotals { date: string }

export interface NutritionTargets extends BaseRecord, NutritionTotals {
  /** Set when a trainer assigned them (same rules as Habit.from). */
  from?: HabitSource;
}

interface AccountSettings { …; /** Show nutrition. Default off. */ nutrition?: boolean }
```

ids (`src/domain/ids.ts`, next to `checkInIdFor` at line 10). These are slot ids, so two phones
of the same person write the same record:
- `habitLogIdFor(habitId, date)` = `hlog-${habitId}-${date}`
- `nutritionDayIdFor(date)` = `nutrition-${date}`
- `NUTRITION_TARGETS_ID` = `nutrition-targets` (one per account)
- `assignedHabitIdFor(assignmentId)` = `habit-a-${assignmentId}`. Own habits get a fresh id.

kinds (`src/domain/kinds.ts`, using the `account()` helper at line 67, so `clientWritable: false`
and only the owner writes them):
```ts
habits: account<Habit>({ noun: 'a habit', check: (d) =>
  str(d.name, LIMITS.name) && oneOf(d.measure, ['check', 'number']) &&
  opt(d.unit, v => str(v, 12)) && opt(d.target, v => num(v, 0, 1_000_000)) &&
  opt(d.direction, v => oneOf(v, ['atLeast', 'atMost'])) && opt(d.step, v => num(v, 0.01, 100_000)) &&
  opt(d.days, weekdays) && date(d.startDate) && opt(d.endDate, date) && opt(d.stoppedOn, date) &&
  num(d.order) && opt(d.from, habitSource) &&
  (d.measure === 'number' || (d.unit == null && d.target == null && d.step == null)) }),
habitLogs: account<HabitLog>({ noun: 'a habit log', check: (d) =>
  id(d.habitId) && date(d.date) && opt(d.done, boolean) && opt(d.value, v => num(v, 0, 1_000_000)) &&
  (d.done != null || d.value != null) }),
nutritionDays: account<NutritionDay>({ noun: 'a nutrition day', check: (d) => date(d.date) && totals(d) && anyTotal(d) }),
nutritionTargets: account<NutritionTargets>({ noun: 'nutrition targets', check: (d) => totals(d) && opt(d.from, habitSource) }),
```
- `totals`: each of protein, carbs, fat ≤ 2,000 g; kcal ≤ 20,000; all ≥ 0, optional.
- `weekdays`: an array of 1–7 ints 0–6, strictly ascending. `date`: `DATE.test` (as checkIns).
  `habitSource`: two ids and two numbers.
- `accountSettings` check (`kinds.ts:211`): `opt(d.nutrition, boolean)`.
- A habit's log with the wrong field (`value` on a check habit) isn't rejected by the check, which
  can't see the habit. `habits.ts` ignores the field that doesn't fit, so a habit that changes
  kind keeps its old logs harmlessly.
- Limits in the domain (not validation, so imports and old data never fail): 30 live habits per
  account (`HABIT_LIMIT`). The editor disables "+ habit" at the limit. Assigned habits count.

Dexie (`src/db/db.ts`; the last version today is v9 at line 64, so use the next free version when
this lands, since other phases may take some):
```ts
this.version(N).stores({
  habits: 'id, updatedAt, dirty',
  habitLogs: 'id, habitId, date, updatedAt, dirty',
  nutritionDays: 'id, date, updatedAt, dirty',
  nutritionTargets: 'id, updatedAt, dirty',
});
```
No migration. The pull cursor's catch-up (GLOSSARY "Catch-up") brings the new kinds down once,
and there's nothing on the server yet.

writes (`src/db/habits.ts`, new, in the shape of `src/db/checkIns.ts`):
- `toggleHabit(habitId, date)`, `addToHabit(habitId, date, step)`, `setHabitValue(habitId, date,
  value | undefined)` (undefined → soft delete the log), `saveHabit(input)`, `stopHabit(id, date)`,
  `deleteHabit(id)` (only with no live logs; the UI hides it otherwise), `reorderHabits(ids)`.
- `setNutritionDay(date, totals)` (all empty → soft delete), `setNutritionTargets(totals)`.
- All are single Dexie transactions over the account tables. `stopHabit` and the delete are
  wrapped in `withUndo` like `setCheckIn` (`src/ui/checkIn.tsx:62-70`).

pure domain (`src/domain/habits.ts`, new)
```ts
export const HABIT_LIMIT = 30, HABIT_FLAG_PCT = 50;
export function scheduledOn(h: Habit, date: string): boolean;        // in [startDate, min(endDate, stoppedOn)) and weekday in days
export function kept(h: Habit, log: HabitLog | undefined): boolean;  // check: done; number: value meets target by direction, or any value if no target
export function streak(h: Habit, logs: HabitLogsByDate, today: string): number;
export function adherence(h: Habit, logs: HabitLogsByDate, from: string, to: string): { kept: number; scheduled: number } ;
export function overallAdherence(hs: Habit[], logs: HabitLog[], from: string, to: string): { kept: number; scheduled: number };
export function todaysHabits(hs: Habit[], date: string): Habit[];    // live, scheduled, by order
export function lastWeekRange(now: number): { from: string; to: string }; // previous Sun–Sat, via weekStartKey/previousWeekKey (domain/checkIns.ts)
```
rules:
- **streak** counts back from today over *scheduled* days only (days off are skipped, not
  breaks). Today counts if kept; an unkept today doesn't break it (the day isn't over). The first
  scheduled, unkept day before today ends it. It never goes back before `startDate`. Changing
  `days` re-reads history with the new schedule (simple, and honest about the current habit).
- **adherence** is kept ÷ scheduled over the range, clipped to the habit's own dates. With
  scheduled = 0, the result is undefined (shown "—"). Today is in the 7-day range only if kept,
  so the morning doesn't drag the figure down.
- A value at or past the target meets it: "at least 8,000" kept at 8,000; "at most 2" kept at 2.
- examples:
  1. water ≥ 8, every day; logs 8, 9, 7, 8 (Mon–Thu), today Fri unlogged → streak 1 (Thu), 7-day
     adherence counts Mon–Thu: 3/4.
  2. mobility, Mon/Wed/Fri; ticked every Mon/Wed/Fri for 3 weeks, today Tue → streak 9.
  3. sleep ≥ 7 h, no logs Saturday → streak ends at Saturday; logging 7.5 for Saturday "yesterday"
     on Sunday morning restores it.
  4. screen time ≤ 2 h, 2.5 logged → not kept; nothing logged → not kept (no "assumed fine").
  5. a habit stopped on the 10th isn't scheduled from the 10th; its adherence uses days before.

nutrition (`src/domain/nutrition.ts`, new, pure): `average(days, from, to, field)` over logged
days only (days with no entry aren't zeros), `kcalFromMacros(t)`, and
`targetLine(targets)` → "protein 140 g · 2,200 kcal".

## how a trainer assigns (the design)
Today a trainer can't write account records at all. `push_account_records`
(`supabase/schema.sql:446`) writes only `auth.uid()`'s rows, and the `account()` helper fixes
`clientWritable: false`. Space records won't do either: every space record belongs to a program
(GLOSSARY "Record kind"), and a phone loads only the shown space's records (GLOSSARY "Shown
space"), so a client looking at their personal space would never see a habit written in their
trainer's space.

**Proposed: a trainer-written assignment table on the server, copied into the client's account
by the client's own phone.**

1. The trainer writes the **habit assignment** to `public.habit_assignments` (space_id, id, data,
   updated_at, rev) with `push_habit_assignments(p_space, p_rows)`. It's security definer and only
   for the trainer of a non-personal space, with the same per-row checks as
   `push_account_records`. Its `data` is the habit's definition fields (name, measure, unit,
   target, direction, step, days, startDate, endDate, deletedAt), or for the one row with id
   `nutrition-targets`, the four target fields.
2. In each sync run, the client's phone calls `my_habit_assignments(p_since_rev)`, which returns
   assignments from every space where it's a client, whichever space is shown. It checks each row
   (`isValidHabitAssignment`) and **reconciles** it into its own `habits` /
   `nutritionTargets` records: `src/domain/habitAssign.ts`, pure: `reconcile(assignments,
   habits, targets, now) → { puts }`. Those are normal dirty account rows the replicator pushes
   as the client's own. This runs in `src/sync/runner.ts` just before `syncAccount` (line 83), so
   the copies go up in the same run.
3. reconcile rules:
   - a live assignment with no habit `assignedHabitIdFor(a.id)` → create it with `from` set,
     `order` after the client's last, `arrivedAt = now`.
   - an assignment newer than `habit.from.assignmentUpdatedAt` → overwrite the trainer's fields
     (everything in step 1) and keep `order`, `stoppedOn`, `createdAt`.
   - an assignment deleted, or with an `endDate` → the habit gets that `endDate` (today if
     deleted). The habit and its logs stay.
   - the client's `stoppedOn` is never touched. A trainer editing a habit the client stopped
     doesn't restart it.
   - `nutrition-targets` is the same, onto `NUTRITION_TARGETS_ID`. A client with their own
     targets has them replaced and is told once in a toast, "Sam set your nutrition targets"
     (open question 5).
   - no other habit is ever touched. Ids are slot ids, so two phones reconciling at once write
     the same rows (last write wins, same content).
4. When the client leaves or is removed, `my_habit_assignments` stops returning that space's
   rows. Nothing is deleted: the habits stay the client's, `from` stays (the UI says "set by a
   former trainer"), and since their space is no longer in `spaces`, the editor unlocks every
   field.
5. The trainer reads their own assignments for a space with `habit_assignments_for(p_space)`.
   The client's logs come only through the shares below.

Why this shape: the client's account stays written by the client alone (one rule, already
enforced by the server). The trainer gets no write path into health data. The assignment survives
the client being offline for weeks. And it's the same "the server holds an offer, the owner's
phone adopts it" shape as invites. The trainer's side is online-only, which matches assigning
programs (`src/sync/assign.ts`).

Rejected:
- **Let `push_account_records` accept a trainer's write to a client's `habits` rows.** This breaks
  "account records are always their owner's to write" (`kinds.ts`, `KindDef.clientWritable`
  comment). It also needs per-row ownership for edits (who may change `target`?) inside the hot
  push path.
- **A space kind in the trainer's space.** It isn't seen unless that space is shown, it breaks
  "every space record belongs to one program", and it leaves the client's habits behind when they
  leave.
- **Accept/decline per assignment.** That's an extra tap and an inbox to build. Coaching apps
  push habits directly, and the client can stop one (open question 6).

## schema and sync changes (supabase/schema.sql)
Account records (`account_records`, lines 409-420; `push_account_records`, line 446):
- `account_records_kind_check` (line 420) and the kind list in `push_account_records` (line 478)
  gain `'habits', 'habitLogs', 'nutritionDays', 'nutritionTargets'`. `schema.test.ts` checks these
  lists against `ACCOUNT_KINDS`, so it fails until they match.
- The 20,000 records per account cap (line 498) is unchanged. At 30 habits a day the cap is
  reached after ~1.8 years. **That's too low.** Exclude `habitLogs` and `nutritionDays` from the
  count and give them their own cap of 50,000 each (~4.5 years of 30 daily habits). Alternatively
  raise the account cap to 100,000 (open question 8). Logs are tiny (< 200 bytes).

Shares (`body_shares`, lines 422-432; `set_share`, line 553):
- `alter table public.body_shares add column if not exists habits boolean not null default false;`
  and the same for `nutrition`. Existing rows share neither.
- `set_share`: `p_what` accepts `'habits'` and `'nutrition'`. The `on conflict` sets the matching
  column, and the "nothing shared any more" delete checks all flags (`not b.weight and not
  b.check_ins and not b.habits and not b.nutrition`, plus `measurements` if phase 22 has landed).
- new `my_habit_shares()` and `my_nutrition_shares()` (copies of `my_check_in_shares`, line 539),
  `set_habit_share(uuid, boolean)` and `set_nutrition_share(uuid, boolean)` (copies of
  `set_check_in_share`, line 588).
- `remove_client` (line 322), `leave_space` (line 341) and `delete_account` (lines 366-397) already
  delete the whole `body_shares` row, so every flag goes. No change, but add a test.

Trainer reads (security definer, `stable`, as `shared_check_ins`, line 627):
- `shared_habits(p_since text)`: for every client space this account trains, the clients who
  share habits, with their `habits` rows (live) and `habitLogs` with `date >= p_since`. One call
  for the overview, like check-ins. `limit 20000`. A sharing client with nothing comes back once
  with a null id (the same convention).
- `shared_nutrition(p_since text)`: the same for `nutritionDays` (`date >= p_since`) and
  `nutritionTargets`.
- `shared_habit_detail(p_space uuid, p_since text)`: one client's habits and 28 days of logs,
  plus nutrition when that's shared. Trainer of `p_space` only (`member_role` check, as
  `shared_body_entries`, line 600).

Assignments (new):
```sql
create table if not exists public.habit_assignments (
  space_id uuid not null references public.spaces (id) on delete cascade,
  id text not null,
  data jsonb not null,
  updated_at bigint not null,
  rev bigint not null,
  primary key (space_id, id)
);
create index if not exists habit_assignments_rev on public.habit_assignments (space_id, rev);
alter table public.habit_assignments enable row level security;
revoke all on public.habit_assignments from anon, authenticated;  -- functions only
```
- `push_habit_assignments(p_space uuid, p_rows jsonb)`: trainer of a non-personal space only
  (`member_role(p_space) = 'trainer'` and `not s.personal`), else 42501. Lock as in
  `push_records`. The same row checks as `push_account_records` (id ≤ 100, `data.id = id`, ≤ 2 KB,
  future-dated → server time). At most 30 live assignments per space (`data->'deletedAt'` null),
  else 54000. Last write wins on `(updated_at, md5)`. It returns lost or refused rows in the same
  shape as `push_account_records`, so the trainer's phone can reuse the `Remote` plumbing.
- `my_habit_assignments(p_since bigint)`: rows with `rev > p_since` from spaces where
  `space_members.role = 'client'` for `auth.uid()`, with `space_id`. The client phone keeps that
  cursor in settings as `habitAssignCursor:<user>`, beside the account cursor. On a new
  membership (join), the cursor resets to 0 so earlier assignments arrive.
- `habit_assignments_for(p_space uuid)`: trainer of `p_space` only, every row including deleted.
- All six new functions go into the grant loop (line 1009): revoke from public/anon, grant to
  authenticated.
- `delete_space` cascades. A trainer deleting their account deletes their spaces, so their
  assignments go too, but clients' copies stay (they're the clients' records).

Phone side:
- `src/sync/supabase.ts`: wrappers `pushHabitAssignments`, `myHabitAssignments`,
  `habitAssignmentsFor`, `sharedHabits`, `sharedNutrition`, `sharedHabitDetail`,
  `myHabitShares`, `myNutritionShares`, `setHabitShare`, `setNutritionShare`.
- `src/sync/runner.ts:85`: fetch the two new share lists with the existing two;
  `SyncStatus.habitShares`, `nutritionShares` (`src/sync/status.ts:50-52`). Reconcile
  assignments before `syncAccount`.
- `src/sync/trainerView.ts`: `TrainerServer.sharedHabits` and `sharedNutrition`.
  `ClientOverview.habits?: { pct: number | undefined; proteinAvg?: number; proteinTarget?: number }
  | 'none' | 'not shared'`, fetched alongside `checkInsBySpace` (line 61) and validated with
  `isValidAccountRecord` as check-ins are (line 65). The `assigned` count comes from one
  `habit_assignments` read per overview (`count` per space folded into `shared_habits`'s result as
  `assigned int`, so it's still one call).
- `src/domain/clients.ts`: `flagsFor` (line 120) takes an optional `habits` argument the way it
  takes `stalled`. `ClientFlag` gets `{ kind: 'habits'; pct }`, and `flagText` handles it.

Backups and exports:
- `src/domain/backup.ts` already includes every `ACCOUNT_KINDS` (line 62), so the new kinds ride
  along. The summary line (line 125) gains "12 habits, 2,140 habit days". Restore merges them
  like any account record.
- Program export (`src/db/io.ts`): not affected (account kinds aren't in it; GLOSSARY "Program
  export").
- Sign-out clears every account table (`src/sync/spaceLifecycle.ts:66`), so the new ones are
  covered.
- A CSV of habits and nutrition isn't in this phase (it would follow `setsCsv`); see slices.

Mixed app versions: an old app pulls only the kinds its cursor knows (GLOSSARY "Pull cursor"), so
it never sees habits. It never sends them either, so the server's kind check can't trip on it. Old
apps call `set_body_share` and `set_check_in_share`, whose signatures don't change. An old
trainer app ignores the new overview fields.

## edge cases
- **Day boundary and time zones.** Dates are the phone's local date when logged. A trip east
  can make a date appear twice or be skipped. The second log of the same date updates the same
  record; a skipped date is just unscheduled-looking. That's acceptable, and it matches check-ins.
- **Logging past midnight** for the day before goes through "yesterday". Further back, use the
  progress tab: tap a dot in the 28-day strip → `HabitSheet` for that date. A check habit's dot
  toggles directly.
- **Habit kind changed** check → number: old `done` logs no longer count (`kept` reads `value`).
  The editor warns "past days won't count" when it has logs.
- **Target changed**: past days are judged against the current target. Simple; history isn't
  rewritten, only re-read (as `days` changes). Mention it in the editor hint.
- **Two phones**: logs are slot ids per habit and day, last write wins. "+1" on two phones at the
  same time can lose one increment. That's acceptable at this scale; noted in the tests.
- **Habit deleted while logs exist**: not offered. Stopping keeps the history.
- **Trainer edits an assignment while the client is offline**: the client's next sync takes the
  newest. Their logs in between stay (they're per habit and day).
- **Trainer assigns while the client doesn't share**: the client still gets it (the assignment is
  the trainer's). The trainer sees "doesn't share habits" and nothing of how it's going.
- **Client in two trainers' spaces**: each trainer's assignments arrive with their own `from`.
  Each trainer sees, if shared with them, the habits *they* assigned and the client's own habits,
  but not the other trainer's assignments (`shared_habits` filters `from.spaceId` to that space
  or null). This is open question 9.
- **Client turns sharing off**: the trainer's next read shows "doesn't share". Nothing cached
  stays on the trainer's phone beyond the screen's state.
- **Trainer removed and re-added**: re-joining resets the assignment cursor. Assignments still in
  the table come back with the same ids, so the same habits are reused (not duplicated), and any
  `stoppedOn` the client set stays.
- **30-habit limit** reached with an incoming assignment: reconcile still adds it (the trainer's
  cap of 30 per space bounds it). The client's own "+ habit" is disabled until they stop one.
- **Nutrition off with trainer targets assigned**: the targets record is still written (the
  trainer's write isn't lost), but nothing shows until the person turns nutrition on. Their
  `TodayHabits` card shows one line, "Sam set nutrition targets · turn on nutrition", until
  dismissed.
- **Values**: the stepper and inputs clamp to the validation bounds. Typing "1e9" steps is
  refused by the input, not the sync.
- **Deleted program, ended program, swaps**: unrelated, since habits aren't space records.
- **Accessibility**: toggles have `aria-pressed`, dots have labels, and no state is shown by color
  alone (✓, 🔥, rings). 48px targets in the card.

## files to touch
- `src/domain/types.ts`: `Habit`, `HabitLog`, `NutritionDay`, `NutritionTargets`,
  `HabitSource`, `AccountSettings.nutrition`.
- `src/domain/kinds.ts`, `src/domain/checks.ts` (`weekdays`, `totals` helpers): four account
  kinds; `accountSettings` check.
- `src/domain/ids.ts`: the slot-id helpers.
- `src/domain/habits.ts` (+ test), `src/domain/nutrition.ts` (+ test),
  `src/domain/habitAssign.ts` (+ test).
- `src/domain/clients.ts` (+ test): `habits` flag.
- `src/domain/backup.ts`: summary line.
- `src/db/db.ts`: new Dexie version. `src/db/habits.ts` (+ test).
- `src/sync/supabase.ts`, `runner.ts`, `status.ts`, `trainerView.ts` (+ test), and the
  assignment push through a `Remote` like `assign.ts`.
- `src/ui/habits.tsx` (new): `TodayHabits`, `HabitSheet`, `NutritionSheet`, `HabitEditor`,
  `MyHabits`, `ClientHabits`, `HabitShare`, `NutritionShare`.
- `src/ui/screens/Today.tsx`, `Progress.tsx`, `Clients.tsx`, `Sync.tsx`,
  `src/ui/router.ts` (habit editor route), `src/ui/components/AccountSettingsCard.tsx`
  (nutrition switch).
- `supabase/schema.sql`, `src/sync/schema.test.ts`.
- `src/legal/privacy.html`.
- `e2e/habits.spec.ts`, `e2e/habits-trainer.spec.ts`, `e2e/nutrition.spec.ts`,
  `e2e/fake-supabase.ts` (new functions).
- `GLOSSARY.md`: the terms below (in the implementing PR, not this spec's).

## tests
unit (vitest):
- habits: `scheduledOn` around start, end and stop dates and weekdays; `kept` for check, at least,
  at most, no target; `streak` examples 1–5, days off skipped, today unkept not breaking, start
  date bound; `adherence` clipping, zero scheduled → undefined; `overallAdherence` across habits
  with different schedules; `lastWeekRange` across a DST change (as `previousWeekKey`).
- nutrition: averages skip missing days; `kcalFromMacros`.
- habitAssign: create, update when newer, ignore when older or the same, `endDate` on delete,
  `stoppedOn` kept through a trainer edit, ids stable across two runs (idempotent), targets
  replaced, nothing else touched, invalid assignment ignored.
- kinds/validate: accepts each kind's good shapes; rejects a check habit with a target, unsorted
  or out-of-range `days`, `value: -1`, protein 5,000, a nutrition day with no field, a log with
  neither `done` nor `value`, a bad date.
- db/habits: toggle twice → soft-deleted log; `addToHabit` from nothing → `step`; clear and undo;
  `stopHabit` undo; delete refused with logs.
- clients: `habits` flag only when shared, ≥ 5 scheduled and < 50%; text; sort order.
- trainerView: the overview joins shared habits per space; 'not shared' vs 'none'; malformed rows
  dropped.
- sync (PGlite, ADR 0001, `schema.test.ts`):
  - the kind lists match `ACCOUNT_KINDS`.
  - `push_habit_assignments`: the trainer of the space succeeds; the client of that space, a
    stranger, and the trainer on a personal space are refused (42501); the 31st live assignment is
    refused; a future-dated row takes the server's time.
  - `my_habit_assignments` returns only spaces where you're a client, by rev; it returns nothing
    after leaving.
  - `set_share('habits'|'nutrition')` by a client only; the row goes when every flag is off;
    leave/remove/delete clear it.
  - `shared_habits` and `shared_nutrition` return nothing for non-sharers, someone else's clients,
    or a personal space; `shared_habit_detail` refuses a non-trainer.
  - `push_account_records` accepts the new kinds; the separate log cap holds.
- backup: round trip keeps habits and logs; summary line.

e2e (playwright, 390×844, `page.clock` fixed):
- `habits.spec.ts`: add "water ≥ 8 glasses, step 1" from presets; on the workout tab tap "+1" ×8
  → ✓ and 🔥 1; add the mobility check → 1 tap ticks it; next day (clock +1 day) the streaks show;
  "yesterday ›" before noon logs sleep for yesterday; stop a habit, undo.
- `nutrition.spec.ts`: off by default (no row on the workout tab); turn it on, set protein 140 →
  the row shows "0 / 140 g"; "hit my targets" + save = 2 taps; the progress card average.
- `habits-trainer.spec.ts` (trainer fixture, two contexts): the trainer assigns "steps ≥ 8,000"
  → the client's workout tab shows it "from {trainer}" after a sync; the overview reads "doesn't
  share habits"; the client ticks "share my habits"; the client logs three days; the trainer's
  overview shows the percentage, and the client page the dots; the trainer stops the assignment →
  the client's habit stops and keeps its history; the client leaves → the habit is still there and
  editable.

## privacy & security
privacy policy (`src/legal/privacy.html`):
- "What we store", after weekly check-ins (lines 41-42): **Habits and nutrition, if you use
  them:** the habits you or your trainer set (a name, a target, which days), whether you kept each
  one each day or the number you logged (steps, glasses of water, hours of sleep…), and, only if
  you turn nutrition on, your daily totals of protein, carbs, fat and calories and your targets.
  This can be health information, so it's kept to your account and shared with a trainer only if
  you turn that on for them.
- "Trainer and client links" (line 46): add "and which trainers you share your habits or
  nutrition with, and the habits a trainer assigned you."
- "Who sees what", your trainer (lines 71-75): "A trainer can assign you habits and nutrition
  targets; they're copied into your account and stay yours. They see whether you keep them, and
  your daily nutrition totals, only if you choose **share my habits** or **share my nutrition**
  for that trainer. Each is a separate choice, off unless you turn it on, and both stop if you
  leave the trainer or they remove you."
- Deleting your account (line 101): add habits and nutrition to the list. Leaving (line 105): "The
  client keeps their body weight, check-ins, habits and nutrition."
- The backup paragraph (lines 61-62) lists the account data; add habits and nutrition.

threats:
- **Trainer → client writes**: the trainer gets a write path only into `habit_assignments` of
  spaces they train (role-checked, capped at 30 live rows and 2 KB each). The client's phone
  validates every row before copying it and copies only definition fields, so an assignment can't
  set `from`, `stoppedOn`, `order` or anything outside the habit shape. Names are rendered as text
  by React. A hostile trainer could at most create 30 odd habits, which the client can stop.
- **Reads**: logs and nutrition leave the owner's account only through the security-definer
  functions, each joining `body_shares` with the right flag and `space_members.role = 'client'`
  (as `shared_check_ins` does), and only to the trainer of that space. Each flag is separate, so
  sharing habits doesn't reveal nutrition.
- **Clients can't write assignments** (role check), and can't read another client's (keyed by
  `space_members` of `auth.uid()`).
- `habit_assignments` has RLS on with no policies and all grants revoked, so it's functions only.
- Sensitive-data posture: nutrition is off by default, there are no streaks or red for food, and
  the wording is neutral (open question 7).

## glossary (proposed terms for GLOSSARY.md)
- **Habit**: something a person means to do every day or on set weekdays, outside their
  programs: a tick ("10 min mobility") or a number against a target ("8,000 steps"). An account
  record. _Avoid_: goal (that's a set plan's), task, routine.
- **Habit log**: one day's tick or number for one habit. _Avoid_: entry, check-in (that's
  weekly).
- **Habit assignment**: a habit a trainer writes for a client, held on the server for that space.
  The client's phone copies it into their account as an **assigned habit**, whose definition
  stays the trainer's while they're the client's trainer. _Avoid_: shared habit.
- **Kept** (a habit, on a day): the day was scheduled and its log meets the target.
  _Avoid_: done (that's a set), hit (that's a goal).
- **Streak** (of a habit): scheduled days kept in a row, up to today; days off don't break it,
  and an unkept today doesn't either. _Avoid_: chain. (The phase 6 weekly training streak is a
  different streak; say "training streak" for that one.)
- **Habit adherence**: kept ÷ scheduled days over a range. _Avoid_: compliance, score.
- **Nutrition totals**: one day's protein, carbs, fat and calories, typed as totals; never
  foods or meals. _Avoid_: food log, diary, macros (on its own).
- **Nutrition targets**: the totals a person aims for each day, set by them or assigned by
  their trainer. _Avoid_: budget, plan.
- **Share** (update): body weight, check-ins, habits and nutrition, each a separate flag.

## open questions
1. **Nutrition scope against the "calorie tracking" non-goal.** Options: (a) none, habits only;
   (b) targets only, with nothing logged; (c) **daily totals with targets, no food database
   (proposed)**; (c′) as (c) but protein only, which avoids calories entirely; (d) a food log with
   a database, which would break the non-goal. **Recommend (c), off by default.** One sheet a day
   is a light cost, it's what coaches ask clients for, and it keeps the app out of the food
   database and licensing business. If "calorie tracking" was meant literally, pick (c′). The
   habits half doesn't depend on this answer.
2. **Separate share flags for habits and nutrition?** **Recommend yes.** Food is more sensitive
   than steps, and phase 22 sets the precedent of a flag per kind of data.
3. **What may a client change on an assigned habit?** **Recommend: stop it, and its order, but
   not its definition** while that trainer is theirs. The trainer sees "stopped by {client}".
   Alternative: the client may edit anything, and the trainer's next edit overwrites it.
4. **"N times a week" habits** (mobility 3× a week, any days). **Recommend later.** Streaks and
   adherence need a weekly variant, and weekdays cover most cases.
5. **Trainer targets replace the client's own nutrition targets?** **Recommend yes**, with a
   toast; two sets of targets would be confusing. The client sees them read-only while linked.
6. **Accept or decline assigned habits?** **Recommend no step.** They arrive and can be stopped,
   as in Trainerize.
7. **Streaks and colors for nutrition?** **Recommend none**: no streaks, no red, no "over"
   wording. That avoids pushing people towards restriction. Averages only.
8. **Account record cap** with daily logs: **recommend a separate 50,000 cap each for
   `habitLogs` and `nutritionDays`**, over raising the 20,000 account cap for everything.
9. **Client with two trainers**: should each see the other's assignments when shared?
   **Recommend no**: each sees their own assignments plus the client's own habits.
10. **Should the habits card show for trainers' own accounts and individuals too?** **Recommend
    yes**: habits are anyone's. Only assignment is trainer-specific.

## suggested slices
1. **own habits**: types, kinds, Dexie, SQL kind lists, `habits.ts`, `db/habits.ts`,
   `TodayHabits` (check and number, "+step", sheet, yesterday), `MyHabits` and `HabitEditor`,
   backup line, privacy wording for habits, `habits.spec.ts`.
2. **sharing and the overview**: `body_shares.habits`, `set_share`, `shared_habits`,
   `shared_habit_detail`, `HabitShare` toggle, `ClientHabits` (read-only), overview line and
   `habits` flag, PGlite tests.
3. **assigned habits**: `habit_assignments` and its three functions, reconcile in the sync run,
   assign/edit/stop from `ClientHabits`, "from Sam", the locked editor, the first-arrival share
   prompt, `habits-trainer.spec.ts`.
4. **nutrition** (after open question 1): `nutritionDays`, `nutritionTargets`, settings switch,
   `NutritionSheet`, progress card, `nutrition` share flag and `shared_nutrition`, the trainer's
   targets (an assignment row), overview "protein avg", privacy wording, `nutrition.spec.ts`.
5. (optional) a CSV of habit logs and nutrition days beside `setsCsv`.
