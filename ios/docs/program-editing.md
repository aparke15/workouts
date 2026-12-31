# Program editing and week navigation · #121

## Try it offline

1. Open Workout. For multiple active programs choose **By program**.
   The week above the arrows shows actual progress. Use an arrow or tap
   the week between the arrows to view another week. Checkmarks include
   completed and skipped sets. A week without visible work has no checkmark.
2. Expand a day to see its planned sets and recorded results. Starting an
   open day uses the displayed week. **This week** returns to actual
   progress. Combined view always uses each program's own current week.
3. Tap the pencil on a current program, or select a current, queued or
   inactive program in Programs and choose **Edit program**. Drafts also
   offer the editor. Reopen an ended program before changing it.
4. Change the name, type, notes or tags. Adjust the last week or add
   cycles up to 104 weeks. The first cycle uses the saved program length.
   Subsequent cycles reuse that length and repeat the last cycle's set
   counts. Progression and manual goals continue from the existing plan.
   Finishing the final week also offers another cycle when an earlier
   week remains open. The earlier week stays current.
5. Drag a day or use its move buttons to change the day order. Tap a day
   to edit its name, type or notes. Drag the handle beside an exercise to
   change its position. VoiceOver also offers **Move up** and **Move down**
   on the exercise. **Done** returns to the program
   with the day edits still staged. Archived exercises and removed days
   can be restored here. Use the current week's day preview to add exercises.
   **Edit** under an exercise opens its form. **Done** there keeps the change
   with the other staged edits.
6. **Save** applies the whole edit in one transaction. Review any removal,
   shortening or displacement first. **Cancel** allows discarding all staged
   changes. Filter by tag in Programs to narrow queued, inactive and ended
   programs. Current programs stay visible.

## Edit an exercise

Expand a day in the current week and tap **Edit** under the exercise. It's the
form for adding one, filled in: name, metric, sets, range, rest, weight, bar,
sides, last set, progression, unit, increment, notes and interval timer. The
same button is under each exercise in **Edit program** (saved with the program)
and in a program that isn't created yet, where it can also change the number of
sets.

- Changes apply from the current week on. Finished weeks and logged sets keep
  their goals, and so do goals set by hand.
- A new number of sets replaces set counts chosen for the current and later
  weeks. Logged sets stay.
- The rows match web's `updateExercise`. `exercise-edits.json` has them for 31
  synthetic cases, written by `ios/scripts/exercise-edits.test.ts`. Rewrite it
  with `EXERCISE_EDITS_WRITE=1`.
- Outside **Edit program** the change offers Undo for five seconds. Saving
  without a change writes nothing.
- The button is hidden for a client in a trainer's space, and the store refuses
  the edit. The store also refuses it during a workout and after the program
  ended.
- A new exercise starts in pounds with a step of 5 until a unit is chosen in
  Account, as on web.

## Behavior and limits

- One browsing selection belongs to one program. It expires when that
  week becomes current, disappears after shortening, or the program leaves
  the current lineup. Starting a session persists its actual selected week.
  The browsing selection itself is temporary.
- Changing the week never changes training records by itself. Whole-workout
  skips remain tied to the existing current and previous week eligibility
  rules. Manual goals are available on unlogged sets of supported exercises.
- iPhone stages changes for explicit review and save. The web editor applies
  individual operations as you go. Shortening removes unlogged plans and
  their manual goals beyond the new end. Logged results stay in history.
  Archiving an exercise or removing a day hides it from the schedule.
- Quick swaps stay with their workouts. Permanent replacements retain their
  historical weeks. Replacing an exercise permanently and changing the set
  count for one week or all later weeks are in
  [workout corrections](workout-corrections.md).
- The store rechecks the local space, connection, revision, session and
  reviewed rows. It protects imported history, advances changed versions
  past restored timestamps, and checks that the new backup can round-trip.
- Signed in, the same commands work in a personal space and for a trainer in
  a client's space, and sync like any other edit. The store refuses
  structure changes from a client (`ProgramPermissionError`). A client can
  only repeat a cycle, as on web.

## Focused checks

Use synthetic data. Run these commands from the repository root on Gaius
with `SIMULATOR_UDID` set to a local iPhone simulator. The replay exercises
the web repository on a copy of the Swift seed, then compares eight states.
Two additional cases check counts retained after shortening and a final
week completed ahead of schedule.
Without the environment variable the Vitest case uses a standalone web seed.

~~~sh
export PROGRAM_EDIT_REPLAY_DIR=$(mktemp -d)
ios/scripts/verify.sh --filter 'testProgramEditing|testExerciseEdit|ProgramWeekTests' \
    -only-testing:WorkoutGuyUITests/ProgramEditingTests
pnpm exec vitest run --dir ios ios/scripts/program-editing.test.ts ios/scripts/exercise-edits.test.ts
unset PROGRAM_EDIT_REPLAY_DIR
~~~

## Visual checks · #123

The disposable export uses the strength and cardio template and an empty
104-week program, the same pinned clock and time zone as the web comparison,
and no network access. The six views cover the current week, picker, future
week, long schedule, program editor and day editor. Each has both appearances
at default and accessibility text sizes. The earlier app shows the closest
available entry point for the new screens.

~~~sh
bash ios/VisualTests/program_edit.sh
# Set out to the results directory printed by the script.
PROGRAM_EDIT_WEB_DIR="$out/web" pnpm exec playwright test -c ios/VisualTests/program.config.ts
python3 -B ios/VisualTests/gallery.py --program "$out/after-first-png" \
    --before "$out/before-first-png" --web "$out/web" --gallery "$out/program.html"
~~~

Capture twice on the pinned iPhone 14 simulator with Xcode 27.3 and iOS
27.3. The second candidate pass also runs unfiltered accessibility audits.
Use the gallery for visual review. Only promote references after approval.
Check focus return, VoiceOver order, one-handed stepping and drag reordering
on a physical phone before release.
