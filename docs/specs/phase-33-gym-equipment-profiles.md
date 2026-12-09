# phase 33: gym equipment profiles

## goal
Let a person say what each place they train at has ("home: dumbbells to 50 lb, a bench, bands";
"work gym: everything"), and have the app use it. With a gym picked for today, the workout shows
which planned exercises need something the gym lacks and offers a quick swap for them, swap
suggestions and the library picker prefer what can be done there, plate math loads that gym's
bar and plates, and a dumbbell or kettlebell weight the rack doesn't have shows the nearest ones.
A trainer the client shares their gyms with sees them while writing the client's program.

Nothing changes for someone with no gyms, and nothing adds a tap to a normal set: the gym is
sticky (picked once, kept until changed) and every flag is a line to read, never a step to pass.

## scope
in:
- `gyms`: a new **account record** kind (follows the person across spaces, like timers and
  check-ins): a name, the equipment it has (the catalog's vocabulary), the dumbbell and
  kettlebell weights on its rack, and optionally its own bar and plates.
- `AccountSettings.gymId`: the gym in use ("where I train now"); sticky, synced.
- `src/domain/gyms.ts` (pure): what an exercise needs (`needsOf`), whether a gym has it
  (`doableAt`), what's missing (`missingAt`), rack weights (`rackFor`, `nearestOnRack`), the
  gym's plates (`gymPlates`).
- today / preview / logger: a gym chip, "not at …" flags on planned exercises, a one-tap way into
  the quick swap (phase 20) with suggestions filtered to the gym.
- `similarTo` (`src/domain/library.ts:251`) and the quick swap sheet (`src/ui/swap.tsx`) filter
  and rank by the gym; the permanent swap sheet and `NameField` mark entries the gym lacks.
- plate line and warm-ups (`src/ui/components/Plates.tsx`) read the gym's plates when it has its
  own; the account's plates (`AccountSettings.plates`) stay as the default.
- rack line in the logger: "no 47.5s here · 45 or 50", like the plate line's "can't load".
- the quick swap's start weight (`last(n)?.weight` in `SwapTodaySheet`) snaps down to the rack.
- sharing gyms with a trainer: a third flag on `body_shares` (opt-in per trainer, off by default);
  the trainer sees the client's gyms in the client's space and "not at home" marks in the day
  editor.

out (non-goals):
- changing goals to fit a gym: generated goals (`generatePlans`) never look at a gym. A trainer's
  "50 lb" stays 50 lb; the logger says the rack stops at 45. Goals are space records shared with
  the trainer; a gym is a per-day fact about one person.
- swapping a whole day at once ("do today at home"), or a program that adapts to a gym (that's
  "AI or adaptive workout generation", listed under "possible in the future").
- named machines ("leg press", "smith machine", "hack squat"): the catalog's vocabulary has one
  `machine`; see open question 2.
- remembering per gym which exercises were swapped out ("no leg press here"): open question 3.
- recording the gym on a finished workout or on logged sets (open question 4).
- location (GPS / wifi) to pick the gym. The PWA would need a permission prompt for little gain.
- equipment on the shared library's review screen (`LibraryReview.tsx`): unchanged.

## user stories
- as a lifter, I add "home" once: dumbbells 5–50 by 5, a bench, bands, no barbell. On Saturdays I
  tap the gym chip, pick home, and today's list marks "cable row · no cable at home"; I tap that
  row's "swap for today" and get dumbbell rows and band rows first.
- as a lifter at the work gym, nothing is flagged and the workout looks like it did before.
- as a lifter at home, the logger says "no 52.5s here · 50" under a dumbbell goal of 52.5, and the
  + / − buttons step through the weights I actually own.
- as a lifter whose hotel gym has 20 kg and 10 kg plates only, the plate line loads with those
  while that gym is picked, and my home settings are untouched.
- as a lifter who is a client of a trainer, I tick "share my gyms with Sam" and Sam sees them.
- as a trainer, while writing a client's week I see "home: dumbbells to 50 lb, bench, bands" at
  the top of the day editor and a "not at home" mark on the barbell squat I just added.
- as someone with no gyms, I never see any of this beyond one "gyms" row on the account tab.

## equipment vocabulary
One vocabulary: the catalog's `EQUIPMENT` (`src/domain/library.ts:35`):
`barbell, dumbbell, kettlebell, cable, machine, bodyweight, band, bench, pull-up bar, cardio
machine, other`. The server checks shared library entries against the same list
(`library_*` in `supabase/schema.sql`), and a test keeps them in sync. A gym lists a subset:

- `bodyweight` is always available and never shown as a choice.
- `other` (56 imported entries: jump rope, sandbag, medicine ball…) is unknown: never flagged.
- the gym-facing labels: barbell (and plates), dumbbells, kettlebells, cable station, machines,
  bands, bench, pull-up bar, cardio machines. Plus two gym-only items that match `Bar`
  (`src/domain/plates.ts:20`): `ez bar`, `trap bar`. They aren't catalog equipment; an exercise
  needs one only through its `bar` field (phase 20).

```ts
// src/domain/gyms.ts
export const GYM_EQUIPMENT = ['barbell', 'dumbbell', 'kettlebell', 'cable', 'machine', 'band', 'bench', 'pull-up bar', 'cardio machine', 'ez bar', 'trap bar'] as const;
export type GymEquipment = (typeof GYM_EQUIPMENT)[number];
```

### what an exercise needs
The catalog's `equipment` lists mix two meanings: "any of these" (`goblet squat: dumbbell,
kettlebell`; `chest fly: cable, dumbbell, machine`) and "all of these" (`bench press: barbell,
bench`). Counted over the shipped data, `bench` is the only item that is ever a *support* rather
than the thing loaded. So the rule splits it that way:

- **implements**: every listed item except `bench` and `other`. Any one is enough.
  `bodyweight` among them makes the exercise always doable (`glute bridge: bodyweight, barbell`).
- **supports**: `bench`. Needed when listed.

```ts
export interface Needs { anyOf: Equipment[]; allOf: GymEquipment[] }   // anyOf empty: no implement needed
export function needsOf(ex: { name: string; metric: Metric; bar?: Bar }, library: LibraryEntry[]): Needs | undefined;
```
- From the library entry (`findInLibrary`, which covers aliases): split as above.
- Not in the library: a guess from words in the name, the same words `plates.ts` and `perSide.ts`
  already use: dumbbell/db, kettlebell/kb, cable, machine/smith/leg press/hack squat, band,
  barbell/bb, pull-up/chin-up, bench (as a support only with "bench press", "incline", "decline").
  No recognisable word → `undefined`: unknown, **never flagged**. A typed exercise like
  "sled push" stays unflagged rather than wrongly flagged.
- `barOf(ex)` (`plates.ts:111`) adds to `anyOf`: `ez` → `ez bar`, `trap` → `trap bar`; `barbell`
  → `barbell` when the library didn't already say so. An exercise whose bar is chosen as `none`
  doesn't drop its library implements.
- Intervals (`metric: 'interval'`): `undefined` (a timer can't be swapped anyway,
  `swap.ts:36`).

Worked examples (home = dumbbell, bench, band):
| exercise | needs | at home |
|---|---|---|
| bench press | any barbell; all bench | ✗ no barbell |
| dumbbell bench press | any dumbbell; all bench | ✓ |
| romanian deadlift | any barbell, dumbbell | ✓ |
| face pull | any cable, band | ✓ |
| lat pulldown | any cable, machine | ✗ no cable or machine |
| glute bridge | bodyweight | ✓ |
| hip thrust | any barbell; all bench | ✗ no barbell |
| ez bar curl (bar: ez) | any ez bar (+ library's) | ✗ unless the library also lists dumbbell |
| "sled push" (typed) | unknown | not flagged |
| jump rope | other | not flagged |

```ts
export function doableAt(needs: Needs | undefined, gym: Gym): boolean;        // unknown → true
export function missingAt(needs: Needs | undefined, gym: Gym): GymEquipment[]; // for "no cable at home"; [] when doable
```
`missingAt` names the implements (all of `anyOf`, "no cable or machine") or the missing supports.

## data model
### new record kind: `gyms` (account records)
```ts
// src/domain/types.ts
/** A place someone trains and what it has (see domain/gyms.ts). An account record: it follows the person. */
export interface Gym extends BaseRecord {
  name: string;                               // "home", "work gym"; ≤ LIMITS.gymName (40)
  /** What it has. A "full gym" is every item. */
  equipment: GymEquipment[];
  /** Dumbbell weights on the rack, one dumbbell, ascending; per unit. Missing: any weight (no rack line). */
  dumbbells?: Partial<Record<Unit, number[]>>;
  /** Same for kettlebells. */
  kettlebells?: Partial<Record<Unit, number[]>>;
  /** Its own bar and plates per unit. Missing unit: the account's (AccountSettings.plates). */
  plates?: Partial<Record<Unit, PlateSet>>;
  /** Hidden from the picker but kept (an old hotel). */
  archived?: boolean;
}

interface AccountSettings {
  …
  /** The gym in use now. Missing, or pointing at a deleted/archived gym: none (everything as before). */
  gymId?: ID;
}
```
Why an account record: it describes the person, not a program. A client of two trainers trains at
the same home with the same dumbbells whichever space is shown; check-ins (phase 23) set the
pattern. A space record would also hand it to the trainer automatically, which sharing should
decide (privacy below).

Why `gymId` in account settings, not per phone: the person carries the phone to the gym, but a
desktop or second phone showing "home" while they're at work is harmless, and keeping it in
settings means no new local-only store. The workout in progress (`WorkoutSession`,
`src/db/workout.ts:18`) does **not** copy it: changing the gym mid-workout applies at once.

Ids are fresh (`newId`), not slot ids. Limit: 10 live gyms per account (checked on the phone;
the server's 20,000 records per account in `push_account_records` caps the rest).

### checks (`src/domain/kinds.ts`, shared by sync, backup restore and import)
```ts
gyms: account<Gym>({
  noun: 'a gym',
  check: (d) =>
    str(d['name'], LIMITS.gymName) &&
    Array.isArray(d['equipment']) && d['equipment'].length <= GYM_EQUIPMENT.length &&
    d['equipment'].every((q) => oneOf(q, GYM_EQUIPMENT)) && new Set(d['equipment']).size === d['equipment'].length &&
    opt(d['dumbbells'], rackCheck) && opt(d['kettlebells'], rackCheck) &&
    opt(d['plates'], platesCheck) &&
    opt(d['archived'], (v) => typeof v === 'boolean'),
}),
```
- `rackCheck` (new, `checks.ts` next to `platesCheck` at line 57): an object of `lb`/`kg` → array
  of 1–60 distinct numbers in (0, 500], ascending.
- `accountSettings` gains `opt(d['gymId'], id)`.
- `LIMITS.gymName = 40`.

### local database (`src/db/db.ts`)
`this.version(10).stores({ gyms: 'id, updatedAt, dirty' })`. No upgrade function: no gym exists
yet. Existing `AccountSettings.plates` stays where it is (it's the default, not migrated into a
gym), so nothing needs moving.

### plates: per account or per gym?
Both, layered. `AccountSettings.plates` stays the account's bar and plates and is what's used with
no gym, or a gym with no plates of its own. A gym's `plates[unit]` overrides one unit. The plates
setting (`PlatesSetting.tsx`) reappears inside the gym sheet as "this gym's bar and plates", with
"same as my default" as the unset state. Moving plates wholly into gyms would force everyone who
set plates in phase 20 to make a gym first; layering keeps them working unchanged.

`ez bar` / `trap bar` weights stay `BAR_WEIGHTS` (`plates.ts:46`); per-gym shaped-bar weights
are out of scope (the per-exercise bar sheet already covers an odd bar).

## schema and sync (supabase/schema.sql)
- `account_records_kind_check` (line 420) and the kind list in `push_account_records` (~line 477)
  gain `'gyms'`. `schema.test.ts` fails until both match `ACCOUNT_KINDS`.
- Old phones: the new kind never reaches them (the pull asks by kind; GLOSSARY "pull cursor").
  A phone that updates does one **catch-up** for `gyms`. An old phone ignores the unknown
  `gymId` on account settings and keeps it: the replicator stores pulled rows whole
  (`table.put(withoutSyncMark(row.data))`, `replicator.ts:258`) and `updateAccountSettings`
  (`db/account.ts:38`) spreads the stored row. Worst case (last write wins on settings from an
  old phone that never had it) the gym in use reverts to none, one tap to fix.
- Sharing: `body_shares` gets `alter table … add column if not exists gyms boolean not null
  default false`. `set_share` accepts `'gyms'` (the `p_what` check at ~line 563, the insert, the
  `on conflict` update, and the delete-when-nothing-shared clause gains `and not b.gyms`).
  New `set_gym_share(p_space, p_on)`, `my_gym_shares()` (like `my_check_in_shares`) and
  `shared_gyms(p_space)` (like `shared_body_entries` at line 600: the trainer of a client space
  gets that client's `gyms` rows when the flag is on; nothing, not an error, when off). All
  `security definer`, `set search_path = ''`, listed in the grants block (~line 1009).
- Leaving, removal and space deletion already delete `body_shares` rows (lines 322, 341), which
  ends the share. Account deletion already deletes `account_records` (line 396).
- `src/sync/trainerView.ts`: `sharedGyms(space): Promise<Gym[]>` beside `sharedBodyEntries`,
  filtered through `isValidAccountRecord('gyms', …)`.
- Backup (phase 24): `src/domain/backup.ts` is keyed by kind from `ACCOUNT_KINDS`, so gyms are
  backed up and restored with no change. Program export (`db/io.ts`): space records only, so
  untouched.

## domain logic: `src/domain/gyms.ts` (new, pure)
```ts
export const FULL_GYM: GymEquipment[] = [...GYM_EQUIPMENT];
export function needsOf(...): Needs | undefined;                 // above
export function doableAt(needs, gym): boolean;
export function missingAt(needs, gym): GymEquipment[];
export function missingText(missing: GymEquipment[], gym: Gym): string;   // "no cable or machine at home"

/** The live gym in use, if any: settings.gymId → a live, unarchived gym. */
export function gymInUse(gyms: Gym[], gymId?: ID): Gym | undefined;

/** The gym's plates for a unit, else the account's. */
export function gymPlates(gym: Gym | undefined, account: Record<Unit, PlateSet>): Record<Unit, PlateSet>;

/** Which rack an exercise's weight is checked against: one dumbbell or one kettlebell, or none. */
export function rackKindOf(ex: { name: string; metric: Metric; perSide?: PerSide }, library): 'dumbbell' | 'kettlebell' | undefined;
export function rackFor(gym: Gym | undefined, kind, unit: Unit): number[] | undefined;
export type RackResult = { kind: 'onRack' } | { kind: 'nearest'; below?: number; above?: number };
export function nearestOnRack(weight: number, rack: number[]): RackResult;
/** The rack weight one step up or down from `weight` (for the stepper); undefined past the ends. */
export function rackStep(weight: number, rack: number[], dir: 1 | -1): number | undefined;
/** The heaviest rack weight at or under `w` (quick swap start weights). */
export function rackFloor(w: number, rack: number[]): number | undefined;

/** "dumbbells 5–50 by 5" / "dumbbells 5, 8, 12, 15" for summaries. */
export function rackText(rack: number[], unit: Unit): string;
/** "dumbbells to 50 lb · bench · bands" — the one-line summary a trainer sees. */
export function gymSummary(gym: Gym, unit: Unit): string;
```
rules:
- `rackKindOf` returns a kind only when the logged number is the weight of **one** implement:
  `perSideOf(ex).weight` (two dumbbells, "/ side", phase 15) or a one-implement name
  (`ONE_IMPLEMENT` in `perSide.ts`, exported: goblet, single-arm, swings…). Implement: kettlebell
  if the name says so, else dumbbell if the name or the library's first equipment says so. Two
  dumbbells logged as a total (per side turned off by hand) → `undefined`: no rack line rather
  than a wrong one.
- `nearestOnRack`: in hundredths like `loadFor` (`plates.ts:134`), so 2.5 / 1.25 never drift.
  Above the heaviest → `{ below: max }`; under the lightest → `{ above: min }`.
- `rackStep`: from a weight not on the rack, + goes to the next one above, − to the next one
  below. Past either end: `undefined` (the stepper falls back to its normal step, so nothing is
  ever stuck).
- `gymInUse`: deleted, archived or unknown id → `undefined` (treated as "no gym").

### swap suggestions (`src/domain/library.ts`)
`similarTo(name, entries, limit = 5, gym?: Gym)`:
- With a gym: entries not `doableAt(needsOf(entry), gym)` are dropped; the equipment-overlap term
  in the score (`x.equipment.filter((q) => self.equipment.includes(q)).length`) only counts items
  the gym has, so "lat pulldown at home" ranks band and dumbbell rows over other cable moves.
- If the gym filter leaves nothing, return the unfiltered list and let the UI say so (below).
- Without a gym: unchanged (existing tests keep passing).

`recommend.ts` (`recommendStartWeight`) is program-level (next program's start weights) and
stays gym-blind: a program outlives any one day's gym. The only place a gym touches a start
weight is the quick swap, below.

### quick swap (`src/db/swap.ts`, `src/domain/swap.ts`)
No change to the record shape. `SwapTodaySheet` passes a start weight already snapped:
`rackFloor(last(n)?.weight, rackFor(gym, rackKindOf(replacement), unit)) ?? last(n)?.weight`.
`todaySwap` itself stays gym-free.

## UI
All at 390px, thumb zone, theme tokens only (`text-dim`, `text-miss`, `border-line`…), no hover.
Every gym affordance is hidden when the account has no live gyms.

**account tab** (`AccountSettingsCard.tsx`)
- A "gyms" row above "bar and plates": "none yet ›" or "home · work gym ›". Opens a `BottomSheet`
  (one level) listing gyms (tap to edit, "+ add a gym"). Archived gyms in a collapsed "archived"
  group.
- The existing "bar and plates" section is relabelled "default bar and plates" once any gym exists.
- For a client: under the gyms row, "share my gyms with {trainer}" checkbox per trainer space,
  styled and saved like the body weight and check-in shares (phase 23). Off until ticked.

**gym sheet** (new `src/ui/gyms.tsx`, opened from the account tab or the gym chip)
- name field (placeholder "home"), then a "full gym" toggle on top: on = all items, chips hidden.
- equipment chips (`Chips` pattern from `LibraryPicker.tsx:116`, `h-11` here for thumbs,
  `aria-pressed`): barbell · dumbbells · kettlebells · cable · machines · bands · bench ·
  pull-up bar · cardio · EZ bar · trap bar.
- with dumbbells on: "dumbbell weights" → a `Segmented` lb/kg (default the account unit), then
  presets in one row: "any" (no rack line) · "5–50 by 5" · "custom". Custom: chips of the common
  sizes for the unit (lb 2.5–120 in the usual steps; kg 1–50) like `PlatesSetting`'s plate
  chips, plus a number box to add an odd one (adjustable dumbbells: 52.5). Same for kettlebells
  (kg chips 4–48 in competition steps; lb 10–106).
- with barbell on: "this gym's bar and plates" → collapsed "same as my default ›"; expanding shows
  `PlatesSetting` bound to the gym, and "use my default" to clear.
- archive / delete at the bottom (delete with the usual undo toast; it's an account record, soft
  deleted like timers).

**gym chip** (`Today.tsx`, the workout header; `Preview`, line 389)
- With one or more live gyms: a chip in the header sub-line, "📍 home ▾" (text + icon, not
  color-only), `min-h-11`. One tap opens a small `BottomSheet`: the gyms as big buttons, "no gym",
  "edit gyms ›". Picking saves `gymId` and closes: one tap to open, one to pick, and only when it
  changes. Shown also during a workout in progress.
- No gym in use but gyms exist: "📍 which gym?" in `text-dim`; nothing else is flagged.

**today / preview exercise list** (`ExerciseList` in `Today.tsx`)
- A planned exercise not doable at today's gym: a second line under the name in `text-miss`,
  "no cable at home", and a "⚠" glyph so it isn't color-only. Done exercises aren't flagged.
- Preview: above the list, when any are flagged, "2 exercises need things home doesn't have".
- Replacements (`InsteadOf`) are judged like any exercise.

**logger** (`Logger.tsx`)
- Flagged exercise: a line under the header/notes, "⚠ no cable at home" and, when `canSwap`, a
  `Button` "↔ swap for today" (`size="lg"`, opens `SwapTodaySheet`). This is the existing swap
  button promoted, not a new step: logging the exercise as planned still works (maybe the gym has
  one after all, or `machine` was too coarse).
- Rack line under the weight stepper (beside `PlateLine`, which shows only for bars, so they
  never both show): when `rackFor` has a rack and the weight isn't on it, "no 47.5s here · 45 or
  50" in `text-miss`; tapping 45 or 50 sets the weight (no extra tap on the normal path, since
  the line is absent when the goal is on the rack). Heavier than the rack: "heaviest here: 50".
- Stepper: with a rack, + / − call `rackStep` and fall back to the exercise's step past the ends.
  Unchanged with no rack ("any").
- Plates: `usePlateSet` (`Plates.tsx:15`) uses `gymPlates(gymInUse(...), settings.plates)`.
  A barbell exercise at a gym without a barbell: the plate line is replaced by the flag above.
  The plates sheet's "change the bar" stays per exercise.
- Warm-up ramp (`WarmupRow`) uses the same plate set.

**swap for today sheet** (`src/ui/swap.tsx`, `SwapTodaySheet`)
- Suggestions: `similarTo(ex.name, library, 5, gym)`. Title line under the intro: "at home" so
  the filter is visible. If the gym filter emptied the list and the unfiltered one was used:
  "nothing similar at home; all similar exercises:" in `text-dim`, and each row not doable gets
  "not at home".
- "something else" `NameField` gets `gym` (below).
- Start weight snapped to the rack (domain above), so a 52.5 lb history doesn't fill 52.5 at home.

**permanent swap and "similar exercises"** (`ExerciseDetail.tsx:258`, `SwapSheet`)
- A permanent swap is for the program, not today: no filtering. Each suggestion row gets a dim
  note per gym it can't be done at, e.g. "not at home"; for a trainer in a client's space the
  client's shared gyms are used. Nothing when there are no gyms.

**library picker** (`NameField`, `Suggestions` in `LibraryPicker.tsx`)
- New optional `gym?: Gym` and `preferDoable?: boolean` props. With `gym`: the right-hand text of
  a not-doable entry becomes "not at home" (instead of the metric). With `preferDoable` (quick
  swap, adding to a one-off workout, adding mid-workout): a stable re-sort putting doable entries
  first within the search's top results (`searchLibrary(value, library, 10)` then slice 5 after
  the sort). Program writing (day editor, exercise form) passes `gym` only: search order stays
  predictable while writing.

**trainer, in a client's space** (`DayEditor.tsx`, `ExerciseForm.tsx`, `ProgramEditor.tsx`)
- If the client shares gyms: a collapsed card at the top of the program editor, "Alex trains at:
  home (dumbbells to 50 lb · bench · bands) · work gym (full)" (`gymSummary`). In the day editor,
  each exercise row gets "not at home" in `text-dim` for every shared gym that lacks it (a full
  gym never adds a note). The library picker gets the client's first non-full gym as `gym`.
- If they don't share: nothing (no "doesn't share gyms" nag in the editor; the clients overview
  doesn't change either).
- Read via `trainerView.sharedGyms(space)` when the client's space is shown, cached for the
  session like shared body weight; offline → no marks, no error.
- The trainer's own space (writing a program to assign later) shows no client gyms: at assign
  time nothing is checked (open question 5).

**one-off workouts** (`oneOff.ts` flows): adding an exercise passes `gym` + `preferDoable`.

## edge cases
- No gyms, or `gymId` unset / pointing at a deleted or archived gym: everything as today. A
  synced deletion of the gym in use quietly falls back to none.
- Gym with an empty equipment list: only bodyweight and unknown exercises are doable; many flags,
  which is correct ("hotel room").
- `machine` is coarse: a gym with "machines" makes every machine exercise doable. Open question 2.
- A replacement is itself not doable (typed "cable row" at home): flagged too; swapping again
  works as phase 20 describes.
- A superset with one flagged exercise: the flag sits on that exercise; the round flow doesn't
  change. Swapping it keeps `supersetId` (`todaySwap` already does).
- Rack in lb, exercise in kg (each exercise keeps its own unit): `rackFor(gym, kind, unit)` looks
  up the exercise's unit only; no conversion. A gym with only an lb rack shows no rack line on kg
  exercises.
- Per-side bodyweight-plus-load ("weighted pull-up"): `rackKindOf` is undefined unless the name
  says dumbbell/kettlebell.
- Effort/deload goals (phase 21) like 63 lb from a 60% deload: the rack line offers 60 or 65.
  The goal isn't changed.
- Two phones, gym changed on one mid-workout: the other picks it up on the next sync run; flags
  are computed at render, so they follow.
- Client of two trainers, sharing gyms with one: only that trainer's `shared_gyms` returns rows.
- Client leaves: the `body_shares` row goes, the trainer's next read returns nothing, cached marks
  vanish on the next load.
- Restore from a backup (phase 24): gyms merge like any account record (newer wins).
- Exercise names in other languages (the library allows any letters): the name guess finds no
  English word → unknown → not flagged.
- Many gyms: the chip sheet shows up to 10; more are refused at "+ add a gym" ("10 gyms is the
  most; archive one").

## tests
unit (vitest):
- `gyms.test.ts`: `needsOf` for every row of the worked-examples table; library alias lookup;
  name guesses (db, kb, smith, "incline" → bench); unknown → undefined; `bar: 'ez'` adds ez bar;
  `doableAt` / `missingAt` (any-of, all-of, bodyweight, other); `gymInUse` ignores deleted and
  archived; `gymPlates` layering per unit; `rackKindOf` (per side, goblet, kettlebell names, total
  dumbbells → undefined); `nearestOnRack` exact / between / above max / below min / 2.5 steps
  without drift; `rackStep` both directions, off-rack start, past the ends; `rackFloor`;
  `rackText` ("5–50 by 5" vs a list); `gymSummary` (full gym → "full").
- `library.test.ts`: `similarTo` with a gym drops not-doable entries, prefers what the gym has,
  returns the unfiltered list when the filter empties it; without a gym the old expectations hold.
- `kinds` / `validate.test.ts`: accepts a gym; rejects unknown equipment, duplicates, unsorted
  or 61-long racks, a rack weight of 0, bad plates, a 41-char name; settings with `gymId`.
- `checks.test.ts`: `rackCheck`.
- `db/account.test.ts`: `gymId` saved and cleared; plates default untouched when a gym sets its own.
- `db/swap.test.ts`: quick swap from the sheet with a rack snaps the start weight down.
- `backup.test.ts`: gyms round-trip.
- sync (PGlite, ADR 0001; `schema.test.ts`): `gyms` accepted by `push_account_records`;
  `set_share('gyms')` on/off; `shared_gyms` returns rows only for a sharing client of that space,
  nothing for a non-member, a trainer of another space, or after the client leaves; a row with
  only `gyms` true survives, all false is deleted; kind lists match `ACCOUNT_KINDS`.

e2e (playwright, 390×844):
- `gyms.spec.ts`: on the account tab add "home" (dumbbells 5–50 by 5, bench, bands); from a
  built-in template open today, pick home from the chip → a barbell exercise shows "no barbell at
  home"; open it → "swap for today" → the first suggestion is doable → logged as the replacement.
  Log a planned dumbbell set whose goal is 52.5 → "heaviest here: 50", tap 50 → ✓ logs 50.
  Switch the chip to "no gym" → no flags. A normal set still logs in 2 taps with home picked.
- `gym-plates.spec.ts`: give "hotel" kg plates 20 and 10 only; a 60 kg squat shows "bar + 20 ·
  … / side" at hotel and the default plates with no gym.
- `gym-share.spec.ts` (trainer fixture): the client ticks "share my gyms"; the trainer opens the
  client's program editor → the summary card and a "not at home" mark in the day editor; the
  client unticks → gone after reload.

## privacy & security
- Privacy policy (`src/legal/privacy.html`): add "the gyms you set up (a name you choose and the
  equipment there) and which one you're using" to what's stored, and that they're shared with a
  trainer only if you turn that on, per trainer, like body weight and check-ins.
- What it reveals: a gym name can be a place ("Ridgeview Y", "home"). It's free text the person
  chooses; the UI suggests generic names. No location is collected.
- Who sees it: the owner on their phones; a trainer only through `shared_gyms`, behind the client
  flag and membership checks in SQL. Gyms never enter a space, a program export or a CSV.
- Threats: new values are bounded (enum equipment, ≤60 rack numbers, `platesCheck`, 40-char name)
  and checked by `isValidAccountRecord` on every pull, restore and trainer read; the shares
  function validates `p_what` against a fixed list; no new table, so row-level security is the
  existing `account_records` owner policy plus the `security definer` read for trainers.

## open questions
1. **Default for "share my gyms"**: off until ticked (as check-ins), or on (it's low-sensitivity and
   the trainer is the main beneficiary)? **Recommend off**, offered once with a "share with
   {trainer}?" line the first time a client saves a gym, so it's one tap and still a choice.
2. **Machines are one item.** The catalog's `machine` covers leg press, lat pulldown, pec deck,
   smith. Finer names would need a catalog-wide re-tag (~60 imported entries, the server's library
   equipment list, and the shared library). **Recommend coarse for now**; revisit after seeing
   whether "no machines at home vs full gym" is enough in practice.
3. **Learn from swaps**: after a quick swap at a gym, remember "no leg press at work" so it's
   flagged next time? It fixes the coarse-machine problem without a vocabulary change, but adds a
   list to maintain and an undo path. **Recommend a later phase**, as `Gym.unavailable?: string[]`
   (history keys) with a one-tap "not here" toggle in the swap sheet; never automatic.
4. **Gym on finished workouts**: store `Workout.gymName` so history says "at home"? It would put
   account data into a space record the trainer always sees, bypassing the share. **Recommend no**
   in this phase.
5. **Check at assign time**: when a trainer assigns a program (phase 23's assign-to-many), report
   "3 exercises need things Alex's home lacks"? Useful, but only for clients who share. **Recommend
   later**, reusing `missingAt` and the per-client result list.
6. **Should a full gym be the default** for someone who adds only "home"? i.e. "no gym" means
   "anything" (current proposal) and a second, full gym is optional. **Recommend yes**: "no gym"
   = no flags keeps the default path identical to today.
7. **Non-goals check**: none of this conflicts with the plan's non-goals (social, videos, calorie
   tracking, native, wearables). It brushes against the "AI or adaptive workout generation"
   future item; the scope above keeps to flags and suggestions, never rewriting the program.

## glossary (proposed terms, for GLOSSARY.md when this is scheduled)
**Gym**:
A place someone trains and the equipment it has: which items, the dumbbell and kettlebell weights
on its rack, and optionally its own bar and plates. An account record: it follows the person
across spaces, and a trainer sees it only if the client shares it.
_Avoid_: location, equipment profile (fine in prose), venue

**Gym in use**:
The gym picked for today (`gymId` in account settings): what flags, swap suggestions, the rack line
and plates go by. None picked: everything as if there were no gyms.
_Avoid_: current gym, active gym (a program is active)

**Needs** (of an exercise):
What an exercise takes, read from the library (or guessed from its name): any one of its
implements, and a bench if listed. Unknown needs are never flagged.
_Avoid_: requirements, equipment (on its own; that's the catalog field)

**Rack**:
The dumbbell or kettlebell weights a gym has, per unit. A weight not on it shows the nearest ones.
_Avoid_: inventory, set

## files to touch
- `src/domain/types.ts`: `Gym`, `AccountSettings.gymId`.
- `src/domain/gyms.ts` (+ test): vocabulary, needs, doable/missing, racks, plates layering, text.
- `src/domain/checks.ts` (+ test): `rackCheck`, `LIMITS.gymName`.
- `src/domain/kinds.ts`: `gyms` account kind; `gymId` on settings.
- `src/domain/library.ts` (+ test): `similarTo(…, gym?)`.
- `src/domain/perSide.ts`: export the one-implement test.
- `src/db/db.ts`: version 10 with `gyms`.
- `src/db/account.ts` (+ test): gyms CRUD, `gymId`, `Settings.gymId`; `src/ui/hooks.ts`:
  `useGyms()`, `useGymInUse()`.
- `src/sync/trainerView.ts` (+ test): `sharedGyms`; `src/sync/supabase.ts` and `src/sync/runner.ts`:
  `setGymShare` beside `setCheckInShare` (`supabase.ts:254`, `runner.ts:278`).
- `src/ui/gyms.tsx` (new): gym sheet, gym chip and picker.
- `src/ui/components/AccountSettingsCard.tsx`, `PlatesSetting.tsx` (bind to a gym or the account).
- `src/ui/components/Plates.tsx`: `usePlateSet` via `gymPlates`; new `RackLine`.
- `src/ui/components/LibraryPicker.tsx`: `gym`, `preferDoable`.
- `src/ui/swap.tsx`: filtered suggestions, snapped start weight.
- `src/ui/screens/Today.tsx`, `Logger.tsx`, `ExerciseDetail.tsx`, `DayEditor.tsx`,
  `ProgramEditor.tsx`: chip, flags, swap button, rack stepper, trainer card and marks.
- `supabase/schema.sql`, `src/sync/schema.test.ts`: kind lists, `body_shares.gyms`, share functions.
- `src/legal/privacy.html`; `e2e/gyms.spec.ts`, `e2e/gym-plates.spec.ts`, `e2e/gym-share.spec.ts`.

## suggested slices
1. **gyms and the chip**: kind, checks, Dexie v10, SQL kind lists, account-tab sheet (equipment
   only), `gymId` and the chip, privacy line. No behaviour yet beyond picking.
2. **flags and swap**: `needsOf`/`doableAt`/`missingAt`, today and logger flags, promoted "swap for
   today", `similarTo(…, gym)`, picker marks; `gyms.spec.ts` (flag and swap parts).
3. **racks and plates**: rack fields and UI, rack line and stepper, snapped quick-swap start
   weight, per-gym plates; rest of `gyms.spec.ts`, `gym-plates.spec.ts`.
4. **sharing with a trainer**: `body_shares.gyms`, share functions, `sharedGyms`, editor card and
   day-editor marks, PGlite tests, `gym-share.spec.ts`, GLOSSARY terms.
