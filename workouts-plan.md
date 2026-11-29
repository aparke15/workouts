# workout guy: spec

## goal
a mobile-first workout tracker for one main user (my gf) on an iphone.
she runs a multi-week program, logs sets fast at the gym, and can tweak the
program mid-cycle without breaking anything. i write programs and templates,
usually on desktop.

## platform [decision]
- installable PWA (add to home screen from safari). no app store.
- stack: vite + react + typescript + tailwind. keep deps minimal.
- data: local-first (IndexedDB via dexie), with optional sync to supabase
  (auth by magic link) so she and i see the same program. build local-only
  first, then add sync in phase 2.
- must work offline at the gym. sync when back online.

## domain model
- Program: id, name, weeks (int), days[], notes, isTemplate
- Day: id, programId, name (e.g. "strength a"), order, type: strength|cardio
- Exercise: id, dayId, name, order, metric: weight_reps | time | reps_only,
  repRange (e.g. "8-12" or "30s-45s"), defaultSets, progression
- Progression: type: none | fixed_increment | double_progression,
  increment (number), unit (lb|kg)
- SetPlan: id, exerciseId, week, setNumber, goalWeight?, goalReps?, goalTime?
  (generated from defaults + progression, individually overridable)
- SetLog: id, setPlanId, date, actualWeight?, actualReps?, actualTime?,
  done (bool), note?
- every entity gets createdAt/updatedAt, soft delete via deletedAt.

## rules
- a goal is generated unless it's manually overridden. overrides persist
  and are visually marked.
- double_progression: if every set in week n hits the top of the rep range,
  week n+1 goal weight = +increment. otherwise repeat.
- editing the program never deletes logged data. removing an exercise or set
  that has logs archives it (hidden, recoverable).
- weeks after the current week regenerate when defaults change. past and
  logged weeks are frozen.

## screens
1. **today**: auto-picks the next unfinished day in the current week
   (overridable). shows the exercise list. tap an exercise to see sets.
2. **set logger**: big tap targets. prefilled with goal values, +/- steppers
   for weight/reps, a "done" button. hit goal = green, missed = amber.
   one-tap "same as goal". for timed sets, an optional timer.
3. **rest timer**: auto-starts after logging a set. configurable per
   exercise. vibrates or makes a sound when done (if ios allows).
4. **program editor**: list of days, then exercises. drag to reorder.
   - add/remove week (end of program)
   - add exercise (name, metric, sets, rep range, progression)
   - add/remove set: this exercise only, OR this exercise in all
     future weeks
   - edit a goal: this week only, OR this week + all future weeks
   - swap exercise (keeps history linked under the old name)
5. **history**: per-exercise chart (top set weight over time) + table.
6. **programs**: list, duplicate, "save as template", "new from template",
   import/export JSON.

## ux constraints
- designed for a 390px viewport. one hand, thumb zone. no hover-dependent ui.
- every destructive action can be undone (toast w/ undo, 5s).
- no modals deeper than one level. prefer bottom sheets.
- dark mode by default. high contrast (gym lighting is bad).
- logging a set should take ≤2 taps if she hits the goal.

## seed data
seed a template matching my current program: 6 weeks, days =
strength a, cardio a, strength b, cardio b, strength c.
strength a: dumbbell back squat 3x8-12 @65, overhead press 3x8-12 @145,
romanian deadlift 3x8-12, lat pulldown 3x10-15, plank 4x30-45s (time),
glute hyperextension 3x12-20. leave the other days as editable placeholders.

## phases
1. local-only PWA: model, logger, editor, templates, JSON export/import
2. supabase sync + auth, conflict rule = last-write-wins per record
3. history charts, rest timer polish, CSV export (for spreadsheet nostalgia)

## non-goals
- social features, exercise library with videos, calorie tracking,
  native apps, wearables.

## quality
- unit tests for progression + goal generation (vitest)
- one playwright test for the log-a-workout flow on a mobile viewport
- typed end to end, no `any`
- README with deploy steps (vercel or cloudflare pages)