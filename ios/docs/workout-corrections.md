# Workout corrections and Undo · #121 item 3

Editing finished training and the exercise behind it, offline, with an Undo
offer after every change. Web behavior is the reference: `src/db/repo.ts`
(`logSet`, `clearLog`, `changeSetCount`), `src/db/swap.ts` (`swap`),
`src/db/notes.ts` (`earlierNote`), `src/domain/history.ts` (`quickFills`,
`searchHistories`, `weightIn`) and `src/db/undo.ts`.

## Try it offline

1. **In a workout**, open **Workout order**. Every logged or skipped set has
   a pencil (**Correct set**, 44 pt). Change the weight, reps or seconds and
   the set type, then **Save correction**. **Clear set** (or **Reopen set**
   for a skip) asks first and makes the set open again. Later goals follow,
   and the one-step **Undo last set** is retired because it held pre-edit plans.
2. **Workout options** adds **Add set · ⟨exercise⟩** (this week only, like the
   web logger's “+ add set”) and **Replace ⟨exercise⟩ permanently**.
3. **Finish early** now offers Undo, which reopens the same workout with its
   start time and logged sets. Rest and the timer restart clean.
4. **Program tab**, expand a day. Logged sets have a **Correct** pencil, in
   any week, including earlier weeks reached with the week arrows. A running
   workout or an ended program blocks the edit and says why.
5. On the current or a later week, **Sets, sides and replacement** opens:
   - **Add a set** / **Remove a set**, then choose **Week N only** or
     **Week N and later weeks**. A logged set is never removed: removal needs
     an open set in that week.
   - **Weight per side** and **Reps/Seconds per side**. Until saved, the sides
     are guessed from the name and the sheet says so. A timer has no sides.
   - **Replace permanently**. With nothing logged the exercise is renamed for
     every week. Otherwise the new exercise takes the slot from the first week
     with nothing logged and history stays with the original.
6. **Calendar → Edit workout → Delete workout** now offers Undo too.
7. Every change shows a bar above the tab bar for five seconds with **Undo**.
   Undo restores exactly the rows the change wrote, only while nothing in that
   program has changed since, including a log from another phone for the same
   set or a regenerated goal. Otherwise it says nothing changed. A relaunch keeps the change and
   drops the offer.

Writing the workout note shows **Last note · Week N** (with the program when
it came from another one). Adding an exercise lists **Done before** names
matching what is typed. The swap card and the permanent replacement offer
**Use Last/Best · weight** from history when the per-side convention matches.
Otherwise the value is labeled “logged differently” and is never filled.
Nothing appears without history, so existing screens and approved references
look the same.

## For exercise history (#2)

`SetCorrectionView` corrects one completed set outside a workout from any
screen, including a sheet over another sheet.

```swift
// RecordValue is not Identifiable. Wrap the live setLogs row.
struct Correcting: Identifiable { let log: RecordValue; var id: RecordKey { log.id } }

@State private var correcting: Correcting?
...
Button("Correct set") { correcting = Correcting(log: log) }   // log: a row from RepsHistory.Session.logs
    .frame(minHeight: 44)
    .accessibilityIdentifier("history.correct.\(log.id.string ?? "")")
...
.sheet(item: $correcting) { item in
    NavigationStack { SetCorrectionView(log: item.log) { /* optional: refresh local state */ } }
}
```

- The view reads `CompletedSet` itself through `model.completedSet(for:)`.
  A log that is no longer live, an interval set or a stale row shows
  “This set changed or can’t be corrected on the phone.”
- Save or Clear calls `model.correct(..., inline: true)`. On success it calls
  `onDone`, dismisses itself, bumps `model.historyRevision` (reload your
  history on it, as `HistoryView` already does) and shows the root Undo bar.
- A disk failure stays in the sheet with **Retry** (`correction.retry`),
  because a root alert cannot appear over another sheet.

`HistoryFill.fills(_:unit:)` and `HistoryFill.transfers(to:)` are shared with
the goal editor. `DoneBefore.search/exact` mirror `searchHistories` and
`historyFor`. Outside the library a history key is the name alone, as on the
web, so check `history.metric` before using a fill.

## Design

- **WorkoutKit** `WorkoutDomain/WorkoutCorrection.swift`: pure rules
  (`SetScope`, `SetCounts`, `SetCorrection`, `PerSideChoice`, `EarlierNote`,
  `HistoryFill`, `DoneBefore`). `WorkoutStore/WorkoutCorrections.swift`:
  commands bound to reviewed rows and the `correct(_:_:)` dispatcher.
  Each command runs in one transaction and returns an in-memory
  `CorrectionReceipt` with before and after images of every changed row of
  the program (days, exercises, plans, logs, notes, workouts).
- Undo first requires the whole program image, deleted rows included, to
  equal the receipt's after image. A competing log with another ID, a new
  winner or a changed plan slot refuses it and nothing is written, so
  winners, goals and pending marks stay. It then restores the before images
  with versions newer than anything the change wrote, even on a slow clock,
  in their original version order so duplicate logs keep the same winner.
  Created rows are tombstoned.
  In-workout receipts also require the workout revision the change left.
  An early finish reopens only when no workout or standalone timer runs.
- **App** `TrainingModel+Corrections.swift` runs actions with the same rest
  expiry, lineup and draft checks as `save`, and keeps the receipt from the
  same transaction. `WorkoutCorrectionViews.swift` holds the sheets and the
  Undo bar. Integration edits: `Editor.correction`, workout options and order
  rows, day cards, the workout note, the add-exercise name, the swap card,
  workout deletion and early finish, and the root `CorrectionFeedback`.
- Early finish and deletion keep their fault flags (`-failFirstFinish`,
  `-failFirstHistory`). Every other correction and Undo uses
  `-failFirstCorrectionEdit`.

### Differences from the web

- The web can remove a specific logged set (archiving its plan). The phone
  only removes open sets, so a correction never hides training.
- The web undoes by replaying row images in the same session. The phone
  offers Undo for five seconds and refuses it once any affected row changed.
- An early finish that needed a duration correction is saved without Undo.

## Checks

```bash
pnpm exec vitest run --dir ios ios/scripts/workout-corrections.test.ts   # web replay
swift test --package-path ios/WorkoutKit --filter 'CorrectionRuleTests|WorkoutCorrection'
xcodebuild test ... -only-testing:WorkoutGuyUITests/WorkoutCorrectionTests
ios/VisualTests/workout_correction.sh   # 16 pinned renders, the second pass audited
```

The Swift tests assert the same literal values as the web replay. All data is
synthetic and offline.
