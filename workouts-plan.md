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

20. gym-floor helpers (`docs/specs/phase-20-gym-floor-helpers.md`): plates per unit in the
    settings (unlimited pairs) and a bar on each exercise; the plates to load shown under the
    weight while logging, with a sheet to change the bar; a fixed warm-up ramp (bar, 50%, 70%,
    85%) collapsed above the first set, ticked off and never logged; quick swap for a taken
    machine, for that workout only, linked back to the planned exercise.
23. trainer workflow (`docs/specs/phase-23-trainer-workflow.md`): tags on the program library;
    assigning to many clients with a result per client; clients overview flags for 2+ missed
    planned days last week and a program ending with nothing queued; weekly check-ins (sleep,
    soreness, energy, a note) kept on the client's account and shared per trainer, opt-in;
    one trainer reply per exercise and week under the client's note, and trainers can no
    longer edit a client's notes.
24. data safety (`docs/specs/phase-24-data-safety.md`): a storage line on the account screen
    (last sync, waiting, refused, last backup); back up to one file: every space where
    you're the trainer, plus your own training from spaces where you're a client; restore by
    merging (newer copy wins, nothing deleted, undo); a nudge when nothing has left the phone
    for 30 days (snooze 7 days); persistent storage requested.
27. exercise how-tos (`docs/specs/phase-27-exercise-how-tos.md`): short plain-text how-tos
    (setup, steps, cues, mistakes) for all 742 built-in catalog exercises in a lazy offline-precached
    chunk; shown in the logger (collapsed under exercise notes), exercise page, exercise form
    ("use the how-to's cues"), library picker, swap sheet, and exercise progress; outbound
    "search for a demo" link for built-ins; optional admin-reviewed how-tos on shared library
    suggestions; unused `exercise-dataset.json` removed.

### next
each phase ships with: schema changes that re-run cleanly, unit + e2e tests, a security
review of what changed, and a privacy policy update when it stores something new.

**21. effort and autoregulation** (small-medium)
- optional RPE or RIR per set (per exercise toggle, off by default so logging stays ≤2 taps).
- a progression type driven by effort: add weight when the top set is at or under a target
  RPE, hold otherwise.
- deload weeks: mark a week as deload in the editor (e.g. 60% weight, half the sets);
  generated goals follow it and it doesn't break double progression.
- stall detection on the progress tab: an exercise with no rise in estimated 1RM over three
  weeks gets flagged for the trainer, with a suggestion (deload, swap, change rep range).
  the clients overview (phase 23) already has a slot for a "stalled" flag.

**22. body measurements** (small)
- waist, hips, chest, arms, thighs alongside weigh-ins, on the same `account_records`
  channel and the same opt-in sharing with a trainer.
- chart per measurement on the progress tab; unit follows the account (cm/in).

**smaller leftovers**
- sets-per-muscle could filter by program type.
- more built-in templates (upper/lower, push/pull/legs, full body 3x): now specced as
  phase 34.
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

**progress photos**: now specced as phase 32 (below).

### specced, not scheduled
gaps found by comparing against popular workout and coaching apps (Hevy, Strong, Fitbod,
Jefit, Boostcamp, Trainerize, TrueCoach, Everfit), December 2026. each has a detailed spec;
none is scheduled yet. a spec's open questions need answers before it moves into "next".
- **25. set types**: warm-up, drop, failure, AMRAP sets
  (`docs/specs/phase-25-set-types.md`).
- **26. 1RM calculator**: estimated max and a percentage table with plates
  (`docs/specs/phase-26-one-rep-max-calculator.md`).
- **28. import from other apps**: Strong and Hevy CSV history
  (`docs/specs/phase-28-import-from-other-apps.md`).
- **29. muscle heatmap**: body diagram shaded by this week's training
  (`docs/specs/phase-29-muscle-heatmap.md`).
- **30. recaps**: monthly and yearly summaries (`docs/specs/phase-30-recaps.md`).
- **31. volume trends**: tonnage and hard sets over time
  (`docs/specs/phase-31-volume-trends.md`).
- **32. progress photos** (`docs/specs/phase-32-progress-photos.md`).
- **33. gym equipment profiles**: what each gym has, for swaps and plates
  (`docs/specs/phase-33-gym-equipment-profiles.md`).
- **34. more built-in templates** (`docs/specs/phase-34-built-in-templates.md`).
- **35. push notifications**: web push reminders
  (`docs/specs/phase-35-push-notifications.md`).
- **36. lock-screen rest timer**: rest that survives a locked phone
  (`docs/specs/phase-36-lock-screen-rest-timer.md`).
- **37. coach-client messaging** (`docs/specs/phase-37-coach-client-messaging.md`).
- **38. form-check videos** (`docs/specs/phase-38-form-check-videos.md`).
- **39. habits and nutrition** (`docs/specs/phase-39-habits-and-nutrition.md`).
- **40. animated exercise how-tos**: short, silent, original looping 360° demos of a shared
  mannequin wearing the app's body-map contours, rendered on demand in WebGL (MP4 fallback) and
  cached offline
  (`docs/specs/phase-40-animated-exercise-how-tos.md`; spike in
  `docs/specs/phase-27-animation-spike.md`, plan in `docs/specs/phase-27-animation-plan.md`).

### possible in the future
not specced; most go against a non-goal or the PWA platform, so revisit only if that changes.
- AI or adaptive workout generation from goals, equipment and recovery (Fitbod's approach).
- Apple Health / Google Fit sync of finished workouts, and Apple Watch logging (needs a
  native wrapper, which conflicts with "no app store").
- payments and billing for trainers.
- a client adherence percentage over time on the clients overview (planned workouts done).
- scheduled automatic messages and onboarding forms for new clients.
- social feed, followers and leaderboards.
- a shareable workout summary image (e.g. for Instagram stories), without a social network.
- sign in with Apple, if there's ever a developer account.

### open decisions
1. progress photos: can trainers ever see photos? (proposed: only photos the client explicitly shares)
2. phase 21: RPE or RIR as the one effort scale, or let each trainer pick?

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