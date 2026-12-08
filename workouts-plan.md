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
### done
1. local-only PWA: model, logger, editor, templates, JSON export/import, xlsx import.
2. supabase sync + email-code auth; last-write-wins per record.
3. accounts: trainer/individual types, client spaces with invite codes, personal spaces.
4. workouts: start/pause/end with a timer, add sets and exercises mid-workout, calendar,
   per-program report, workout/calendar/account tabs, update toast.
5. hardening: server-side limits and role rules, CSP, CAPTCHA, leave/remove/delete account,
   Google sign-in (Google's button, redirect fallback), privacy policy.
6. progress: a fourth tab; per-exercise history (top set, estimated 1RM) across programs;
   personal records with a PR toast; weekly overview and streak; CSV export; hand-drawn SVG
   charts; a trainer sees the same for each client.
7. body weight and personal settings: per-account records (`account_records`) on their own
   sync channel; weigh-ins with body fat % and a 7-day average, quick "log weight" on the
   workout tab; sharing with a trainer is opt-in per trainer, off by default; settings for
   units (account default, each exercise keeps its own), calendar mark and workout view;
   themes (system, 13 dark, 13 light, and your own from three colors, contrast-checked).
9. exercise library: built-in catalog (~740 exercises, 64 hand-written with aliases) plus a
   CSV-to-JSON importer (`pnpm import-exercises`); searchable picker; shared library with admin
   review; swap suggestions; history matching by alias; weekly sets per muscle.
10. program writing and lifecycle: edit a program (from scratch or a template) as a draft
    before creating it, with a "make it active" toggle; trainers write programs in their own
    space and assign copies to clients (make current, queue next, or leave inactive); which
    program is active is synced in the space (`programStates`), changeable by trainer and
    client; when the last week is done, end it (the queued one starts) or add cycles.
11. several active programs, part one: fixed types (strength, cardio, mobility), one active
    per type; the workout tab shows them by program or combined (the person picks).
12. trainer views: a clients overview (each client's last training day, days trained over
    the last four weeks, current programs), read from every client space at once; the switch
    sheet groups spaces (yours, clients, trainers); the calendar also counts sets logged
    without starting a workout.
13. timers: a get-ready countdown (account setting: off, 3, 5 or 10 s) before timed sets and
    interval timers; tabata, EMOM, AMRAP, work and rest blocks combined into HIIT timers,
    repeated with rest between; saved to the account; runs full screen with beeps and the
    screen kept awake; a timer can be an exercise in a program, logging AMRAP rounds + reps,
    EMOM rounds, tabata's lowest round, or time.
14. history while writing a program: each exercise's last and best set beside it in the
    day editor, "done before" when adding one, start weights and goals filled from history
    in one tap, a card on the exercise, a searchable history sheet, and on wide screens the
    same panel beside the editor. A trainer sees the client's history on their space.
15. per side: "/ side" on the weight (a dumbbell in each hand) and on reps or time (one arm
    or leg at a time), chosen per exercise or guessed from its name and the library.
16. deleting safely: a deleted program's training is hidden everywhere (calendar, client
    overview, progress) by one read-time rule, not erased; deleting one with training asks
    first and suggests ending it instead; "recently deleted" on the workout tab restores it
    for 30 days after the undo toast is gone (#21, #22).
17. exercise notes: the trainer's cues on the exercise, shown at the top of the logger; the
    lifter's note per exercise and week (`exerciseNotes`), with last time's note above the box;
    the trainer reads each week's note on the exercise's page.
18. supersets: link adjacent exercises in the day editor (A1, A2, tri-sets, giant sets); while
    logging, one set of each in turn, rest after the round (longest rest in the group), a strip
    to jump between them.
19. sync and code health: one replicator for space and account records; one registry of
    record kinds checked against the SQL; program-state transitions and the space lifecycle
    each in one pure module; logging a set is one operation; undo records only changed rows;
    a refused record no longer blocks the rest of a push (it's listed on the account screen);
    sync tests run the real `schema.sql` in PGlite (ADR 0001); every update/delete in the
    schema has a `where` (Supabase's pg-safeupdate); typecheck, unit and e2e run on every PR.

### next
each phase ships with: schema changes that re-run cleanly, unit + e2e tests, a security
review of what changed, and a privacy policy update when it stores something new.

**20. gym-floor helpers** (small; no schema change)
- plate calculator on the logger: tap the weight, see the plates per side for the bar
  (bar weight and available plates as account settings, lb and kg).
- warm-up sets: an optional ramp (e.g. bar, 50%, 70%, 85%) generated from the first work
  set, shown above the work sets, not counted as volume or for PRs.
- quick swap for a busy machine: from the logger, pick a swap suggestion for this workout
  only, logged under the replacement but linked back to the planned exercise.

**21. effort and autoregulation** (small-medium)
- optional RPE or RIR per set (per exercise toggle, off by default so logging stays ≤2 taps).
- a progression type driven by effort: add weight when the top set is at or under a target
  RPE, hold otherwise.
- deload weeks: mark a week as deload in the editor (e.g. 60% weight, half the sets);
  generated goals follow it and it doesn't break double progression.
- stall detection on the progress tab: an exercise with no rise in estimated 1RM over three
  weeks gets flagged for the trainer, with a suggestion (deload, swap, change rep range).

**22. body measurements** (small)
- waist, hips, chest, arms, thighs alongside weigh-ins, on the same `account_records`
  channel and the same opt-in sharing with a trainer.
- chart per measurement on the progress tab; unit follows the account (cm/in).

**23. trainer workflow** (medium)
- assign one program to several clients at once; a trainer's own program library with
  folders or tags.
- a short check-in per week from the client (sleep, soreness, energy, free text), shown on
  the clients overview beside adherence.
- clients overview flags: missed planned days, a program about to end with nothing queued,
  stalled lifts (from phase 21).
- comment on a client's workout or note (one thread per exercise and week, no chat).

**24. data safety** (small-medium)
- full account export and import (every space the person owns, body records, timers,
  settings) as one JSON file, not just one program at a time.
- a nudge to back up when sync is off and nothing has been exported for 30 days (Safari can
  clear home-screen app storage).
- a "storage" line on the account screen: last sync, records waiting, refused records.

**smaller leftovers**
- a short how-to per exercise in the catalog (phase 9).
- `src/data/exercises/exercise-dataset.json` is converted but not in the catalog's sources:
  review it and add it, or drop it.
- sets-per-muscle could filter by program type.
- more built-in templates (upper/lower, push/pull/legs, full body 3x) as structures are
  collected.
- the catalog (~740 exercises) and long histories: check load time and memory on an older
  iPhone; lazy-load the catalog if it shows.
- an accessibility pass: VoiceOver labels on steppers and timers, dynamic type, reduced
  motion.

### optional, low priority
planned in detail but not scheduled: pick one up only if it's asked for. each gets a
phase number when it moves into "next".

**sport programs** (part two of several active programs; small-medium)
- a fourth type, sport; several sport programs can be active together (people play more
  than one sport); each can still have a queued next.
- strength, cardio and mobility stay one active per type.
- the state model and both workout-tab views are in place.

**progress photos** (large; the most sensitive data in the app)
- private storage: supabase storage bucket, one folder per account, readable only by its
  owner. a trainer sees photos only if the client shares them; links expire quickly.
- on the phone, before upload: resize (~1600px) and re-encode, which strips EXIF metadata
  including GPS location. thumbnails cached for offline.
- take or pick a photo, tag a pose (front, side, back), compare two dates side by side.
- delete a photo; deleting the account deletes the files too (storage files can't be removed
  from SQL alone: needs a small edge function, or the app deletes them first).
- budget: the free plan has 1 GB of storage, about 4,000 photos at ~250 KB across all
  users, so cap photos per account (e.g. 200).

### later, maybe
- reminders via web push (iPhone needs the home-screen app, iOS 16.4+): a planned day not
  started by a set time, a trainer's new program.
- sign in with Apple, if there's ever a developer account.
- Apple Health export of finished workouts (would need a native wrapper, so it conflicts with
  "no app store" unless that changes).

### open decisions
1. progress photos: can trainers ever see photos? (proposed: only photos the client explicitly shares)
2. phase 21: RPE or RIR as the one effort scale, or let each trainer pick?
3. phase 23: are trainer comments worth it, or do exercise notes already cover it?

## non-goals
- social features, exercise videos, calorie tracking, native apps, wearables.

## quality
done:
- unit tests (vitest) for goals, progression, stats, program states, sync, undo, and more;
  sync tests run the real schema in PGlite.
- playwright e2e at 390×844: logging a workout, two phones syncing, assigning, timers,
  supersets, notes, deleting and restoring, and more (`e2e/`).
- typed end to end, no `any`.
- README with deploy steps (Cloudflare Pages or Vercel) and Supabase setup.
- CI runs typecheck, unit and e2e on every pull request.

still to do:
- a check that `supabase/schema.sql` deployed matches the repo (a version row the app reads,
  so a stale schema shows up before pushes start failing).
- a lighthouse/PWA check in CI (installable, offline, bundle size budget).