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

## templates
built-in templates live in code (`src/db/templates.ts`), not the database. no start weights
or personal notes in them. "strength + cardio, 5 days" follows the original training sheet.
more get added as program structures are collected.

## phases
### shipped
1. local-only PWA: model, logger, editor, templates, JSON export/import, xlsx import.
2. supabase sync + email-code auth; last-write-wins per record.
3. accounts: trainer/individual types, client spaces with invite codes, personal spaces.
4. workouts: start/pause/end with a timer, add sets and exercises mid-workout, calendar,
   per-program report, workout/calendar/account tabs, update toast.
5. hardening: server-side limits and role rules, CSP, CAPTCHA, leave/remove/delete account,
   Google sign-in (Google's button, redirect fallback), privacy policy.

### next
each phase ships with: schema changes that re-run cleanly, unit + e2e tests, a security
review of what changed, and a privacy policy update when it stores something new.

**6. progress** (no new data: built from what's already logged) — built, not yet released
- a progress tab: workout · progress · calendar · account.
- per-exercise history: top set and estimated 1RM over time, across programs (matched by
  name), plus a table of every session.
- personal records: heaviest weight, best estimated 1RM, most reps, longest hold, most volume.
  a PR toast while logging, against earlier days only (a first workout isn't a string of PRs).
- weekly overview: workouts, sets and time trained per week; current streak.
- CSV export of every logged set.
- charts are small hand-drawn SVG: no chart library, keeps the app light and CSP-clean.
- a trainer sees the same for each client.
- size: medium. lowest risk; the chart pieces get reused for body weight.

**7. body weight and personal tracking** (new data, owned by the person)
- today every record belongs to a space, and a phone shows one space. body weight belongs to
  the person, so it needs its own home: a per-account table (only you can read your rows),
  synced whichever space is showing.
- sharing with a trainer is opt-in per trainer, off by default.
- log weight (with a 7-day average trend), optional body fat %, optional measurements
  (waist, hips, ...). quick "log weight" from the workout tab.
- account settings: lb/kg default, and custom calendar marks (the earlier wish).
- delete account and leave/remove cover the new data; validation limits as for records.
- size: medium-large (sync gains a second, per-account channel).

**8. progress photos** (the most sensitive data in the app)
- private storage: supabase storage bucket, one folder per account, readable only by its
  owner. a trainer sees photos only if the client shares them; links expire quickly.
- on the phone, before upload: resize (~1600px) and re-encode, which strips EXIF metadata
  including GPS location. thumbnails cached for offline.
- take or pick a photo, tag a pose (front, side, back), compare two dates side by side.
- delete a photo; deleting the account deletes the files too (storage files can't be removed
  from SQL alone: needs a small edge function, or the app deletes them first).
- budget: the free plan has 1 GB of storage, about 4,000 photos at ~250 KB across all
  users, so cap photos per account (e.g. 200).
- size: large.

**9. exercise library** — built, not yet released: built-in catalog (~740 exercises, 64 hand-written with aliases),
searchable picker, shared library with admin review, swap suggestions, history matching by alias, weekly sets per muscle.
not done: a short how-to per exercise.
- a catalog in code, like templates: name, aliases, primary and secondary muscles,
  equipment, default metric, a short how-to. start with the exercises the templates use;
  consider a public-domain dataset later (check its license first). no videos.
- searchable picker when adding or swapping an exercise; free text still allowed.
- existing exercises link by name and aliases.
- unlocks: weekly sets per muscle group (the "muscles / sets / exercises" rings), swap
  suggestions with the same muscles or equipment, better history matching across names.
- size: medium for the code; filling in the catalog is most of the work.

### later, maybe
- trainer overview: every client at a glance (last workout, adherence). needs reading
  several spaces at once.
- reminders via web push (iPhone needs the home-screen app, iOS 16.4+).
- sign in with Apple, if there's ever a developer account.

### open decisions
1. phase 7: can trainers see a client's body weight? (proposed: opt-in per trainer, off by default)
2. phase 8: can trainers ever see photos? (proposed: only photos the client explicitly shares)
3. ~~phase 6: a fourth "progress" tab, or fold the calendar into progress?~~ a fourth tab.
4. units: one lb/kg setting per account, or per exercise as now?

## non-goals
- social features, exercise videos, calorie tracking, native apps, wearables.

## quality
- unit tests for progression + goal generation (vitest)
- one playwright test for the log-a-workout flow on a mobile viewport
- typed end to end, no `any`
- README with deploy steps (vercel or cloudflare pages)