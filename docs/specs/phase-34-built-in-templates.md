# phase 34: more built-in templates

## as built (2026-12-15)
Slices 1 to 3 are built, with these differences from the rest of this document:
- **two more programs** (11 in all): `full-body-2` (short, supersetted) and `bodyweight-3` (no
  equipment; without it the "no equipment" filter had no strength program).
- **workout templates** (new scope): 17 whole workouts to start as a one-off, in
  `src/db/workoutTemplates.ts`, picked on their own screen from the one-off sheet. A lift gets a
  goal weight from history only when it was last trained in that rep range.
- **supersets** are used: they've shipped since this was written. `supersetWithNext` on a template's
  exercise; pairs never share a main muscle (tested).
- **no `mobility` day type** (open question 3). The update toast doesn't cover old phones: the
  replicator skips a record it can't store and still moves its pull cursor on, so a phone that
  pulled a mobility day before updating would never get it. Days stay `strength`/`cardio`; in a
  mobility program the app says "mobility" (`dayTypeLabel`) and hides the day's type picker.
- upper/lower b gains 2 sets of chest fly (chest was at 7 sets a week); push/pull/legs has its
  barbell row on pull b, not the day with deadlifts before squats.
- **plyometrics** (added 2026-12-28): programs `first-jumps-2`, `jump-up-and-out-2` and
  `jump-and-lift-3`, and workouts `jump-basics`, `box-jumps`, `side-to-side`, `throw-and-push` and
  `light-hops` (14 programs and 22 workouts in all). They're strength for now. The doses are in
  `docs/plyometrics/README.md`, and `src/db/plyometricTemplates.test.ts` counts the foot contacts.
  Jumps don't progress by themselves; a throw (`toss`) keeps its ball weight.
- filters: "dumbbells" and "no equipment"; no "full gym" chip, since it would do nothing.
- start weights: history counts only when it's loaded the same way (a barbell's total never fills in
  a per-hand dumbbell weight, or the other way round), and a lift last done heavier than the rep
  range stays blank, with the reason, instead of one step lighter.
- a workout template can't be started while a workout is in progress.
- time estimates add a minute of setup per weighted lift and count both sides of per-side sets.

Sources for the structures and doses: Iversen et al. 2021 (time-efficient training: at least 4 sets
a muscle a week, 6-15 reps, supersets of different muscles), the 2026 ACSM position stand (about 10
sets a muscle a week for size, every muscle twice), Zhang et al. 2025 (supersets save time without
costing results), the r/Fitness wiki's beginner routine, NTNU's 4 × 4 intervals, Gibala's 10 × 1
minute, the WHO's 150 minutes, and ACSM's stretching guidance (about 60 seconds a muscle).

## goal
Give someone starting out (or starting over) a good program in two taps instead of an empty
editor. Today the app ships one built-in template, "strength + cardio, 5 days"
(`src/db/templates.ts`). This phase adds eight more: well-known, generic program structures
(full body, upper/lower, push/pull/legs, a beginner linear progression, a dumbbells-only home
plan, a cardio base, conditioning, and mobility), at least one of each program type, so "one
active per type" can be filled from templates alone. It also gives the template picker on the new
program screen what it needs once there are nine-plus templates: grouping by type, filters,
short descriptions, a look inside before picking, and a quick way to enter start weights so
progression works from week 1.

Templates stay code, not data (`templates.ts:5`): nothing is written until someone picks one,
so new accounts start empty and two phones never seed duplicates into a shared space.

## scope
in:
- eight new entries in `BUILTIN_TEMPLATES`, each written out in full below (days, exercises,
  sets, rep ranges, progression, rest), every exercise a catalog name logged the catalog's way.
- `BuiltinTemplate` gains `level`, `equipment`, `summary` and an optional `about`; the existing
  template gets them too. Days per week and minutes per session are derived, not written.
- exercise entries can carry `perSide` and `notes` (already in `ExerciseInput`, `repo.ts:482`)
  and the `interval` metric with a `timer` (already supported by `addExercise`).
- the template picker in `NewProgram.tsx`: grouped by type, a filter row (days per week, level,
  equipment), richer cards, and a "what's in it" bottom sheet.
- a **start weights** step after picking a weighted template: one field per lift (shared by every
  day that has it), prefilled from history with `recommendStartWeight` (`src/domain/recommend.ts`),
  all optional.
- saved templates (space records) listed in the same picker, in their own "your templates" group,
  filtered the same way where their data allows it.
- tests: every template builds a valid program with set plans for every week through
  `generatePlans`; catalog names and metrics; equipment honesty; timers valid; progression
  actually moves once start weights are in.

out (non-goals):
- percentage-of-max programs (a 5/3/1-style wave): the model has no percentage progression
  (`ProgressionType` is `'none' | 'fixed_increment' | 'double_progression'`, `types.ts:22`). See
  "percentage-based templates" below and open question 1.
- deload weeks in templates: phase 21 (`deloadWeeks`) isn't built. When it lands, templates gain an
  optional `deloadWeeks` (proposed values listed per template), nothing else.
- AMRAP / top sets ("as many reps as possible on the last set"): phase 25 (set types).
- supersets in templates (`ExerciseInput` has no `supersetId`; `addExercise` can't make one).
- time progression for cardio (only `weight_reps` progresses, `goals.ts:270`): cardio templates
  use fixed time goals. Open question 4.
- copying any named commercial program verbatim, or using its name. Every template below is a
  generic structure described in plain words.
- a template marketplace, sharing templates between trainers, or templates fetched from a server.
- a "recommended for you" quiz. The filters are the recommendation.

## user stories
- as a new lifter, I tap "+ new program" → "from a template", see "beginner linear, 3 days", tap
  it, enter rough start weights for five lifts (or skip), and I'm in the editor with a program
  that adds weight every week I hit my reps.
- as someone training at home with dumbbells, I filter by "dumbbells" and only see what I can do.
- as a lifter who can train 4 days, I tap "4 days" and get upper/lower.
- as someone who already has a strength program, I pick "cardio base, 3 days" and make it my
  active cardio program; my strength program stays active (one active per type).
- as someone who wants to move better, I pick "mobility, 3 days" and get timed holds, each side
  marked "/ side".
- as a lifter switching from another program in the app, the start weights step already shows the
  weight my squat history suggests, with the reason ("hit 8 on every set at 185, so add 10").
- as a trainer, my own saved templates show above the built-in ones in my space, and I can filter
  both by days per week.
- as a trainer setting up a client, I can start a client's program from a built-in template the
  same way (nothing about built-ins is space-specific).

## the templates
Notation: `sets × range`, progression `dp +N` = `double_progression` with increment N lb (kg
accounts get `kgIncrement(N)`: 10 → 5, 5 → 2.5, `templates.ts:107`), `none` = no progression,
rest in seconds. "/ side" = `perSide: { amount: true }` set explicitly where `guessPerSide`
(`src/domain/perSide.ts`) would not guess it; where the guess is right, nothing is set. Start
weights are blank in every template (personal; the test at `templates.test.ts:18` enforces it).

All names below were checked with `findInLibrary(name, BUILT_IN)` and match the catalog's metric.
Most are hand-written entries (`library.ts:85`); the mobility holds and a few dumbbell lifts come
from `src/data/exercises/exercises.json` ("dumbbell floor press", "bent-over dumbbell row",
"single-arm dumbbell row", "dumbbell hip thrust", "single leg romanian deadlift", "arnold press",
"seated calf raise", "reverse lunge" and every stretch).

Why double progression everywhere: it's the one progression that only adds weight when the work
was done (`weekEarnedBump`, `goals.ts:183`), so a template can't run someone into a wall. A
single-number range ("5") makes it a straight linear progression: every set hits 5 → add; any
miss → repeat (`parseRepRange("5")` = `{min: 5, max: 5}`).

### 1. `full-body-3` · full body, 3 days
strength · 8 weeks · beginner · barbell, dumbbell, cable, machine, bench, pull-up bar
summary: "three full-body days a week: squat, hinge, push and pull every session. the usual
first program."
about: "rest a day between sessions (mon/wed/fri works). add weight when every set reaches the
top of its range; the app does this for you once start weights are in."

| day | exercise | sets × range | progression | rest |
|---|---|---|---|---|
| full body a | back squat | 3 × 6-10 | dp +10 | 150 |
| | bench press | 3 × 6-10 | dp +5 | 120 |
| | barbell row | 3 × 8-12 | dp +5 | 120 |
| | leg curl | 2 × 10-15 | dp +5 | 90 |
| | lateral raise | 2 × 12-20 | dp +5 | 60 |
| | plank | 3 × 30s-60s | none | 60 |
| full body b | deadlift | 3 × 5-8 | dp +10 | 180 |
| | overhead press | 3 × 6-10 | dp +5 | 120 |
| | lat pulldown | 3 × 8-12 | dp +5 | 90 |
| | walking lunge | 2 × 10-12 | dp +5 | 90 |
| | face pull | 2 × 12-20 | dp +5 | 60 |
| | hanging leg raise | 3 × 8-15 | none | 60 |
| full body c | leg press | 3 × 10-15 | dp +10 | 120 |
| | incline dumbbell press | 3 × 8-12 | dp +5 | 90 |
| | seated cable row | 3 × 8-12 | dp +5 | 90 |
| | hip thrust | 3 × 8-12 | dp +10 | 90 |
| | bicep curl | 2 × 10-15 | dp +5 | 60 |
| | tricep pushdown | 2 × 10-15 | dp +5 | 60 |

later (phase 21): no deload week; 8 weeks is short enough for a beginner.

### 2. `beginner-linear-3` · beginner linear, 3 days
strength · 12 weeks · beginner · barbell, bench, pull-up bar
summary: "a few big barbell lifts, three days a week, adding weight every week you get all
your reps."
about: "every set is 5 reps. hit all of them and next week's goal goes up (10 lb on squat and
deadlift, 5 lb on the rest); miss one and you repeat the weight. squat is every day: use the
same start weight on all three, and they rise together. when you start repeating weights two or
three weeks running, it's time for a full body or upper/lower program."

| day | exercise | sets × range | progression | rest |
|---|---|---|---|---|
| day 1 | back squat | 3 × 5 | dp +10 | 180 |
| | bench press | 3 × 5 | dp +5 | 180 |
| | barbell row | 3 × 5 | dp +5 | 120 |
| | plank | 3 × 30s-60s | none | 60 |
| day 2 | back squat | 3 × 5 | dp +10 | 180 |
| | overhead press | 3 × 5 | dp +5 | 180 |
| | deadlift | 1 × 5 | dp +10 | 180 |
| | chin-up | 3 × 5-10 | none | 120 |
| day 3 | back squat | 3 × 5 | dp +10 | 180 |
| | bench press | 3 × 5 | dp +5 | 180 |
| | barbell row | 3 × 5 | dp +5 | 120 |
| | glute hyperextension | 2 × 10-15 | none | 60 |

Note on the model: a classic linear progression adds weight every *session*; here it's every
*week* per exercise record, because `generatePlans` steps week to week (`goals.ts:258`). The three
squat records each progress on their own chain; with the same start weight and all reps hit, they
move together. The start weights step writes one weight to all three (they share a history key).
A lift missed on day 2 only holds day 2's squat. This is the honest version of the structure the
model can express; open question 2 asks whether to go further.

### 3. `upper-lower-4` · upper/lower, 4 days
strength · 8 weeks · intermediate · barbell, dumbbell, cable, machine, bench, pull-up bar
summary: "upper body and lower body on alternate days, twice each a week: a heavier day and a
lighter, higher-rep day for each."
about: "a common next step after full body. a/b days use lower reps on the main lifts; b days
use more single-leg and dumbbell work."

| day | exercise | sets × range | progression | rest |
|---|---|---|---|---|
| upper a | bench press | 4 × 5-8 | dp +5 | 150 |
| | barbell row | 4 × 6-10 | dp +5 | 120 |
| | overhead press | 3 × 6-10 | dp +5 | 120 |
| | lat pulldown | 3 × 8-12 | dp +5 | 90 |
| | skull crusher | 2 × 10-15 | dp +5 | 60 |
| | bicep curl | 2 × 10-15 | dp +5 | 60 |
| lower a | back squat | 4 × 5-8 | dp +10 | 180 |
| | romanian deadlift | 3 × 8-10 | dp +10 | 120 |
| | leg press | 3 × 10-15 | dp +10 | 120 |
| | leg curl | 3 × 10-15 | dp +5 | 90 |
| | calf raise | 3 × 10-15 | dp +10 | 60 |
| | plank | 3 × 30s-60s | none | 60 |
| upper b | incline dumbbell press | 3 × 8-12 | dp +5 | 90 |
| | seated cable row | 3 × 8-12 | dp +5 | 90 |
| | dumbbell shoulder press | 3 × 8-12 | dp +5 | 90 |
| | pull-up | 3 × 5-10 | none | 120 |
| | lateral raise | 3 × 12-20 | dp +5 | 60 |
| | face pull | 3 × 12-20 | dp +5 | 60 |
| lower b | deadlift | 3 × 4-6 | dp +10 | 180 |
| | bulgarian split squat | 3 × 8-12 | dp +5 | 90 |
| | hip thrust | 3 × 8-12 | dp +10 | 90 |
| | leg extension | 3 × 10-15 | dp +5 | 60 |
| | seated calf raise | 3 × 12-20 | dp +5 | 60 |
| | hanging leg raise | 3 × 8-15 | none | 60 |

later (phase 21): `deloadWeeks: [8]`, or `[4, 8]` once cycles are added.

### 4. `push-pull-legs-6` · push/pull/legs, 6 days
strength · 8 weeks · advanced · barbell, dumbbell, cable, machine, bench, pull-up bar
summary: "pushing, pulling and legs, each twice a week. a lot of training: for people who can
lift six days and recover from it."
about: "run it in order, then start again; take a day off after the six (or after any three
when life gets in the way). the 'a' days are heavier, the 'b' days have more reps. two days off
in a row? the next day is still the next one on the list."

| day | exercise | sets × range | progression | rest |
|---|---|---|---|---|
| push a | bench press | 4 × 5-8 | dp +5 | 150 |
| | overhead press | 3 × 6-10 | dp +5 | 120 |
| | incline dumbbell press | 3 × 8-12 | dp +5 | 90 |
| | lateral raise | 3 × 12-20 | dp +5 | 60 |
| | tricep pushdown | 3 × 10-15 | dp +5 | 60 |
| pull a | deadlift | 3 × 4-6 | dp +10 | 180 |
| | pull-up | 3 × 5-10 | none | 120 |
| | barbell row | 3 × 6-10 | dp +5 | 120 |
| | face pull | 3 × 12-20 | dp +5 | 60 |
| | hammer curl | 3 × 10-15 | dp +5 | 60 |
| legs a | back squat | 4 × 5-8 | dp +10 | 180 |
| | romanian deadlift | 3 × 8-10 | dp +10 | 120 |
| | leg press | 3 × 10-15 | dp +10 | 120 |
| | leg curl | 3 × 10-15 | dp +5 | 90 |
| | calf raise | 4 × 10-15 | dp +10 | 60 |
| push b | dumbbell shoulder press | 4 × 8-12 | dp +5 | 90 |
| | dumbbell bench press | 3 × 8-12 | dp +5 | 90 |
| | chest fly | 3 × 12-15 | dp +5 | 60 |
| | lateral raise | 3 × 12-20 | dp +5 | 60 |
| | overhead tricep extension | 3 × 10-15 | dp +5 | 60 |
| | dip | 2 × 6-12 | none | 90 |
| pull b | lat pulldown | 4 × 8-12 | dp +5 | 90 |
| | seated cable row | 3 × 8-12 | dp +5 | 90 |
| | dumbbell row | 3 × 8-12 | dp +5 | 90 |
| | rear delt fly | 3 × 12-20 | dp +5 | 60 |
| | bicep curl | 3 × 10-15 | dp +5 | 60 |
| legs b | front squat | 3 × 6-10 | dp +10 | 150 |
| | hip thrust | 3 × 8-12 | dp +10 | 90 |
| | bulgarian split squat | 3 × 8-12 | dp +5 | 90 |
| | leg extension | 3 × 10-15 | dp +5 | 60 |
| | seated calf raise | 3 × 12-20 | dp +5 | 60 |
| | hanging leg raise | 3 × 8-15 | none | 60 |

Lateral raise appears on two days: two exercise records, one history (`historyKey`,
`library.ts:191`), so progress and records see one lift. Same for bench/OHP across templates.

later (phase 21): `deloadWeeks: [8]`.

### 5. `dumbbell-full-body-3` · dumbbells at home, 3 days
strength · 8 weeks · beginner · dumbbell, bodyweight
summary: "full body three days a week with a pair of dumbbells and the floor. no bench, rack
or machines."
about: "adjustable dumbbells are ideal. when the top of a range gets easy and you can't go
heavier, slow the lowering down to 3 seconds before adding reps."

| day | exercise | sets × range | progression | rest | notes |
|---|---|---|---|---|---|
| home a | goblet squat | 3 × 8-12 | dp +5 | 90 | |
| | dumbbell floor press | 3 × 8-12 | dp +5 | 90 | |
| | bent-over dumbbell row | 3 × 8-12 | dp +5 | 90 | |
| | romanian deadlift | 3 × 10-12 | dp +5 | 90 | `perSide: { weight: true }`, note "with two dumbbells." |
| | dumbbell shoulder press | 2 × 8-12 | dp +5 | 90 | |
| | dead bug | 3 × 8-12 | none | 45 | |
| home b | reverse lunge | 3 × 8-12 | dp +5 | 90 | |
| | push-up | 3 × 8-15 | none | 60 | |
| | single-arm dumbbell row | 3 × 8-12 | dp +5 | 90 | |
| | dumbbell hip thrust | 3 × 10-15 | dp +5 | 90 | note "shoulders on a couch or step." |
| | lateral raise | 3 × 12-20 | dp +5 | 60 | |
| | side plank | 2 × 20s-45s | none | 45 | |
| home c | dumbbell back squat | 3 × 8-12 | dp +5 | 90 | |
| | arnold press | 3 × 8-12 | dp +5 | 90 | |
| | single leg romanian deadlift | 3 × 8-12 | dp +5 | 90 | |
| | rear delt fly | 2 × 12-20 | dp +5 | 60 | |
| | hammer curl | 2 × 10-15 | dp +5 | 60 | |
| | hollow body hold | 3 × 20s-40s | none | 45 | |

Romanian deadlift's catalog entry lists barbell first, so `guessPerSide` says the weight is the
total; with dumbbells it's per hand, hence the explicit `perSide`. Every other per-side mark here
is guessed correctly (checked).

### 6. `cardio-base-3` · cardio base, 3 days
cardio · 8 weeks · beginner · any (walk, run, bike, rower…)
summary: "an easy day, an interval day and a longer day, any kind of cardio you like."
about: "easy means you can talk in full sentences. the goal is the top of each range; it's fine
to finish under it in the first weeks and work up. on interval days, 'hard' is hard but
repeatable: you should finish all six."

| day (type cardio) | exercise | metric | sets × range | rest |
|---|---|---|---|---|
| easy | cardio of your choice | time | 1 × 20m-30m | 0 |
| intervals | intervals | interval | 1 set, timer below | 0 |
| long | cardio of your choice | time | 1 × 30m-45m | 0 |

intervals timer (`IntervalTimer`, `src/domain/intervals.ts:20`): blocks
`[{kind:'work', time:300, label:'warm up'}, {kind:'tabata', work:120, rest:120, rounds:6,
label:'hard / easy'}, {kind:'work', time:300, label:'cool down'}]`, `repeat: 1`,
`restBetween: 0`: 34 minutes, `isValidTimer` true (checked). All progression `none`.

### 7. `conditioning-3` · conditioning, 3 days
cardio · 6 weeks · intermediate · bodyweight, kettlebell, cardio machine
summary: "short, hard sessions: a tabata, an every-minute workout and a steady row."
about: "on the every-minute day, do the reps at the top of each minute and rest the remainder.
no kettlebell? goblet-hold a dumbbell or do jump squats."

| day (type cardio) | exercise | metric | sets / timer | rest | notes |
|---|---|---|---|---|---|
| tabata | tabata: squats, climbers, burpees | interval | 1 set | 0 | |
| every minute | every minute, 16 | interval | 1 set | 0 | "odd minutes: 12 kettlebell swings. even minutes: 8-10 push-ups." |
| steady | rowing machine | time | 1 × 20m-30m | 0 | |

timers: tabata = `[tabata 20/10×8 'jump squats', rest 60, tabata 20/10×8 'mountain
climbers', rest 60, tabata 20/10×8 'burpees']` (13:50); every minute = `[emom every 60 × 16
rounds 'swings / push-ups']` (16:00). Both valid (checked).

### 8. `mobility-3` · mobility, 3 days
mobility · 4 weeks · all levels · bodyweight
summary: "three short routines of stretches and holds: hips and legs, spine and shoulders, and
a full-body flow. about 15 minutes each."
about: "breathe slowly and ease in; a stretch should never be sharp. holds marked / side are
done on each side. when the four weeks are up, add a cycle in the editor and keep going."

All `time`, all `none`, rest 15 between holds. "/ side" = explicit `perSide: { amount: true }`
(the guess doesn't catch stretches, except "downward dog to low lunge", which it does).

| day | exercise | sets × range | per side |
|---|---|---|---|
| hips and legs | 90/90 hold | 2 × 30s-60s | / side |
| | pigeon stretch | 2 × 30s-60s | / side |
| | kneeling hip flexor stretch | 2 × 30s-60s | / side |
| | frog stretch | 2 × 45s-60s | |
| | deep squat hold | 2 × 30s-60s | |
| | standing calf stretch | 2 × 30s-45s | / side |
| spine and shoulders | cat-cow | 2 × 45s-60s | |
| | thread the needle | 2 × 30s-45s | / side |
| | thoracic bridge | 2 × 20s-30s | / side |
| | doorway chest stretch | 2 × 30s-45s | |
| | child's pose | 2 × 45s-60s | |
| | cross-body shoulder stretch | 2 × 30s-45s | / side |
| full body flow | world's greatest stretch | 2 × 45s-60s | / side |
| | downward dog to low lunge | 2 × 45s-60s | (guessed) |
| | cobra stretch | 2 × 30s-45s | |
| | lizard stretch | 2 × 30s-45s | / side |
| | wall hamstring stretch | 2 × 45s-60s | / side |
| | butterfly stretch | 2 × 45s-60s | |

Day type: `DayType` is only `'strength' | 'cardio'` (`types.ts:16`), and the day type is a label
(`ProgramEditor.tsx:117`, `Today.tsx:238`, `programs.tsx:110`). A mobility day labelled
"strength" reads wrong. Open question 3: add `'mobility'` to `DayType`, or ship these days as
`'strength'`.

### 0. `strength-cardio-5` (existing) · strength + cardio, 5 days
Unchanged content. Gains: level beginner; equipment barbell, dumbbell, cable, machine, bench,
pull-up bar, bodyweight; summary from today's `description`.

### coverage
| type | templates | days/week |
|---|---|---|
| strength | full body · beginner linear · upper/lower · push/pull/legs · dumbbells at home · strength + cardio | 3 · 3 · 4 · 6 · 3 · 5 |
| cardio | cardio base · conditioning | 3 · 3 |
| mobility | mobility | 3 |

A beginner can run "beginner linear" + "cardio base" + "mobility" at once: one active per type.

### percentage-based templates (not in this phase)
A 5/3/1-style structure (training max, a three-week wave of percentages, a top set for reps,
then a raise of the training max) needs what the model doesn't have:
1. a per-exercise **training max** (or an e1RM from phase 26),
2. a progression type that sets each week's goal weight as a **percentage of it**, per set
   (65/75/85, 70/80/90, 75/85/95) and per week of a cycle, rounded to loadable plates
   (`domain/plates.ts`),
3. a raise of the max **per cycle**, not per week,
4. an AMRAP top set (phase 25).
Faking it today with week-by-week overrides would freeze into `SetPlan.override` and break when
the lifter edits a start weight. Recommendation: spec a `percent_of_max` progression as its own
phase after 25 and 26 land, and add the template then. Open question 1.

## ux
All at 390px, thumb zone, no hover, ≥44px targets, theme tokens only (`text-dim`,
`border-line`, `border-hit`, `bg-panel`) so the themes and high contrast keep working.

**new program** (`src/ui/screens/NewProgram.tsx`, mode "from a template")
- Above the list, a horizontal filter row like `TagFilter` (`programs.tsx:137`: `h-11`
  `rounded-full` chips, `role="radiogroup"`, scrolls sideways at 390px). Three groups, each
  single-select with tap-again-to-clear:
  - days: `3` `4` `5` `6` (only counts that occur in the shown list),
  - level: `beginner` `intermediate` `advanced`,
  - equipment: `full gym` · `dumbbells` · `bodyweight` (a template fits "dumbbells" when its
    equipment ⊆ {dumbbell, bodyweight}; "bodyweight" when ⊆ {bodyweight}; "full gym" shows all).
  Selected chips use the `TagFilter` style (`border-ink bg-ink`). Filters are screen state, not
  saved. A "no templates match · clear filters" line when the result is empty.
- Below, sections with the existing caption style (`text-sm font-semibold uppercase
  tracking-wide text-dim`): **your templates** (saved, if any), then **strength**, **cardio**,
  **mobility**. A section with no matches is hidden.
- No separate type filter: the sections are the grouping, and three types fit one scroll.
- Card (today's `card`, `NewProgram.tsx:51`), three lines:
  - name (bold),
  - meta: "3 days/week · 8 weeks · beginner · ~55 min",
  - summary (`text-sm text-dim`, clamped to two lines).
  Plus a trailing "what's in it" ghost button (44×44, `aria-label="what's in full body, 3 days"`).
  Tapping the card picks it as today (`aria-pressed`, `border-hit`) and fills the name field if
  empty. Still one tap to pick, one to continue.
- **what's in it** (`BottomSheet`, one level): the summary and `about`, the equipment, then each
  day as a header with its exercises: "back squat · 3 × 6-10 · double progression, +10 lb · rest
  2:30" (`fmtProgression`, `format.ts:42`; the unit shown is the account's, increments through
  `kgIncrement`). Interval exercises show their timer the way `Timers.tsx` lists one. A "use
  this template" button at the bottom picks it and closes the sheet.
- Saved templates in "your templates": meta from the record ("4 days · 6 weeks", days counted
  from its live days), no level/summary; they're filtered by days only (no level or equipment
  data on a program). With a level or equipment filter on, the section shows a one-line "your
  templates aren't filtered by level or equipment". Their tags are not shown here.
- "next" button label: weighted built-in picked → "next: start weights"; otherwise "next: edit
  program" as today.

**start weights** (new screen `StartWeights`, route `{ name: 'startWeights', templateId }`,
between picking and the editor; built-in templates only)
- Modeled on `NextProgram.tsx` (which already does start weights for a copy): header "start
  weights", one row per distinct `historyKey` among the template's `weight_reps` exercises, in
  first-appearance order: name, the days it's on ("day 1 · day 2 · day 3"), a `NumberInput`
  (`placeholder="blank"`) with the account unit, and "/ side" where per side.
- Prefill: from the space's history for that key, `recommendStartWeight(sets, range, increment)`
  (the same rule `NextProgram` uses), with its `reason` under the field in `text-dim`. No
  history → empty, caption "no history · blank is fine; set it after your first workout".
- A line at the top: "goals go up from here. leave any blank and it'll use what you lift."
- Buttons: "skip" (all blank) and "next: edit program" (primary). Both create the draft with
  `createFromTemplate(tpl, name, { draft: true, unit, startWeights })` and go to the editor.
- Weights are not validated against anything but `NumberInput`'s range; 0 counts as blank.

**program editor / today / logger**: unchanged. Mobility days read "mobility · 6 exercises" if
open question 3 lands that way.

**trainers**
- In a client's space, `NewProgram` is the trainer's (clients see "your trainer builds your
  programs", `NewProgram.tsx:30`), and the built-in templates are offered there as anywhere.
  The start weights step reads the *client's* history (the shown space). "your templates" lists
  the shown space's saved templates (`listSavedTemplates`, `repo.ts:283`), as today; the trainer's
  own library reaches clients by assigning (`assign.ts`), not through this picker.
- Saving a program made from a built-in as a template (programs sheet, `programs.tsx:292`) works
  as for any program: it becomes a space record with no link back to the built-in.

## data model
No new record kind, no field on any stored record, no Dexie version bump, no migration, no
sync change. Built-in templates are code; what they create is ordinary programs, days, exercises
and set plans, exactly as today.

`src/db/templates.ts`
```ts
export type Level = 'beginner' | 'intermediate' | 'advanced';

/** What a template's exercise may carry: ExerciseInput as addExercise takes it (perSide, notes, timer included). */
export type TemplateExercise = ExerciseInput;

export interface BuiltinTemplate {
  id: string;                    // stable, kebab-case; e2e and analytics-free deep links use it
  name: string;
  /** One or two sentences for the card. Replaces `description`. */
  summary: string;
  /** A short paragraph for "what's in it": how to run it. */
  about?: string;
  weeks: number;
  programType?: ProgramType;     // strength if missing (unchanged)
  level: Level;
  /** Everything it needs. Each weighted exercise's catalog equipment must overlap it. */
  equipment: Equipment[];        // from domain/library.ts EQUIPMENT
  days: { name: string; type: DayType; exercises?: TemplateExercise[]; notes?: string }[];
}
```
`description` is renamed `summary` (one caller, `NewProgram.tsx:101`, plus tests). The
existing "cardio of your choice" stays the one name exempt from the catalog test.

derived (pure, `src/domain/templateInfo.ts`, new):
- `daysPerWeek(tpl) = tpl.days.length` (a template's days are one week).
- `estimateMinutes(day)`: Σ per exercise of `sets × (work + rest)`, work = 40s for a
  `weight_reps`/`reps_only` set, the range's top for `time` (× 2 when per side), `timerSeconds`
  for `interval`; minus the last rest; rounded to 5. The card shows the rounded mean across
  days ("~55 min"); a spread over 15 min shows a range ("~40-60 min").
- `fitsEquipment(tpl, filter)`, `matches(tpl, filters)`.
- `liftsOf(tpl)`: the distinct `historyKey`s of weighted exercises, with their day names, for
  the start weights screen.

`createFromTemplate(tpl, name, opts)` (`templates.ts:113`) gains `startWeights?: Record<string,
number>` keyed by `historyKey(name, metric)`. Each weighted exercise whose key is in the map gets
that `startWeight` (already in the account unit, so no conversion). It's passed into
`addExercise`, so `regenerate` runs with it and week 1 has weight goals.

Why this step matters: with a blank start weight, `generatePlans` starts the chain at
`{ weight: undefined }` (`goals.ts:237`) and the bump only applies to a defined weight
(`goals.ts:279`), so **no week ever gets a weight goal**; the logger falls back to the last weight
lifted (`goalValues`, `goals.ts:47`). Double progression on a blank start weight therefore never
shows a heavier goal. The comment at `templates.ts:13` ("picks up from the first logged sets") is
not what the code does; this phase fixes the comment and gives people the step. Whether the
generator should also seed from the first logged week is open question 5.

## schema / sync
- `supabase/schema.sql`: nothing, unless open question 3 adds `DayType 'mobility'`. Then only
  `src/domain/kinds.ts` (`days`: `oneOf(d.type, ['strength', 'cardio', 'mobility'])`) changes
  on the phone; the server doesn't check record shapes. Mixed app versions: an old app's
  `isValidRecord` rejects a mobility day (the replicator skips it), so an old phone in the same
  space wouldn't see those days. The update toast covers it; the release note says "update every
  phone". This is the only sync-visible change in the phase.
- export/import (`src/db/io.ts`): unchanged; what a template creates is ordinary records.

## edge cases
- picking a template with the name field already filled keeps the typed name (as today).
- the same template picked twice: two independent programs (as today).
- kg accounts: increments through `kgIncrement` (10 → 5, 5 → 2.5); start weights typed in kg.
- a filter combination with nothing in it: the empty line, filters stay.
- starting a cardio template while a cardio program is active: the editor's existing "make it my
  active cardio program" checkbox and the "moves to inactive" warning
  (`programState.ts:226`) handle it; nothing new.
- start weights: a lift in history under an alias ("squat") shows under the catalog name ("back
  squat") because rows are by `historyKey`. Per-side lifts' history is per hand already.
- start weights for a key on several days (squat ×3 in beginner linear): one field, written to
  every record. Edited later per exercise in the editor as today.
- reps-only and timed exercises (pull-up, plank): no start weight row; their goal is the top of
  the range (`goalsFor`, `goals.ts:192`) and they don't progress.
- leaving the start weights screen with back: nothing created (the draft is made on "next" or
  "skip"), so no orphan drafts.
- a template's catalog name later renamed or removed from the catalog: the template test fails
  before release (below), so this can't ship broken.
- trainer in a client's space with no history for the client: all blank, captions say so.
- very long program names from templates: template names are ≤ 40 chars, well under `LIMITS.name` (200).

## files to touch
- `src/db/templates.ts`: new fields, eight templates, `startWeights` in `createFromTemplate`,
  fix the comment at line 13.
- `src/domain/templateInfo.ts` (+ test): `daysPerWeek`, `estimateMinutes`, `fitsEquipment`,
  `matches`, `liftsOf`.
- `src/ui/screens/NewProgram.tsx`: filter row, sections, cards, "what's in it" sheet, next label.
- `src/ui/screens/StartWeights.tsx` (new) and `src/ui/router.ts`: the start weights route.
- `src/db/testFixtures.ts`: `TEST_TEMPLATE` gets `level`, `equipment`, `summary`.
- `src/db/templates.test.ts`, `src/domain/library.test.ts`: the checks below.
- if open question 3 goes "add": `src/domain/types.ts` (`DayType`), `src/domain/kinds.ts`,
  `src/ui/screens/DayEditor.tsx` and `ProgramEditor.tsx` (the day type `Segmented` gets a third
  option, only in mobility programs).
- `e2e/new-program.spec.ts` (extend), `e2e/templates.spec.ts` (new).
- `workouts-plan.md` "templates" section: list the templates (by the owner; not in this spec's
  slice).

## tests
unit (vitest), extending `src/db/templates.test.ts` (already loops over `BUILTIN_TEMPLATES`, so
each new template gets these for free):
- builds a valid program: every day non-empty; names in order; for every exercise and every week
  `1..weeks`, `plans.filter(week).length === defaultSets` (today's check, `templates.test.ts:25`);
  every program/day/exercise/plan passes `isValidRecord` (today's check).
- `programType` and day types: strength templates may mix day types; cardio templates have only
  cardio days; mobility templates only mobility (or strength, per open question 3) days.
- progression moves: create with `startWeights` for every lift at 100 lb, log week 1 with every
  set at its goal weight and the range's top reps (`logSet`), regenerate → every `dp` exercise's
  week 2 goal is 100 + increment; log a miss instead → week 2 holds at 100. For
  `beginner-linear-3`, the three squat records all get the same start weight and step together.
- kg: `createFromTemplate(tpl, n, { unit: 'kg' })` → every weighted exercise's increment is
  `kgIncrement` of the lb value and `unit: 'kg'` (extends `account.test.ts:46` to all templates).
- blank start weights: goals for weighted sets have no `goalWeight` in any week (documents
  today's behaviour; flips if open question 5 changes it).
- shape: `id`s unique and kebab-case; names unique; `summary` ≤ 160 chars; `weeks` 1..`LIMITS.weeks`;
  no `startWeight` in any template; every `restSeconds` in 0..600; every `repRange` parses
  (`parseRepRange` non-null) except interval exercises; every interval exercise has a `timer`
  with `isValidTimer` true; increments are 0 for `none`, > 0 for `dp`.
- `src/domain/library.test.ts:30` ("covers every exercise in the built-in templates, logged the
  same way"): also skip `metric === 'interval'` (timers aren't catalog entries), keep the "cardio
  of your choice" exemption; every other name resolves with the same metric.
- equipment honesty (new): for every weighted or reps-only exercise, its catalog entry's
  equipment overlaps `tpl.equipment ∪ {bodyweight}` (the dumbbell template can't sneak in a
  cable row); `fitsEquipment` for "dumbbells" is true for `dumbbell-full-body-3` and false for
  the gym ones.
- per side: for each template, `perSideOf` on each created exercise matches what the tables
  above say (catches a catalog guess changing under a template).
- `templateInfo.test.ts`: `estimateMinutes` on a hand-made day (3 × weighted + a plank + an
  interval); per-side time doubles; `matches` across combined filters; `liftsOf` dedupes by
  history key and keeps first-appearance order.

e2e (playwright, 390×844):
- `templates.spec.ts`: new program → from a template → tap "4 days" → only upper/lower
  shows; clear; tap "dumbbells" → only
  "dumbbells at home"; open "what's in it" on it → sees "goblet squat · 3 × 8-12"; "use this
  template" → "next: start weights" → type 25 for goblet squat, leave the rest blank → editor →
  create → today shows the program; the logger's goblet squat goal is 25 × 12.
- same spec: pick "mobility, 3 days" → "next: edit program" (no start weights step) → create
  as active mobility while a strength program is active → both active on today.
- `new-program.spec.ts`: keeps passing (the existing template keeps its name; the name-pick
  flow is unchanged).

## privacy & security
- Nothing new is stored: templates are code, and the programs they create are the same records
  as programs made by hand. No privacy policy change.
- The start weights screen reads the shown space's history on the phone; nothing is sent.
- Threats: none new. Template content ships in the bundle and passes `isValidRecord` in tests;
  the server sees ordinary records.
- Health framing: templates are generic structures, not advice. The "what's in it" sheet ends
  with the line the app already uses elsewhere for exercise guidance, if any; otherwise
  "stop if something hurts, and check with a professional if you're unsure." (copy: owner's call).

## glossary (proposed; for the owner to add to `GLOSSARY.md`)
- **Built-in template**: already defined under **Template**; add "each has a level, the equipment
  it needs, and a summary; the picker filters by days per week, level and equipment."
- **Start weights step**: the screen after picking a built-in template that sets each lift's
  week-1 weight (one per history key), prefilled from history. Blank is allowed.
- **Level**: beginner, intermediate or advanced; a built-in template's suggested experience.
  Not stored on programs.

## open questions
1. **Percentage-based (5/3/1-style) templates.** Not expressible today (no percentage
   progression, no training max, no AMRAP set type). **Recommend leaving them out of this phase**
   and writing a `percent_of_max` progression spec after phases 25 (set types) and 26 (1RM). A
   template built on overrides would be fragile.
2. **Per-session vs per-week linear progression.** Beginner linear adds per week per exercise
   record. True per-session LP (Monday's squat result raising Wednesday's goal) would need a chain
   across days keyed by history, a real change to `generatePlans`. **Recommend per-week** for now:
   it's what the model does well, and +10 lb/week on squat is still a fast novice pace.
3. **A `mobility` day type?** Mobility days must be `strength` or `cardio` today; both read
   wrong. **Recommend adding `'mobility'` to `DayType`** (small: types, kinds, the day `Segmented`),
   with the mixed-version caveat in "schema / sync". Fallback: ship mobility days as `strength`
   and hide the day type label in mobility programs.
4. **Time progression for cardio.** Cardio goals sit at the top of the range from week 1
   (`goalsFor`), so "easy 20m-30m" shows 30m on day one and 25m logs amber. Options: (a) accept
   it, with the about text saying so (this spec), (b) a small `time_increment` progression
   (+N seconds a week, `time` metric) as a later phase. **Recommend (a) now, (b) as a follow-up**
   if people use the cardio templates.
5. **Seeding weight goals from the first logged week.** Should `generatePlans` treat the first
   logged weight of a blank-start exercise as its start weight, so progression starts without
   the start weights step? It changes goals of existing programs with blank start weights (the
   current 5-day template's users). **Recommend no** in this phase: the start weights step fixes
   it for new programs without touching existing ones.
6. **Equipment filter source.** Hand-written `equipment` per template (this spec, guarded by the
   honesty test) or derived from the catalog? Derived is ambiguous ("bicep curl" lists dumbbell,
   barbell and cable). **Recommend hand-written + test.** When phase 33 (gym equipment profiles)
   lands, the equipment chips can default to the current gym's profile.
7. **How many templates?** Nine is enough to need filters but few enough to scroll. More
   (a 2-day minimal, a 5-day bro-split, a running plan) are easy later; each costs a table here
   and nothing else. **Recommend stopping at nine** until people ask.
8. **Safety line copy** in "what's in it" (privacy & security): owner's wording.

## suggested slices
1. **templates as data**: `BuiltinTemplate` fields, `summary` rename, the eight templates,
   test extensions (validity, catalog, equipment honesty, per side, timers, kg). Picker shows
   them in today's flat list. Ships value on its own.
2. **picker**: `templateInfo.ts`, sections, filter row, cards with meta, "what's in it" sheet,
   `templates.spec.ts` (filter part).
3. **start weights**: `startWeights` in `createFromTemplate`, `liftsOf`, `StartWeights` screen
   with `recommendStartWeight` prefill, comment fix in `templates.ts`, the rest of
   `templates.spec.ts`, progression-moves unit tests.
4. **mobility day type** (only if open question 3 says so): `DayType`, kinds, editor
   `Segmented`, release note.
