# Program lifecycle, copies and set types

[Back to the iPhone guide](../README.md)

These sections record the scope and checks for each implementation step.
See [current coverage](../../docs/specs/iphone-personal-coverage.md) and
[the migration plan](../../docs/specs/iphone-plan.md) for follow-up work.

- [Offline program lineup (#121)](#offline-program-lineup-121)
- [Set types and the last set (#121)](#set-types-and-the-last-set-121)
- [Delete and restore a program (#121)](#delete-and-restore-a-program-121)
- [Program results and next draft (#121)](#program-results-and-next-draft-121)
- [Personal program copies (#121)](#personal-program-copies-121)
- [Draft programs (#121)](#draft-programs-121)

## Offline program lineup (#121)

Open **Programs** in the header or **Manage programs** below the workouts.
**New program** opens the [draft editor](#draft-programs-121) for
strength, cardio or mobility. **Keep inactive** and program file import
both leave the current selection alone. Pick an inactive program to make it current or queue it.
The review names the current and queued programs that will move to
inactive. Cancel keeps them in place. Queued programs can start now or
leave the queue. **End program** names the successor before confirmation.
Reopen an ended program as current when its type is free or as inactive
when another is current. Workouts and logged sets stay with each program.

With multiple types active, **By program** groups days under each program.
**Combined** shows planned days from each program's own current week,
unfinished first. **Up next** is computed independently for each type.
Switch back to **By program** to set up a day with no planned sets.
The view preference is saved in the existing account settings row. A
running workout takes precedence across relaunch, even when a different
program was activated more recently. Finish or discard it before changing
the lineup.

[ProgramSchedule](../WorkoutKit/Sources/WorkoutDomain/ProgramSchedule.swift)
follows the web state rules. Missing type means strength. A live state
takes precedence over legacy ending dates. Newest state wins within each
type or queue, with equal times broken by UTF-16 program ID. Older claims
read as inactive and the next transition writes that result. Drafts,
templates, removed programs and the hidden one-off program stay out of
the lineup. [ProgramLineup](../WorkoutKit/Sources/WorkoutStore/ProgramLineup.swift)
binds each review to its writer, owner, space, generation and revision.
The writer checks the schedule again, then commits the changed states,
pending versions and any reopen regeneration together. With multiple
live state records for one program, the last state ID in UTF-16 order
is authoritative, matching web lineup reads. The writer edits that exact
row even if the ID differs from the program ID. It preserves other
versions, creation time and unknown fields. When a new state would
overwrite another program’s row or an unowned tombstone, the writer
allocates a free ID. Exhausting eight attempts rolls back the transition.
No schema change.

```sh
swift test --package-path ios/WorkoutKit --filter 'ProgramScheduleTests|testLineup'
ios/scripts/verify.sh
```

[ProgramScheduleTests](../WorkoutKit/Tests/WorkoutDomainTests/ProgramScheduleTests.swift)
replays all 16 actions in the v2 `program-states` fixture in a dedicated
SQLite test. It checks the web projections, generated IDs, rejected repeat
completion, final rows and pending marks. The general parity registry
still defers these commands. [Store tests](../WorkoutKit/Tests/WorkoutKitTests/ProgramLineupTests.swift)
cover competing states, rollback on the last activation write, retry,
stale confirmations, space changes, legacy reopen, running workouts and
independent weeks and next days across reopen. The program file regression
compares both complete exports after an imported copy becomes current.
[Simulator journeys](../WorkoutGuyUITests/ProgramLineupTests.swift) use the
offline launch guard and separate synthetic databases.

The logger and SQLite writer check the exercises with visible plans for
the selected day and week. Both the next set and an explicitly selected
set require a fresh check at write time. A metric change can arrive while
the workout is running. If the day becomes unsupported, reload removes
weight entry and offers **Finish early** and **Discard workout**. Finishing
early keeps the logged sets and records skips without actual values.
The active-workout store test pulls a synthetic change and checks both
exits across reopen. The simulator changes the test database after the
screen read and checks the rejected tap, relaunch, finish and history.

The W3 swap and W4 clock fixtures include a mixed day with a timed plank.
Both now start through the normal workout command. W3 also logs the
weighted sets through the normal next and selected set APIs.

**Limits.** The type groups programs. The simulator runs timed cardio
alongside weighted strength. Changing type, adding cycles, editing tags
and undo for lineup transitions remain open.
Physical VoiceOver, large text and one-handed checks remain open.
Sign-in and signed-in restore stay disabled.

## Set types and the last set (#121)

In a program or a one-off, use **Last set** when creating an exercise.
On a program day, the last-set menu changes the prescription for every
week. The highest live set number gets it. **Normal** removes the plan.
Use the type menu beside the open set to override this one entry. The
picker leaves entered numbers alone. Only **Log set** saves the type.
**Skip set** stores no type and still displays the prescription. A completed
normal set stays normal even if the exercise has an AMRAP last set.

| Type | Available on | What changes |
| --- | --- | --- |
| Warm-up | Weighted, reps only, timed | Log only. Rests as usual. Excluded from work sets, top sets, volume and goals. |
| Drop set | Weighted | Counts as work. Excluded from goal checks, double progression and recommendations. |
| To failure | Weighted, reps only, timed | Counts as work and is judged against the goal. |
| AMRAP | Weighted, reps only | Goal reps are the minimum, shown with a plus. Counts as work and is judged. |

Warm-ups cannot be planned. Ramp ticks remain a separate local checklist.
Interval timers have no set-type picker. In **Workout order**, the pencil
on a completed set changes only the type. **Undo type change** restores
the previous type and affected goals without deleting the set or resetting
rest. This is the workout’s single undo slot. Sync, reload and the undo
action check which live log the logger displays for that slot. A newer
log under a different ID invalidates the type edit’s undo. Timestamp
ties use UTF-16 ID order. An older losing log leaves undo available.
See [workout corrections](workout-corrections.md) for editing finished
sets, [exercise history](exercise-history.md) for record announcements
and [files](files-settings.md) for CSV export.

A planned drop suppresses the preceding rest outside a superset. Opening
a drop suggests 80% of the previous numbered set’s actual load, falling
back to its effective goal, rounded down to the exercise increment.
Changing an open set’s type keeps the current numbers. **Add drop set**
stops rest and appends one weighted set to this week. Its opening type
survives relaunch and the log travels in program JSON. As with other
structure changes, appending replaces the previous undo opportunity.
The phone requires a completed exercise with a consistent count and
unique live set numbers. If removing a logged set left numbers 1 and 3,
the next drop is set 4 and the weekly count becomes 3. The archived
log stays in history. The next number must be at most 50.
Undoing the log or correcting an earlier set can make goal generation
remove and recreate the same numbered slot in one pass. For an open
drop in this workout, the store keeps the exact plan and pending version
through that pair of operations. A real reduction or swap can still
remove it. Reusing the ID with a new creation time does not inherit the
old drop suggestion.
An accepted interval result must be logged or discarded first. A live
phone session keeps its week editable through the final set. Web
regeneration can already freeze that week if every exercise is complete.
A type or numeric choice before logging is an editor draft and does not
survive process exit. Completed logs, plans and the running session do.

### Reproduce the set-type comparison

From the repository root with dependencies installed, use only synthetic data.

```sh
nvm use
export SET_TYPE_REPLAY_DIR="$(mktemp -d)"
swift test --package-path ios/WorkoutKit --filter SetTypes
pnpm exec vitest run --dir ios ios/scripts/set-types.test.ts
pnpm exec vitest run src/domain/{setTypes,goals,afterSet,stats,recommend,calendar}.test.ts src/db/{repo,stats,io,undo}.test.ts
```

The SQLite tests cover stale siblings, stale previous loads, plan changes,
corrections, rollback, retry, reopening, actual versus skipped types,
calendar work, counted sets and an independent copy through Files. A
collision with a foreign plan gives the new drop its own ID. The comparison
reads both the Swift export and the observations from the imported copy.
The web comparison creates its own program in fake IndexedDB, keeps
another exercise open during the drop, and compares live slots before
and after importing the Swift JSON. A 150 kg warm-up stays out of the
103 kg top set. The 80 kg drop contributes to 3,065 kg of volume.
Week two reaches 102.5 kg and the suggested start is 105.5 kg.
A second comparison runs web `removeSet`, `changeSetCount`, undo and
relogging against the SQLite case with a gap. After a 103 kg set, the
80 kg drop leaves the next goal at 102.5 kg. Web keeps the appended ID
in the mounted logger. The phone also checks creation time and preserves
the suggestion across relaunch. SQLite regressions exercise an interrupted
undo and retry, a sibling type edit, another drop at 62.5 kg, a collision
with a foreign plan, a real reduction, ID reuse and a quick swap.
The suite also pulls a 110 kg × 10 log over a 100 kg × 12 warm-up, reopens,
and verifies that a stale undo leaves actuals, goals and pending marks intact.
The simulator tests `testSetTypesWarmupAMRAPDropRetryAndRelaunch`
and `testSetTypesRepsAndTimeChoicesPreserveTypedValues` exercise
the real pickers, normal override, undo, failed-save retry, stored
weights, history and metric-specific choices.

## Delete and restore a program (#121)

In **Programs**, select a program and choose **Delete program**. With a
finished workout or any completed set, the app first explains the effect
on the calendar and progress. Cancel keeps everything visible. **End
program** keeps training visible after you stop using the program.
Skipped sets alone do not trigger confirmation. Deleting an untrained
program takes effect immediately.

- **Undo** is available for five seconds on the home screen, including
  after deleting the last program. A new edit or relaunch retires the
  offer. A retry of an undo you already tapped still checks the original
  deletion and destination.
- **Recently deleted** appears on the home screen and in **Programs**.
  It lists trained programs for 30 days from deletion, newest deletion
  first. Expand it and choose **Restore**. Equal names are numbered in
  list order for both sighted users and VoiceOver. The list refreshes
  on return to the app and checks expiry every minute. The writer checks
  the exact cutoff on every attempt. Expiry removes the listing only.
- Deletion hides training from the calendar, exercise history, program
  results and current week. Recovery brings back the old name, days,
  workouts, sets and progress. Only the program row changes. Its state
  remains attached to its original ID, even if another program now uses
  the name. Deleting a current program leaves its queued successor inactive
  while its parent is missing. On restore, the usual state rules apply.
  A newer current program can keep the recovered one inactive.

[ProgramRecovery](../WorkoutKit/Sources/WorkoutStore/ProgramRecovery.swift)
checks the writer, owner, space, generation, revision and running workout
or timer. The program, pending version, backup checks and refreshed
training screen share one SQLite transaction. The deletion date follows
the phone clock. The merge version advances past a clock-ahead or
fractional version so replaying an older file cannot undo the action.
A version outside the real one-hour backup window rolls the action back.

**Differences and limits.** Web uses the current timestamp directly and
its program undo can replay an earlier row. iPhone rejects stale reviews
and undo receipts, checks expiry at restore time and excludes incomplete
deletion markers. Drafts, templates and the hidden one-off container stay
outside these actions. This is anonymous personal recovery only. Client
and trainer permissions, sign-in, signed-in restore, the full web progress
dashboard and physical-device accessibility checks remain separate.

### Reproduce program recovery

With the project dependencies installed, run from the repository root.

```sh
export RECOVERY_REPLAY_DIR="$(mktemp -d)"
swift test --package-path ios/WorkoutKit --filter ProgramRecovery
pnpm exec vitest run --dir ios ios/scripts/program-recovery.test.ts
pnpm exec vitest run src/db/deletedProgram.test.ts src/db/recentlyDeleted.test.ts
```

[SQLite tests](../WorkoutKit/Tests/WorkoutKitTests/ProgramRecoveryTests.swift)
exercise confirmation, undo, expiry, state ownership, calendar and history,
lineup conflicts, cancellation, stale actions, storage failure and retry,
reopen, space isolation and repeated backup merges. The
[web comparison](../scripts/program-recovery.test.ts) starts from the same
synthetic input in IndexedDB. It compares five snapshots before and after
delete, undo, a second deletion and next-day recovery. It uses web
repository, calendar and stats reads, comparing portable log fields
without local sync bookkeeping. [Simulator tests](../WorkoutGuyUITests/ProgramLineupTests.swift)
exercise immediate deletion and undo, cancellation, the expired offer,
failed delete and restore with retry, duplicate names, progress, history
and relaunch.

## Program results and next draft (#121)

Open **Programs**, select a current, queued, inactive or ended program
and choose **Program results**. Finish or discard a running workout or
standalone timer first. The report uses the latest live log for each slot.
It compares actuals with the effective goal including manual changes.
AMRAP and failure sets count toward goals. Warm-ups and drop sets appear
separately. A skipped planned drop still counts as a drop. The percentage
uses judged completed sets. The planned total includes all visible slots.

The report groups lifts by day, including replaced exercises with history.
Deleted exercises stay out. Each lift shows its highest positive work weight
in the first and last weeks with such a weight. Top sets and their change
show “per side” when the exercise uses a weight per side. A log whose plan is gone
can still contribute to this comparison and to recommendations. Only
visible plans contribute to goal counts.

For an ended program choose **Start next program**. For 14 days, it's also on
the [Workout tab](navigation.md#shortcuts-on-the-workout-tab). Repeat its lasting
structure or select a saved template. Switching source resets the proposed
name and weights. Review each weighted lift, edit the number, enter zero
or clear the field to leave its starting weight unset. **Cancel** closes
the review without creating a draft. **Next: edit program** creates an
independent [editable draft](#draft-programs-121) with fresh goals, even
when there are no weighted lifts. All prior manual overrides, logs, current
selections and queue entries stay with their originals. Leave and resume
the draft after relaunch, then choose whether to make it current.

Suggestions match normalized exercise names in the finished program.
Both weight and rep counting must agree with the target. Explicit choices
take precedence, including an empty per-side setting. When the setting is
absent the exercise name and catalog supply the usual defaults. The review
explains which sets it excluded. If no compatible history remains, it shows
the original starting weight or leaves the field blank. It never halves
or doubles a weight to reconcile different ways of counting.

The most common working weight in the last usable week wins, breaking
ties toward the heavier weight. The target range and increment determine
whether to increase, repeat or lower it. A conversion notice appears only
when that week's summary includes a converted set. Skips, warm-ups, drops,
sets without reps and weights that round to zero do not contribute. A
changed review requires reselection. Copying uses the same transaction,
pending marks, backup limits and collision checks as
[personal copies](#personal-program-copies-121).

**Open web differences.** The web repository compares raw weights across
units and per-side settings. Raw fixture replay retains that behavior.
For a 40 kg total press at 12 reps with an 8–12 range and a 2.5 kg step,
web suggests 42.5 for a per-side target. The native draft excludes that
set. For compatible counting, iPhone applies the web history converter,
rounding to half kilograms or whole pounds. For example, 100 lb becomes
45.5 kg before adding a 2.5 kg increment. Web returns 102.5 for that kg
template. The web report also omits per-side weight labels. No web
runtime behavior changed.

### Reproduce the offline comparison

With project dependencies installed, run from the repository root.

```sh
export RESULT_REPLAY_DIR="$(mktemp -d)"
swift test --package-path ios/WorkoutKit --filter 'ProgramResults|NextProgram'
pnpm exec vitest run --dir ios ios/scripts/program-results.test.ts
```

- [Store tests](../WorkoutKit/Tests/WorkoutKitTests/ProgramResultsTests.swift)
  exercise all four metrics, skipped and special sets, replacement history,
  superseded logs, edited and cleared weights, an empty weight map, stale
  history and template changes, cross-connection rejection, cancellation
  after writes, rollback and retry, reopen and a full backup restore.
- [Web comparison](../scripts/program-results.test.ts) loads the pre-review
  synthetic rows in IndexedDB, renders the real web results component,
  checks repository recommendations and runs both web copies. It checks
  side compatibility and converted suggestions independently with `perSideOf`,
  `weightIn` and `recommendStartWeight`. Draft comparison normalizes generated
  IDs and timestamps. SQLite and web cases include both directions, mixed
  same-name history, prior-week and mixed-week units, edits and reopen.
- `testProgramResultsWeightAndRepCountingAfterRestore` restores a synthetic
  file and reopens it to check both top-set labels, the change, exclusion
  notices, the template fallback and a blank starting weight.
- `testProgramResultsNextDraftCancelRetryAndRelaunch` trains a week,
  checks the active and ended reports, cancels a repeat, edits a saved
  template suggestion, retries an injected storage failure, reopens the
  draft and starts the new program with the edited weight and zero logs.

This is an offline personal flow. Sign-in and signed-in restore stay
disabled. Physical VoiceOver, large text and device checks remain open.

## Personal program copies (#121)

Open **Programs** and select a current, queued, inactive or ended program.
**Duplicate** suggests the original name followed by “copy” and puts the
result under **Inactive**. **Save as template** suggests the original name.
Find the result in **New program → From a template** and give the new
draft its own name. Neither action switches the current program or changes
the queue. Save requires a nonblank name. The editor previews the saved
name if it exceeds the web limit of 200 UTF-16 units. If the cut would
split a surrogate pair, shorten the name before saving. **Go back** or
**Cancel** leaves the source alone.

[ProgramDrafts.swift](../WorkoutKit/Sources/WorkoutStore/ProgramDrafts.swift)
uses the same copy path for these actions and for starting from templates.
Days and lasting exercises receive fresh IDs. The replacement in a permanent
swap starts in week one. Temporary exercises and quick swaps stay behind,
including set-count reductions for weeks lent to quick swaps. Copies keep
library tags, program and exercise instructions, starting weights, per-side
settings, superset labels, timer prescriptions and applicable manual goals.
The goal generator starts at week one without logs or frozen weeks.
If multiple live manual goals map to the same exercise, week and set,
iPhone rejects the entire copy. The web copier can omit that set.
Workouts, logged results, workout notes and lineup state stay on the original.

Finish or discard any running workout or standalone timer first. The store
checks the reviewed connection, owner, space, generation and revision. It
inserts new slots without replacing existing records or taking over a live
log reference. The copy and its pending versions commit together after
checking phone backup limits. A stale review requires a fresh selection.
A failed write can be retried.

- [ProgramCopyTests](../WorkoutKit/Tests/WorkoutKitTests/ProgramCopyTests.swift)
  covers a trained source, all four metrics, both swap types, independent
  edits, backup restore, reopen, pending versions and preservation of the
  original history, queue and existing draft. It also exercises cancellation
  after writes, stale selection, wrong space, ID collisions, oversized rows
  and a simulated storage failure.
- `testProgramCopyTrainedDuplicateRetryAndTemplateRelaunch` trains one
  week, cancels a duplicate, retries a failed save, saves a template and
  restarts the app. It creates and activates a program from the saved
  template and checks the first set starts unlogged at the original weight.
- The [draft comparison below](#draft-programs-121) also builds a trained
  source in the web repository. Swift and web each duplicate it, save a
  template and start a draft from that template.

Template management, trainer assignment, physical VoiceOver and
large-text checks remain open.

## Draft programs (#121)

On an empty phone use **New program**. With a lineup, open **Programs**
and choose **New program**. Start from scratch (1–104 weeks, default 6)
or pick **From a template**. The built-in strength and cardio plan has
five days and six weeks. Saved templates come from **Save as template** or Files. **Next:
edit program** saves an independent draft on this phone.

- **Rename program** and **Save name**, add or remove a week at the
  end, add a day, or select a day to add exercises and edit first-week
  goals. **Leave draft** returns home. Open **New program** and choose
  **Continue** after relaunch. Same-named drafts are numbered with the
  most recently updated first. Training is unavailable on a draft.
- **Create program** uses the displayed choice. **Make current** starts
  selected as on web. Review any current and queued programs of that
  type before confirming their move to inactive. Other types, workouts
  and history stay in place. **Keep inactive** creates the program under
  **Inactive** without changing the lineup. The choice resets when you
  leave the editor. **Discard draft** requires confirmation and marks
  just the draft program deleted, as in web program deletion. There is
  no native undo for discard.
- [ProgramDrafts.swift](../WorkoutKit/Sources/WorkoutStore/ProgramDrafts.swift)
  copies lasting structure, notes, set counts and applicable manual goals
  into new program, day, exercise and plan IDs. Plans regenerate locally.
  Temporary swaps, training history and lineup state stay with the source.
  Extending a draft carries forward the previous week's explicit set counts.
  Shrinking removes the last week's plans through normal regeneration.
- Commands check the reviewed store, owner, space, generation and revision.
  Finish any workout or standalone run first. Each change and its pending
  versions commit together. Anonymous edits check the phone backup limits
  before commit. A full backup preserves drafts. Separate program file
  import strips the draft flag as before.
- A restored draft can have a later clock than this phone. Draft edits
  advance each replaced row's update time past its previous value, even
  for fractional dates. This includes changed set counts, manual and
  generated goals, removed or reused slots and displaced lineup states.
  The actual phone clock still sets the one-hour backup window. If the
  next version would exceed that limit, the entire edit rolls back.
  Check the clock or wait and try again. This rule applies to draft
  editing and completion. It does not change the general restore policy.

[ProgramDraftTests](../WorkoutKit/Tests/WorkoutKitTests/ProgramDraftTests.swift)
covers SQLite reopen and restore, independent copies, slot collisions,
ownership, stale reviews, oversized copies, rollback, retry, pending
versions and displacement with history. The offline simulator journey
`testProgramDraftScratchResumeInactiveTemplateAndDiscard` exercises the
two sources, relaunch, failed completion, retry and both confirmation
dialogs. Existing creation journeys also use the two-step editor.
`testProgramDraftDisplacementNumbersBothMatchingNames` checks that the
review and confirmation alert use the lineup's newest-first numbering
for same-named current and queued programs. The `testProgramDraftAhead`
tests reopen SQLite and replay backups from ten minutes ahead after
edits, shrinking, extending, both completion choices and discard. They
also exercise rollback and retry at the one-hour limit.

Run from the repository root with web dependencies installed.

```sh
export DRAFT_REPLAY_DIR="$(mktemp -d)"
swift test --package-path ios/WorkoutKit --filter 'ProgramCopy|ProgramDraft|ProgramSchedule|Lineup'
pnpm exec vitest run --dir ios ios/scripts/program-drafts.test.ts
ios/scripts/verify.sh
```

The [comparison](../scripts/program-drafts.test.ts) runs the web repository
against synthetic IndexedDB and checks four Swift backups. Two capture
the built-in and scratch journey before and after completion and discard.
The third compares an independently built saved template and its extended
copy, including a manual goal, per-week counts, a temporary exercise and
template metadata. The fourth compares all three copy destinations from
a trained source with mixed metrics, a permanent replacement and a quick
swap. The checks cover structure, deterministic
slot relationships, plan values and tombstones, and program states after
normalizing generated IDs and timestamps. The original has 582 live plans.
The five-week copy has 485.

**Limits.** Type is chosen at setup or inherited from the template.
Post-creation resizing remains open. Physical VoiceOver, large text and
device checks remain open. Sign-in and signed-in restore stay disabled.
