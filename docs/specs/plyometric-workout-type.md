# do plyometrics need their own workout type?

Written 2026-12-28 against `8b97c8a` (the 108 plyometric exercises, not yet on main). The
mark on catalog exercises was then built as outlined below, on both platforms, with the suggested
answers to the questions. "What happens today" describes the app before it. One addition: a jump or
throw logged with weight doesn't get a "best estimated 1RM" record either, since more reps raises it.

## recommendation

| meaning of "type" | add one? | why |
| --- | --- | --- |
| program type (`ProgramType`) | **no, not now** | It would only add a slot beside strength. Phones that haven't updated would lose the program. |
| day type (`DayType`) | **no** | It's only a label, with the same sync cost. |
| way of logging (`metric`) | **no** | Reps, weight and time cover the exercises. Height can go in a note. |
| mark on catalog exercises | **yes** | It fixes most of what goes wrong, and never syncs. |

**Smallest useful change:** an optional `plyometric: 'low' | 'medium' | 'high'` on catalog entries,
built like `stretch`. The intensities are already in `docs/plyometrics/plyometrics.csv`; the
converter drops them. Four places read it:

1. **swaps**: jumps are only suggested for jumps, and lifts for lifts.
2. **new exercise form**: picking a jump fills in low reps, a longer rest and no progression.
3. **body map**: a jump set counts as half a set for every muscle it works.
4. **records**: no "new PR: most reps" for a jump.

**Templates keep the types they have.** A program with jumps in it stays `strength`. A jump session
meant to go beside someone's strength program should be a workout template: one-offs take no
program slot (`programState.ts:56`).

## how this was checked

- **Verified by running**: throwaway tests on the real catalog, sync code and `schema.sql`
  (in-process Postgres), since deleted. Marked **[ran]**.
- **Verified by reading**: anything else with a file reference. All iPhone claims are from reading
  the Swift; nothing ran on a Mac.
- **Inferred**: marked as such.

iPhone paths are under `ios/WorkoutKit/Sources/` unless they start with `ios/`.

## what happens today, with no change

**Program slot: a plyometric program displaces a strength one.** One program per type is current
(`programState.ts:78-93`, `168-175`; `WorkoutDomain/ProgramSchedule.swift:83-85`, `116-122`). The old
one goes to inactive with its logs, and the app says so first (`ProgramEditor.tsx:175-188`). Ways
round it today: put the jumps on the strength program's days (before the lifts, as the programming
notes advise), do them as one-offs, or call the program cardio, which works but reads wrong.

**Body map: jumps look like lifting volume.** Every set counts in full for each main muscle, whatever
the reps (`stats.ts:256-273`; `WorkoutDomain/MuscleHistory.swift:64-75`). **[ran]**

| week | quads | glutes | calves |
| --- | --- | --- | --- |
| 6 sets each of depth jumps, hurdle hops, pogo jumps | 15 | 12 | 12 |
| 9 sets of back squats, 6 of calf raises | 9 | 9 | 6 |

So a jump week shades darker than a squat week. The catalog also disagrees with itself: 6 sets of
the older "broad jump" (cardio first) give quads 3, and 6 of "broad jump and stick" give 6. The
"sets" totals count both alike.

**Rest timers work.** Rest is set per exercise, 0 to 3600 s (`afterSet.ts:37-42`, `kinds.ts:121`).
Only the default is wrong: adding a depth jump on the web gives 3 × 8-15 with 90 s rest
(`ExerciseForm.tsx:21-29`, `67`; `library.ts:203`). The goal is the top of the range (`goals.ts:212-224`),
so it asks for 15 depth jumps; our notes say 2-3 reps and 120-240 s. The iPhone form has the same
defaults (`ios/WorkoutGuy/ProgramEditor.swift:50-64`, `193`).

**Progression is harmless for most, wrong for weighted ones.** Only weight and reps progresses
(`goals.ts:290`), so the 76 reps-only jumps hold their goal. The 29 weighted ones (medicine balls,
trap bar jump) default to adding 5 lb (web) when every set reaches the top of the range.

**Records reward the wrong thing.** Doing 10 box jumps after a best of 3 is a "most reps" PR **[ran]**
(`stats.ts:189`, `Logger.tsx:380-384`; `WorkoutDomain/ExerciseProgress.swift:111`). The chart is most
reps too (`Progress.tsx:315`), and a trap bar jump gets an estimated 1RM. Histories are kept by
exercise name, so jumps never mix with a lift's records.

**Search is fine; swaps are not.** "squat" finds five squats and no jumps. **[ran]** Swaps need the
same metric and a shared main muscle (`library.ts:330-352`; `WorkoutDomain/ExerciseLibrary.swift:237-261`),
so back squat (weight) never offers depth jump (reps). But **[ran]**:

- 50 of 166 other reps-only exercises, and 34 of 348 weighted ones, now have a new jump or throw in
  their five suggestions. It comes first for 9 and 6 of them.
- hack squat's five are all jumps or throws. Pistol squat's first is "backward and forward jump".
  Bodyweight calf raise offers pogo jumps.
- the other way, depth jump offers balance dome squat and balance dome step-up, and medicine ball
  chest pass offers bench press first.
- a swap keeps the slot's sets, reps and rest (`swap.ts:35-53`), so 3 × 12 pistol squats can become
  3 × 12 jumps.

**iPhone catalog**: its library has none of the 108 yet **[ran]**, so their sets show as unknown on
its body map until `pnpm ios:library` is run. The base branch already lists that as unfinished.

## what adding a stored value costs

The phase 34 reason **still holds**, on both platforms, for a new program type, day type or metric.

- **Validators are fixed lists**: `kinds.ts:89`, `97`, `112`; `WorkoutDomain/Validation.swift:87`, `93`,
  `97`.
- **Old phones skip and move on**: `replicator.ts:335-336` moves the cursor before checking the record,
  and `WorkoutSync/PullPage.swift:34-36` does the same.
- **Updating doesn't bring it back.** **[ran]** An old web app pulled a program of a new type: no
  program, but its day and its "active" state were stored. After the update, still nothing. The
  catch-up for new record kinds doesn't help, as it passes over kinds already known
  (`replicator.ts:337`). "Never" is slightly strong: the record comes back if someone edits it, or if
  the phone loads the space from scratch. When the program was edited, it came back alone; its
  new-type day and new-metric exercise stayed missing. **[ran]**
- **An old phone can undo it.** If a program it already has changes to the new type, it keeps the old
  copy. Its next edit put `strength` back on the server. **[ran]**
- **The iPhone can get stuck.** If an old iPhone pushes an older edit and the server answers with a
  winner it can't validate, it rejects the whole reply (`WorkoutSync/Replicator.swift:243-244`). I infer
  that it retries and fails until the app is updated. Live sign-in is off in release builds today
  (`ios/README.md`), so nobody can hit this yet.
- **The server won't catch it.** `push_records` checks size, ids and time, not types or metrics
  (`supabase/schema.sql:1017-1024`). **[ran]** A new program or day type needs no SQL. A new metric
  does, for the shared library (`schema.sql:658`, `787`), and old apps drop those entries (`library.ts:278`).
- **Backups and imports**: an old app restoring a backup leaves out the program, counts it as
  skipped and keeps its state **[ran]** (`backup.ts:307`; `WorkoutDomain/Backup.swift:62`). A program file
  is refused whole **[ran]** (`io.ts:117`; `WorkoutDomain/ProgramImport.swift:30`).
- **ADR 0009** asks for old-reader tests and a reviewed rollout order before any new wire value.

By size of loss: a metric loses the exercise and leaves its logs without one, a day type loses the
day, and a program type hides the whole program.

New optional *fields* are different: both validators ignore ones they don't know (**[ran]** on the web).
That's the safe route if heights are ever stored.

## options turned down

- **`plyometrics` program type.** The one real gain is running a jump program beside a strength one.
  I assume few people need that: jumps usually go in strength days, and one-offs cover the rest
  (question 1).
- **Two current programs of one type.** Old phones read the older one as inactive, and write that
  down on their next change (`programState.ts:156-161`).
- **`plyometrics` day type.** Nothing calculates from a day's type; it's shown and edited, no more.
- **Height or distance metric.** One metric couldn't hold reps and height together, so it would lose the
  foot contacts. Until then, the planned box height goes in the exercise notes and the actual one in
  the workout note.
- **Marking jumps as `stretch`.** Their muscles would then read "not trained" the day after 100 depth
  jumps, and the app would call them stretches.
- **Counting foot contacts.** Reps × sets gives it, doubled or not for single-leg work. Worth adding only
  if someone asks.
- **A template filter.** The name and summary are enough for a few templates. It would be code only, so
  it can come later.

## outline of the work

1. **Catalog.** Converter keeps `intensity` as `plyometric`; `LibraryEntry`, `importedEntries` and the
   catalog tests take it. Mark the older jumps by hand (box jump, jump squats, broad jump, tuck jump,
   skaters, plyo push-up and so on). This changes past weeks on the body map, as it's worked out
   from names.
2. **Web.** `similarTo` compares the mark; `classifyExercise` gives half credit; `newRecords` callers
   skip "most reps"; `ExerciseForm` fills in defaults. Suggested: low 10-15 reps and 60 s, medium 4-6 and
   120 s, high 2-3 and 180 s. Timed drills keep their time range. Update the note under the body map and
   "Main muscle" in `GLOSSARY.md`.
3. **iPhone.** Add the field to `scripts/ios-library/generate.ts` and `LibraryEntry`, run
   `pnpm ios:library`, then make the same four changes in `ExerciseLibrary.swift`, `MuscleHistory.swift`,
   `ExerciseProgress.swift` and `ProgramEditor.swift`, with the shared cases regenerated.

No record, SQL, backup or import changes. Exercises people add to the shared library have no mark, so
they behave as they do now.

**Separately, before iPhone sign-in goes live:** make both apps remember records they couldn't
validate and fetch them again after an update, and make the iPhone survive such a winner. Any future
type needs this, and it only helps phones that already have it.

## questions for the owner

1. **Should someone be able to run a separate jump program beside their strength program?** Suggested:
   not yet. If yes, ship the sync fix above first, then `ProgramType: 'plyometrics'` once phones have it.
2. **How should jump sets count on the body map?** Suggested: half. It matches how the older
   cardio-first jumps already count for legs, and keeps "last trained" right. Full or none also work;
   this is a judgement, not a measured value.
3. **Do you want box height or jump distance charted?** Suggested: not now, use notes. If yes, add
   optional fields beside the reps, not a metric.
