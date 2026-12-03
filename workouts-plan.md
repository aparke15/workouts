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

**7. body weight and personal tracking** (new data, owned by the person) — built, not yet released:
per-account records (`account_records`) with their own sync channel; settings (units, calendar mark, workout view);
weigh-ins with body fat % and a 7-day average; opt-in sharing per trainer; themes (system, 3 dark, 3 light, and
your own from three colors, contrast-checked). measurements (waist, hips...) left for later.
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

**10. program lifecycle** — built, not yet released.
- which program is active is synced with the space (a `programStates` record per program:
  active, next after another program, inactive, ended), not saved per phone. trainer and
  client can both change it; the program's contents stay the trainer's.
- a trainer assigning a program picks: make it current (warns that it replaces theirs, which
  moves to inactive), queue it next (starts when their current one ends), or leave it inactive.
- the workout tab groups programs: current, queued, inactive, past.
- when the last week is fully logged: end the program (the queued one starts), or add cycles
  (repeats the original length; goals keep progressing). clients can add cycles too: the server
  lets a client lengthen a program and change nothing else about it.

**11. several active programs** — part one built, not yet released (types, one active per type, both views). part two (sport) to come.
- goal: strength, cardio and mobility programs side by side; sports training as part two.
- builds on phase 10: active becomes "one per type" instead of "one".
- types are a fixed list for now: strength, cardio, mobility (part one), sport (part two).
  existing programs default to strength; a template carries its type; the program editor
  sets it.
- strength, cardio, mobility: one active program per type. "make current" replaces the active
  one of the same type; "queue next" follows the active one of the same type. ending a program
  starts what's queued after it, as now. a program whose type has nothing active just becomes
  active alongside the others.
- workout tab: both views, the person picks (an account setting, synced):
  - **by program**: a current-program card per active type, as today's card.
  - **combined**: one list of this week's workouts across all active programs, tagged by type,
    with each program's suggested next workout.
- calendar and weekly totals already count every logged workout; per-exercise progress is by
  name, so unaffected. sets-per-muscle could filter by type.
- a workout belongs to one program, as now; a strength day and a mobility session on the same
  day are two workouts.
- trainers: assigning shows what the client has active in the program's type, and the
  make current / queue next / leave inactive choice acts within that type.
- part two, sport: several sport programs can be active together (people play more than one
  sport); each one can still have a queued next.
- size: medium. the state model is in place; most of the work is the workout tab's two views.

### later, maybe
- trainer overview: every client at a glance (last workout, adherence). needs reading
  several spaces at once.
- reminders via web push (iPhone needs the home-screen app, iOS 16.4+).
- sign in with Apple, if there's ever a developer account.

### open decisions
1. ~~phase 7: can trainers see a client's body weight?~~ only if the client opts in, per trainer; off by default.
2. phase 8: can trainers ever see photos? (proposed: only photos the client explicitly shares)
3. ~~phase 6: a fourth "progress" tab, or fold the calendar into progress?~~ a fourth tab.
4. ~~units: one lb/kg setting per account, or per exercise as now?~~ an account default for new things; each exercise keeps its own.
5. ~~phase 11: program types fixed or user-defined?~~ fixed for now.
6. ~~phase 11: a card per active program, or one combined list?~~ both, the person picks.
7. ~~phase 11: one active per type?~~ yes for strength, cardio, mobility; sport (part two) allows several.

## non-goals
- social features, exercise videos, calorie tracking, native apps, wearables.

## quality
- unit tests for progression + goal generation (vitest)
- one playwright test for the log-a-workout flow on a mobile viewport
- typed end to end, no `any`
- README with deploy steps (vercel or cloudflare pages)