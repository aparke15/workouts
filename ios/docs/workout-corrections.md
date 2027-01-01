# Workout corrections and Undo · #121

The phone can correct training offline. The reference behavior comes from
`src/db/repo.ts`
(`logSet`, `clearLog`, `changeSetCount`), `src/db/swap.ts` (`swap`),
`src/db/notes.ts` (`earlierNote`), `src/domain/history.ts` (`quickFills`,
`searchHistories`, `weightIn`) and `src/db/undo.ts`.

## Try it offline

1. **In a workout**, open **Workout order**. Use the pencil beside a logged or
   skipped set. Change its result and, where available, the set type, then
   tap **Save correction**. **Clear set** (or **Reopen set**
   for a skip) asks first and makes the set open again. Later goals follow,
   and the one-step **Undo last set** is retired because it held pre-edit plans.
2. **Swap for today** shows **Swap to** for similar exercises with a compatible
   last work weight. One tap swaps the open sets at that weight, converted to
   the planned unit. A warm-up-only last session or different per-side counting
   leaves the manual choices available. Tap a name under **Similar exercises**
   to enter your own weight. **Workout options** adds **Add set · ⟨exercise⟩** (this week only, like the
   web logger's “+ add set”) and **Replace ⟨exercise⟩ permanently**.
3. **Finish early** and **Discard workout** offer Undo, including after
   correcting an overlong duration. Undo reopens the same workout with its
   start time, sets, notes and any accepted interval result that still matches
   the prescription. It does not restart a rest or interval timer. **Save swap**
   offers immediate Undo as well as the existing **Give back** option.
4. On **Workout**, use **By program** and expand a day. Logged sets have a **Correct** pencil in
   any week, including earlier weeks reached with the week arrows. A running
   workout or an ended program blocks the edit and says why.
5. In the current week or a later one, open **Sets, sides and replacement**.
   - **Add a set** / **Remove a set**, then choose **Week N only** or
     **Week N and later weeks**. Only open sets can be removed.
   - **Weight per side** and **Reps/Seconds per side**. Until saved, the sides
     are guessed from the name and the sheet says so. A timer has no sides.
   - **Replace permanently**. With nothing logged the exercise is renamed for
     every week. Otherwise the new exercise takes the slot from the first week
     with nothing logged and history stays with the original.
6. **Calendar → Edit workout → Delete workout** now offers Undo too.
7. After a correction, **Undo** appears for five seconds. It floats above the
   tab bar or a pinned **Log set** button and moves neither. When the offer
   ends, the notice fades for a second and still catches taps, so a late one
   doesn't reach what's under it.
   It restores the rows the correction changed. If a new log or a regenerated
   goal has changed the program in the meantime, Undo leaves the new data
   intact and asks you to review the latest results. Relaunching keeps the
   saved change and closes the offer.

Writing the workout note shows **Last note · Week N** (with the program when
it came from another one). Adding an exercise lists **Done before** names
matching what is typed, however they were logged. Picking one also selects
its metric, and the form shows when you last did it. The swap card and the permanent replacement offer
**Use Last/Best · weight** from history when the per-side convention matches.
Otherwise the value is labeled “logged differently” and is never filled.
The suggestions appear only when a matching session exists.

## Correct a set from Progress

Open [exercise history](exercise-history.md) from Progress and select a session.
Tap a set’s pencil to correct or clear that result. The sheet reads the winning log
again before saving. A failed save leaves the values onscreen for Retry. Changing
the draft clears the old retry action. A successful save returns to the filtered
list and offers Undo. Reopen an ended program before changing its history.

Timer results use the same fields as the original workout. Correct AMRAP rounds
and extra reps, EMOM rounds, Tabata's lowest rep count or a mixed timer's
duration in seconds. The timer prescription, log ID and date stay intact.
A timer has no set type. While a timer is running or its result is pending,
log or discard that result before correcting an earlier set, adding a set or
replacing the exercise. This keeps an earlier set from displacing the
unsaved result.

During a workout or in an editor, the embedded history sheet is read-only.
Use the workout's own pencil for an active set. The goal editor offers Last and
Best when metric and counting conventions agree. Choosing a suggestion fills
the draft and leaves Save up to the user.

## Design

- **WorkoutKit** `WorkoutDomain/WorkoutCorrection.swift`: pure rules
  (`SetScope`, `SetCounts`, `SetCorrection`, `PerSideChoice`, `EarlierNote`,
  `HistoryFill`, `DoneBefore`). `WorkoutStore/WorkoutCorrections.swift`:
  commands bound to reviewed rows and the `correct(_:_:)` dispatcher.
  Each command runs in one transaction and returns an in-memory
  `CorrectionReceipt` with before and after images of every changed row of
  the program, including state, days, exercises, plans, logs, notes and workouts.
- Undo first requires the whole program image, deleted rows included, to
  equal the receipt's after image. A competing log with another ID, a new
  winner or a changed plan slot refuses it and nothing is written, so
  winners, goals and pending marks stay. It then restores the before images
  with versions newer than anything the change wrote, even on a slow clock,
  in their original version order so duplicate logs keep the same winner.
  Created rows are tombstoned. A program ending after an early finish
  invalidates the offer to reopen it. Corrections and Undo must still fit
  in a phone backup using the current clock.
  In-workout receipts also require the workout revision the change left.
  Undo can reopen a session only when no workout or standalone timer runs.
- While signed in, a receipt also holds the swap links, hidden original sets
  and held logs that the change can remove from sync's own tables
  (`SwapRecovery`). Undo restores them after the program rows. A sync that
  settled hidden sets in between gets them deleted again, so a set never
  shows beside its replacement. Discarding a one-off during a first load can
  hand its day row to the server's copy. That discard has no Undo.
- **App** `TrainingModel+Corrections.swift` runs actions with the same rest
  expiry, lineup and draft checks as `save`, and keeps the receipt from the
  same transaction. `WorkoutCorrectionViews.swift` holds the sheets and the
  Undo bar. Integration edits: `Editor.correction`, workout options and order
  rows, day cards, the workout note, the add-exercise name, the swap card,
  workout deletion and early finish, and the root `CorrectionFeedback`.
- Early finish, time correction, swap, discard and deletion retain their
  original fault flags. Other corrections and Undo use
  `-failFirstCorrectionEdit`.

### Differences from the web

- The web can remove a specific logged set (archiving its plan). The phone
  only removes open sets, so a correction never hides training.
- The web replays saved rows in the same session. The phone offers Undo
  for five seconds and checks the whole program, including deleted rows.
  Even a change to a different set in that program blocks Undo.

## Checks

```bash
pnpm exec vitest run --dir ios ios/scripts/workout-corrections.test.ts   # web replay
ios/scripts/verify.sh --filter 'CorrectionRuleTests|testCorrection' \
  -only-testing:WorkoutGuyUITests/WorkoutCorrectionTests
bash ios/VisualTests/workout_correction.sh   # 24 pinned renders, the second pass audited
```

The Swift tests assert the same literal values as the web replay. All data is
synthetic and offline.
