# Personal iPhone coverage · #121

First audited at `557ae3a` against [workout acceptance](iphone-workout.md) and [synthetic v2 fixtures](../../fixtures/parity/v2/manifest.json) from `b8ae2e6`. The open rows were checked again at `09bd19d` on December 30, 2026. Keep each difference open until it's implemented or the user has approved it [below](#differences-from-web).

## What's left

In the open rows further down, "on a phone" means the [real-phone checklist](iphone-cutover.md#real-phone-checklist). It has the steps and the expected results.

### Missing on iPhone

Nothing from the audit is still missing.

**Added since the audit:**

- Shortcuts on the Workout tab (#121): the week strip, **Log weight** and **Start next program** for 14 days after a program ends. See [Workout navigation](../../ios/docs/navigation.md#shortcuts-on-the-workout-tab). Web coverage is in [body.spec.ts](../../e2e/body.spec.ts). On iPhone, it's in `WeekWorkoutsTests`, `JustEndedProgramTests`, `WorkoutWeekTests` and `ProgramLineupTests.testFinishedProgramOffersTheNextOneFromTheWorkoutTab`.
- Client list extras (#122): sorting by who has been quiet longest, "doesn’t share check-ins", and opening a client from their card. See [Trainers and clients](../../ios/docs/trainer-client.md#in-the-app). Web coverage is in [clients.spec.ts](../../e2e/clients.spec.ts). On iPhone, it's in `CoachingRuleTests` and `CoachingTests`.
- What a refused change was, when the account last synced, and Undo after **Swap for today** and **Discard workout** while signed in (#120). See [Accounts and sync](../../ios/docs/auth-sync.md). On iPhone, it's in `RefusedChangeTests` and `SignedInUndoTests`.
- Backups, program files, sheets and CSV while signed in (#119). See [Signed-in files](../../ios/docs/phone-backups.md#signed-in-files-119).
- Deleting the account, with a backup offered first (#120). See [Deleting the account](../../ios/docs/auth-sync.md#deleting-the-account).

The shared exercise library and the other account features are tracked on #119 to #122.

### Differences from web

**Approved on December 30, 2026:**

- Program edits wait for **Save**. Web saves each change as you make it.
- Lowering the set count can't remove logged sets. Web can, by archiving the set's plan.
- Ending a workout early and deleting a workout ask first. Web does it right away and offers Undo.
- The app works without an account in version 1. Web builds with sync open on a sign-in page.

**Waiting for a decision under #123:**

| On iPhone | On the web | Suggestion |
| --- | --- | --- |
| During a workout you can't change programs, correct earlier sets, start a separate timer, back up, restore or switch spaces | All of these work during a workout | Keep for version 1. The one to revisit is switching spaces: a trainer can't look at a client while their own workout is running |
| Discarding a workout or draft, clearing a set and deleting a timer ask first | Right away, with Undo | Keep, like the approved ones |
| Opening an outside search from a how-to asks first | Opens it | Keep |
| Suggested weights for the next program convert between kg and lb, and leave out exercises counted differently per side | Compares the plain numbers, so 100 lb becomes 102.5 in a kg program | Keep, and fix web |
| Copying a program is refused if two goals set by hand exist for the same set | Copies it, and can leave that set out | Keep, and fix web |
| The warm-up summary counts only the steps you can see | Can count hidden ones too | Keep |
| You can add a drop set after the last set of the last day, until you finish | That week can already count as past | Keep |
| Plates have a **Save** button | Saves each change | Keep |
| Undo lasts five seconds, and stops working if anything else in the program changed | Undo can bring back an older version of a row | Keep |
| Spreadsheets with an impossible value, a repeated week or nothing in them are refused | Imports them | Keep |
| After a session ends, only the same account can sign in until its data is removed | Sets the data aside and lets another account in | Keep |
| A trainer assigns only from a space where they're the trainer, and saving an unchanged check-in does nothing | Assigns whatever program is open, and saves the check-in again | Keep |
| **Log weight** is hidden on the Workout tab while a trainer views a client | Shows it there, and logs the trainer's own weight | Keep. In a client's space it looks like the client's weight |

## Program editing and week navigation

The [offline editor](../../ios/docs/program-editing.md) covers program and
day names, type, notes, tags, week count, repeated cycles, day and exercise
order, removal and recovery. The editor stages changes until Save. The web
applies individual operations immediately. This difference is
[approved](#differences-from-web).

- [ProgramEditingTests](../../ios/WorkoutKit/Tests/WorkoutKitTests/ProgramEditingTests.swift)
  covers logged and unlogged plans, archived exercises, day recovery, stale
  reviews, type displacement, backup limits and failed transactions. The
  [web replay](../../ios/scripts/program-editing.test.ts) compares eight
  saved states from one synthetic backup.
- [ProgramWeekTests](../../ios/WorkoutKit/Tests/WorkoutDomainTests/ProgramWeekTests.swift)
  compares completion with the visible day rules. The [UI journeys](../../ios/WorkoutGuyUITests/ProgramEditingTests.swift)
  cover starting a future week, relaunch, cycle length, tags, retry,
  cancellation, ordering, notes and exercise recovery.
- Physical VoiceOver, drag reordering, narrow-screen keyboard use and
  multi-device edits still need device verification.

## Set types update

[Set types and the last set](../../ios/docs/programs.md#set-types-and-the-last-set-121)
covers the offline picker, the normal override, planned and appended drops,
logged warm-ups, rest, corrections and one-step undo. A finished normal log
wins over the plan. Skips carry no type. Weighted sessions now appear in
exercise history with top load and volume. The [web comparison](../../ios/scripts/set-types.test.ts)
uses a second open exercise, as the web journey does, and checks that a
drop follows the highest live number after a logged middle set is removed.
The open drop keeps its identity, suggested weight and default type through
undo, sibling corrections and relaunch. Reducing the count or swapping
the open set still removes it. SQLite tests cover rollback and retry,
and prevent a stale type undo from superseding a newer log for the same
slot after sync or relaunch. The phone also allows appending a drop while
the final day is still running after all sets are logged. The web repository
can already treat that week as past.

## Program recovery update

[Personal program recovery](../../ios/docs/programs.md#delete-and-restore-a-program-121)
changes only the anonymous program row. The existing calendar, history and
lineup reads hide deleted training and recover it with the same IDs.
Undo lasts five seconds. A trained program stays recoverable for 30 days
from deletion. Drafts, templates and one-offs remain separate. Native
actions reject stale revisions and use increasing
merge versions on a slow phone clock. The web repository uses wall time
directly. See the [independent replay](../../ios/scripts/program-recovery.test.ts)
for the five matching checkpoints on synchronized clocks.

## Program results and next draft update

The [offline results flow](../../ios/docs/programs.md#program-results-and-next-draft-121)
shows mixed-metric goal counts and top-set changes for current, queued,
inactive and ended programs. From an ended program, repeat it or choose a
saved template, review the proposed weights and continue in the draft editor.
Manual goals and logs remain with the source. Activation is a separate choice.

- `ProgramResultsTests` covers SQLite history, archived lifts, latest logs,
  zero, cleared and fallback weights, changed inputs, rollback, retry,
  cancellation, reopen, backup restore and lineup isolation.
- `testProgramResultsNextDraftCancelRetryAndRelaunch` checks cancellation,
  retry and the first unlogged set in a new program on the simulator.
- [Synthetic web comparison](../../ios/scripts/program-results.test.ts)
  compares rendered results, recommendations and both generated drafts.
  Native suggestions check effective weight and rep counting with the
  same explicit and inferred settings as web `perSideOf`. They apply
  `weightIn` before the target increment and disclose conversions only
  for the contributing week. Web `recommendationsFor` and raw fixture
  replay compare unconverted numbers across counting conventions.
- `testProgramResultsWeightAndRepCountingAfterRestore` checks both
  per-side top sets and their change, excluded history and original or
  blank template weights. The web report omits the per-side qualifier.
  These web differences, physical VoiceOver and large text remain open.

## Personal program copies update

The [offline copy actions](../../ios/docs/programs.md#personal-program-copies-121)
cover **Duplicate** and **Save as template** for a trained program.
Duplicates start inactive. The template picker can create a new draft from
a saved result after relaunch. The original keeps its workouts and logs.

- `ProgramCopyTests` exercises SQLite rollback, retry, cancellation,
  stale selection, backup limits and restore, mixed metrics, both swap
  types, lineup isolation, original history and independent edits.
- `testProgramCopyTrainedDuplicateRetryAndTemplateRelaunch` exercises
  naming, cancellation, retry and a new week-one workout on the simulator.
- [Web comparison](../../ios/scripts/program-drafts.test.ts) checks the
  duplicate, saved template and draft against independent web repository
  operations. It compares structure, settings, override and generated
  values and checks that training records and state stay out of copies.

## New program update

The native [draft editor](../../ios/docs/programs.md#draft-programs-121) covers the
offline `new-program` journey. Start from scratch or copy a built-in or
saved template. Rename, resize and edit days before creation. Leave and
continue a saved draft after relaunch, discard with confirmation, or
create it as current or inactive. The phone asks before displacing the
current program and its queued successor.

- `ProgramDraftTests` uses SQLite to check backup and restore, saved
  template isolation, preserved training and pending versions, workout
  guards, stale reviews, collisions and rollback. Replays after reopening
  cover fast source clocks, fractional dates and removed and reused plan
  slots. The real phone clock bounds the backup window even on retry.
- `testProgramDraftScratchResumeInactiveTemplateAndDiscard` exercises
  both creation choices, cancellation, failed writes and retry in the
  simulator. `testProgramDraftDisplacementNumbersBothMatchingNames`
  checks the lineup, review and confirmation alert with duplicate names.
  [Synthetic comparison](../../ios/scripts/program-drafts.test.ts) uses
  real web creation, copy, resize and delete commands to compare both
  built-in and saved template journeys with Swift phone backups.
- Physical VoiceOver and large text remain open.

## Plates and warm-ups update

[Native loading and ramp instructions](../../ios/docs/equipment-and-timers.md#plates-and-warm-ups-121)
cover the first four gym-floor journeys. Account settings save both units
explicitly. Weighted exercises support automatic and explicit bars. The
logger follows weight changes and offers nearest loads and a temporary
bar preview. The local session keeps warm-up ticks across exercise changes
and relaunch until finish or discard. Ticks produce no set logs.
The native summary excludes checked steps hidden by a shorter ramp,
correcting the web overcount. Expanding the ramp restores those checks.
Leaving a checkpointed interval result via **Go to** requires explicit
discard. [Store tests](../../ios/WorkoutKit/Tests/WorkoutKitTests/IntervalSetTests.swift)
cover stale retries, rollback and exact slot identity.

[SQLite tests](../../ios/WorkoutKit/Tests/WorkoutKitTests/GymFloorTests.swift)
cover account isolation, pending writes, rollback, stale edits, mixed days
and progression. The [web comparison](../../ios/scripts/gym-floor.test.ts)
checks 14 equipment decisions, 132 load and ramp cases, account settings,
exercise load fields and Files round trips with synthetic data.

## Standalone timer update

[Standalone timers](../../ios/docs/equipment-and-timers.md#standalone-timers-121) support
quick starts, trial runs, named saves, list, edit, confirmed delete,
undo, rerun and a shared countdown setting outside workouts. The run
reopens from an owner-specific local checkpoint. Only saved templates
and settings travel in Files backups.

- [SQLite tests](../../ios/WorkoutKit/Tests/WorkoutKitTests/StandaloneTimerTests.swift)
  check injected time, interruption, stale actions and pending versions,
  rollback, migration, owner isolation and separate workout state.
  The [web comparison](../../ios/scripts/standalone-timers.test.ts)
  uses independent account writes and a web backup round trip.
- Simulator journeys exercise paused and expired runs across relaunch,
  retry, deletion and undo, a mixed build, cancellation and rerun.
  Three more journeys check the hidden rest, raw trial name, stale
  save and trial, and explicit copy after a conflicting edit.
  SQLite tests check recovery scope and loss of authority. The
  [forget test](../../ios/WorkoutKit/Tests/WorkoutKitTests/LifecycleTests.swift)
  checks private run removal and anonymous isolation across reopen.
  Hardware cue delivery, interruption, VoiceOver, large text and
  second-phone sync remain open. Sign-in remains disabled.

## In-workout interval update

[Timer exercises](../../ios/docs/equipment-and-timers.md#in-workout-intervals-121) run offline
on mixed days and one-offs. Finishing a timer fills a draft only after
confirmation. Logging or skipping is separate.

- [IntervalSetTests](../../ios/WorkoutKit/Tests/WorkoutKitTests/IntervalSetTests.swift)
  check countdown, clock jumps, pauses, phase skipping, early end, relaunch,
  stale actions, wrong space, rollback and retry, set identity, one-off
  copies and history. The [web comparison](../../ios/scripts/interval-sets.test.ts)
  checks Tabata, repeated EMOM, AMRAP and mixed HIIT timelines and results,
  independent native creation, web import and both files back on web.
  Five scripts run through SQLite and the production React runner in
  offline Chromium. They include a paused skip, early stop, round counting
  and the difference between delayed wake and delayed acceptance. A
  checkpoint rollback and reopen test verifies the frozen result before logging.
- The simulator journeys check AMRAP extras across note edits, retry and
  history, Tabata reps across workout pause and resume, timer relaunch
  and undo, and foreground EMOM expiry without automatic logging.
  `testIntervalLateWakeDiscardAndDelayedAcceptance` checks the original
  draft on discard and a frozen finish after relaunch. Physical
  device interruption and accessibility checks remain open.

## Timed set update

[Timed sets](../../ios/docs/equipment-and-timers.md#timed-sets-121) cover offline time goals
and actuals in seconds. The set stopwatch fills the field on stop. Only
explicit logging or skipping commits. The workout clock and rest remain
independent.

- **Rule and store** · [TimedSetTests](../../ios/WorkoutKit/Tests/WorkoutKitTests/TimedSetTests.swift)
  covers injected countdown and elapsed time, one-shot cues, mixed
  supersets, one-offs, import, editable and generated goals, zero, skip,
  history, stale submissions, wrong space, undo and failed writes across
  reopen. The store compares the planned last-set type again on next
  and selected writes, including retry after a sibling addition, removal
  or edit. Missed countdown ticks test the first-second boundary and a
  15-second jump with a single goal cue. The [web comparison](../../ios/scripts/reps-only.test.ts)
  checks separate phone creation and web import against the real web
  repository, including ten slots and five logs on each path.
- **UI** · `testTimedSetStopFillRetryUndoAndRelaunch` checks per-side
  seconds, pause, goal reached without completion, a seven-second fill
  replacing a one-second goal, retry, relaunch, countdown cancellation
  with a typed draft and undo. `testTimedSetHistoryKeepsBilateralSuggestionNeutralForPerSideGoal`
  checks explicit logging while timing, a fresh next timer and a neutral
  historical suggestion for a new per-side goal. `testTimedSetStaleLastSetRefreshesDraft`
  checks recovery after a sibling disappears. `testCombinedProgramsKeepIndependentWeeksAndRunningWorkout`
  runs weighted strength and timed cardio. `testMetricChangeAfterReadRefreshesAndAllowsExitAcrossReopen`
  covers a stale submission and safe exit after a change to interval.
- **Remaining** · Test physical cues, interruptions, accessibility
  and full history separately.

## Reps-only logging update

[Native #121 coverage and replay instructions](../../ios/docs/equipment-and-timers.md#reps-only-workouts-121)
supplement the original inventory below. The offline phone can create and
log reps-only and mixed days, activate an imported mixed program, repeat a
one-off, swap and give back sets, propagate and reset reps goals, and show
exercise history and last/best goal suggestions. A change during training leaves finish early
and discard available.

- **Store** · [RepsOnlyTests](../../ios/WorkoutKit/Tests/WorkoutKitTests/RepsOnlyTests.swift)
  checks both directions of a metric change, next and selected sets, rollback,
  retry, reopen, zero, skip, supersets, rest, planned failure, history and
  missing loads. The [synthetic web comparison](../../ios/scripts/reps-only.test.ts)
  uses ExerciseForm defaults, goals, logging, validators, stats and program
  files. It checks the web-seeded round trip (eight slots, four logs) and
  a separately created native superset (ten slots, five logs). It compares
  a legacy one-off repeat with preserved load metadata and weightless
  actuals. History cases cover same-name mixed metrics in both orders,
  matching and mismatched aliases, archived exercises, latest logs and
  last/best suggestions when the newest exercise has no completed sets.
- **UI** · `testMixedRepsOnlyRetryUndoAndHistory` covers a mixed superset,
  a failed write, retry, relaunch, undo, skip, history and goal reset.
  `testRepsOnlyOneOffAndRepeat` repeats a finished one-off after relaunch.
  `testRepsOnlySharedHistoryFillsRepsWithoutWeight` checks a shared weighted
  and reps-only history, applies its best count to a per-side goal
  without relabeling historical reps and logs after relaunch.
- **Remaining** · Test imported mixed programs through the system picker on a
  phone. Check VoiceOver and large text when logging set types and reviewing
  mixed histories. See [Workout corrections](#workout-corrections) for edits
  to earlier logs.

## Workout corrections

During a workout, use the logger to [correct or clear a set](../../ios/docs/workout-corrections.md).
Afterward, edits are available from the program week and from exercise history
in Progress. Reopen an ended program before changing its history.

The one-tap swap uses the last working weight only when the metric and
per-side conventions match. The workout note editor shows the previous
note. The manual goal editor offers the last and best compatible results.

Undo lasts five seconds and checks the entire program before restoring the
changed rows. A competing log with a different ID or a change to another
planned set blocks Undo without overwriting newer work. Relaunching keeps
the saved result and closes the offer.

- **Rule** · [CorrectionRuleTests](../../ios/WorkoutKit/Tests/WorkoutDomainTests/CorrectionRuleTests.swift)
  checks set counts, actuals and types, per-side choices, earlier notes,
  last and best results, compatible swap weights and searches for past exercises.
- **Store** · [WorkoutStoreTests](../../ios/WorkoutKit/Tests/WorkoutKitTests/WorkoutCorrectionTests.swift)
  checks edits, clears, replacements, rollback and relaunch. The Undo cases
  cover a new winning log after an edit, a competing log after a clear,
  restoring duplicate logs in order on a slow clock and a changed plan slot.
  [Interval tests](../../ios/WorkoutKit/Tests/WorkoutKitTests/IntervalSetTests.swift)
  also protect an accepted timer result while correcting another set.
  [Signed-in Undo tests](../../ios/WorkoutKit/Tests/WorkoutKitTests/SignedInUndoTests.swift)
  cover a swap and a discard before and after they were sent, a second device,
  a client in a trainer's space, a superset and a change that arrived in between.
- **UI** · [WorkoutCorrectionTests](../../ios/WorkoutGuyUITests/WorkoutCorrectionTests.swift)
  covers nine journeys, including a failed save and retry, correcting an
  interval from Progress after relaunch, keeping the search filter while
  editing and filling a manual goal only after selecting a suggestion.
- **Evidence** · The [web replay](../../ios/scripts/workout-corrections.test.ts)
  checks seven cases independently of Swift. Both Gaius passes for
  [#198](https://github.com/aparke15/workouts/pull/198) included the native
  tests. The [visual checks](../../ios/VisualTests/workout_correction.sh)
  covered six screens in dark and light appearances at two text sizes.
  On iOS 27.3, all 24 [approved images](../../ios/docs/offline-training.md#reference-checks)
  matched repeat captures and all 24 states passed unfiltered accessibility
  audits. The [manifest](../../ios/VisualTests/TrainingReferences/manifest.json)
  records the capture and review revisions separately.
- **Differences** · To reduce set count, the web can archive a logged set's
  plan. The iPhone removes only open sets. It also asks for confirmation
  before an early finish or workout deletion. Both differences are
  [approved](#differences-from-web).
- **Remaining** · Check VoiceOver, large text and the Undo notice on a
  physical phone. Repeat competing edits with a live web peer under #120.

## Reading the evidence

- All 36 [Playwright files](../../e2e/) appear below by stem. The personal matrix uses 21 distinct files, including mixed trainer journeys. The other 15 are routed below. Repeated files count once. The matrix records partial evidence. The metric updates above add focused tests.
- Package cells name [XCTest](../../ios/WorkoutKit/Tests/) methods. **Rule** checks calculations or fixture outcomes. **Store** exercises persisted commands. **UI** links to [training journeys](../../ios/WorkoutGuyUITests/TrainingTests.swift) and related suites such as [LibraryTests](../../ios/WorkoutGuyUITests/LibraryTests.swift). A dash means no matching evidence identified. The two [HomeTests](../../ios/WorkoutGuyUITests/HomeTests.swift) check launch and HTTP requests only.
- Both [workout corrections](#workout-corrections) test files are named `WorkoutCorrectionTests.swift`. The SQLite methods extend `WorkoutStoreTests`. The UI suite is `WorkoutCorrectionTests`.
- **Replay** means `ParityTests.testReplayV2` with the named case. Check [Registry.deferred](../../ios/WorkoutKit/Tests/WorkoutDomainTests/Registry.swift) before crediting an operation. For example, `program-states` and `program-regeneration` have no replayed action steps there. The [web fixture map](../../scripts/parity/journeys.ts) alone proves no native journey. Counts are inventory, not pass rates.

## #118 workout foundation

| Web journey | Package evidence | UI evidence | Still needed |
| --- | --- | --- | --- |
| W1 · `log-workout`, `superset` | Store `TrainingStoreTests.testSupersetRoundUndoFailureAndRetry`, `TrainingStoreTests.testRecommendationAndNextGoalsFromStoredSets`, `WorkoutStoreTests.testDiskFullRollsBackRoundAndRetryCommitsOnce`, `WorkoutStoreTests.testCorrectionEditsAndClearsAWorkoutSetThenUndoes`, `WorkoutStoreTests.testCorrectionAddsAWorkoutSetForThisWeekOnly` | `testOfflineRoundRetryReopenAndUndo`, `testGoalPickerZeroRepsAndCorrectedFinish`, `WorkoutCorrectionTests.testCorrectWorkoutSetAddSetAndUndoEarlyFinish` | Check the next goals on a phone ([1.3](iphone-cutover.md#13-log-a-round-undo-and-force-quit-w1) has the expected values). |
| W2 · pause, rest, resume during `log-workout`, `superset` | Store `TrainingStoreTests.testW2PauseRestAndFinishAcrossSpaces`, `WorkoutStoreTests.testLegacyW2RestExpirySurvivesFailureRewindReopenAndReplacement` | `testPauseRestFailureBackgroundAndProcessRelaunch`, `testForegroundExpiryThenRelaunchWithEarlierClock`, `testDeliveredRestAndRewoundPausedFinishAcrossRelaunch` | Injected time and delivery leave real lock, termination and notification behavior open. |
| W3 · `gym-floor`, `superset` | Store `WorkoutEditTests.testSwapGiveBackDiscard`, `SupersetSwapTests.testSecondMemberThenUnevenChainWithSkip`, `WorkoutStoreTests.testCorrectionUndoesTodaySwapWithoutMovingTheCompletedSet`, `WorkoutStoreTests.testCorrectionUndoDiscardRestoresNotesAndLoggedSetsAcrossRetryAndReopen` | `testSwapGiveBackRetryAndDiscard`, `testQuickSwapKeepsSupersetRounds`, `WorkoutCorrectionTests.testOneTapSwapCarriesLastWeightThenUndoes`, `WorkoutCorrectionTests.testUndoTodaySwapThenDiscardPreservesTheSameWorkout` | Verify trainer visibility under #122. Check [Give back](../../src/db/swap.ts) separately from immediate Undo. Give back requires an unlogged replacement. |
| W3 · `one-off` | Store `WorkoutEditTests.testOneOffDays`, `SupersetSwapTests.testOneOffVisiblePairRollbackUnlinkAndCopy` | `testDiscardOneOffAfterRelaunch`, `testLinkVisibleOneOffPairAndRepeat` | Check on a phone that the finished one-off is on the calendar and that a repeat has no copied note ([1.5](iphone-cutover.md#15-a-one-off-workout-w3)). No UI test covers either. Check trainer receipt under #122. |
| W4 · `edit-workout`, `log-workout` | Store `WorkoutHistoryTests.testFinishTwiceMidnightEditDelete`, `WorkoutHistoryTests.testSpringGapAndFallFold`, `WorkoutStoreTests.testCorrectionUndoesAnEarlyFinishByReopeningTheWorkout`, `WorkoutStoreTests.testCorrectionUndoEarlyFinishAfterFixingAnOverlongClock`, `WorkoutStoreTests.testCorrectionUndoesAWorkoutDeletion` | `testFinishEarlyEditAndDeleteAcrossMidnight`, `testFinishEarlyThroughDaylightSavingChanges`, `testHistoryPickerKeepsOpeningZoneAcrossMidnight`, `WorkoutCorrectionTests.testCorrectWorkoutSetAddSetAndUndoEarlyFinish`, `WorkoutCorrectionTests.testCorrectCompletedSetFromWeekAndUndoDeletion` | Undo also reopens a workout after correcting an overlong duration. Check the notice and corrected time on a phone. The extra confirmation before early finish or deletion is [approved](#differences-from-web). |
| `gym-floor` · plates and warm-up ramp | `RuleTests.testPlateTiesNearestLoadsAndWarmups`, `GymFloorTests.swift` | `testGymFloorSettingsRetryAndRelaunch`, `testGymFloorPlateLineNearestPreviewAndSettings`, `testGymFloorKilogramExerciseOverride`, `testGymFloorWarmupNavigationResumeAndWorkOnly`, `testGymFloorWarmupCountsOnlyVisibleSteps`, `testGymFloorIntervalDepartureCancelRetryAndRelaunch` | Verify VoiceOver, large text and second-phone settings sync on hardware. |
| `timers` · standalone and in workout | `RuleTests.testIntervalBoundariesAndFinalRest`, `IntervalSetTests` and `StandaloneTimerTests.swift` above | `testStandaloneTimerQuickPauseSaveEditDeleteUndoAndRerun`, `testStandaloneTimerBuildHIITAndCancelEdit`, `testStandaloneTimerHiddenRestAndTrial`, `testStandaloneTimerNewTrialKeepsRawNameAndRestAcrossRelaunch`, `testStandaloneTimerStaleSaveAndStart`, `testIntervalAMRAPCountRelaunchFillRetryAndHistory`, `testIntervalTabataPauseSkipEndAndUndo`, `testIntervalEMOMForegroundExpiryDoesNotLog`, `testIntervalLateWakeDiscardAndDelayedAcceptance` | Check lock, interruptions, recovery and cue delivery on hardware. |

## #121 personal journeys

### Sign-out, account ownership and offline startup

- [x] #238 The [web sign-out test](../../e2e/switch.spec.ts) delays a client page across a sign-out in another tab. Native has one app process. [ReplicationTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/ReplicationTests.swift) rejects late pages after a space change or revocation. In [AccountServiceTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/AccountServiceTests.swift), `testAccountSignOutThenOtherAccountShowsNoPreviousRows` checks that the next account opens without the old records.
- [x] #240 The [browser](../../e2e/body.spec.ts) sets aside unsent private records for the original user when a session ends elsewhere. The iPhone locks that user's database. `testAccountRevocationLocksButKeepsUnsentEditsForTheSameOwner` refuses a different user, then syncs a pending edit after the original user returns. `testAccountAdoptsLocalProgramsAndLogsOnceBesideTheAccountsOwn` covers adoption of local training before the first sign-in. The browser's local owner and recovery keys do not belong in a backup.
- [x] #241 The [web startup checks](../../e2e/refused.spec.ts) cover an expired session offline and a delayed refusal. On iPhone, `testAccountExpiryKeepsTrainingOpenAndRenewsInPlace` covers an open session. After relaunch, [OfflineAccountTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/OfflineAccountTests.swift) opens the same space offline, keeps every set across another relaunch and sends them once the server confirms the session and membership ([ADR 0013](../adr/0013-the-iphone-opens-a-signed-in-space-offline.md)).
- [x] #242 In [AccountServiceTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/AccountServiceTests.swift), `testAccountUnsentWorkoutSurvivesRevocationAnotherLoginAndFailedRetry` exercises a personal workout and a client workout whose trainer also belongs to the space. The original owner must sign back in before either can upload. `testAccountRevocationBeforeSpaceSelectionLeavesLocalTrainingForItsFirstOwner` covers a relaunch before the first space loads. Both use a synthetic account service.
- [ ] Before enabling live sign-in under #120, repeat sign-out with a delayed page, a network failure after logging, a revoked session with an unsent personal or client workout and an expired offline relaunch using disposable accounts on two devices. Verify the original account can recover its edits and that no other account can read or upload them. See [6.7](iphone-cutover.md#67-the-session-ends-somewhere-else) and [6.8](iphone-cutover.md#68-sign-out-and-switch-accounts) in the phone checklist.

For #244, the [web recovery cases](../../src/sync/spaceLifecycle.test.ts) cover training set aside for the original user and a late acknowledgement arriving after a newer edit. Web can open a second account while keeping those records locally. The iPhone refuses the second account until the owner returns or explicitly removes the local data. Test recovery for both personal and shared spaces, including work logged before the first space loads. Browser-specific recovery keys must stay out of sync and exported files.

The [web privacy notice](../../src/legal/privacy.html) updated in #245 describes records kept on a shared device. Review the iPhone's own removal and recovery wording before enabling sign-in. #248 and #246 only changed tests and CI.

For #249, the [web backup test](../../src/sync/backup.test.ts) changes a record and deletes another between pages in a space that is not open. Only the latest versions belong in that section. Signed in, the iPhone reads the same pages: `testBackupReadsPagesOnceAndKeepsAnEditSentMeanwhile` in [SignedInFilesTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/SignedInFilesTests.swift) covers this scenario. Signed out it exports a local SQLite snapshot. [PhoneBackupTests.swift](../../ios/WorkoutKit/Tests/WorkoutDomainTests/PhoneBackupTests.swift) covers exported deletion markers in `testAllKindsAndTombstones`. [RoleRestoreTests.swift](../../ios/WorkoutKit/Tests/WorkoutDomainTests/RoleRestoreTests.swift) exercises section selection in `testRoleServerSelectsOnlyMatchingClientSectionAndOptionalAccount`. The [round trip](../../ios/docs/phone-backups.md#web-to-iphone-to-web) carries deleted and changed records through both apps twice.

For #250, the [web sign-in journey](../../e2e/loading-space.spec.ts) opens the sync screen while a new phone waits for its spaces. The app must keep showing that it is loading until it knows which programs to show. On iPhone, `AccountModel.gatesTraining` keeps training closed while a signed-in account has no training scope. In [AccountServiceTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/AccountServiceTests.swift), `testAccountFirstLoadInterruptedOfflineStaysHiddenThenSettles` checks that a partial download stays hidden across relaunch and that the program appears after recovery. Under #120, open Account and return to Workout while space discovery is delayed. Check for a brief empty-program screen during sign-in and switching. The store test alone cannot rule out that visual glitch.

### Web changes through 39c0d4f

- [x] #209 Training assignments survive a partial failure or a lost response. In [CoachingJourneyTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/Coaching/CoachingJourneyTests.swift), `testPartialAssignmentRetryLeavesTheSuccessfulClientUntouched` and `testARetryAfterALostReplySendsNoSecondCopy` exercise the native retry path. Verify with separate hosted test identities under #122.
- [x] #223 [DeviceCopyHistoryTests.swift](../../ios/WorkoutKit/Tests/WorkoutDomainTests/DeviceCopyHistoryTests.swift) compares Progress and Calendar against [web examples](../../scripts/ios-library/device-copy.test.ts) for training kept in two programs. Each program keeps its own records. Shared training counts once across programs.
- [ReplicationTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/ReplicationTests.swift) exercises interrupted uploads of a device copy and edits during the upload. A newly copied program follows its records. A later edit follows the normal program order on the next round. Checking against a hosted web peer remains open under #120.
- [x] #223 When choosing goals can't settle a first load, the [web](../../e2e/keep-both-copies.spec.ts) and the [iPhone](../../ios/docs/account-recovery.md#keeping-both-copies) keep this device's version as a separate program. The `testAccountGoalReviewKeepBoth…` tests in [AccountServiceTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/AccountServiceTests.swift) cover an interrupted upload, a second phone, a stale review and a workout in progress.
- [x] #218 Leaving refuses while an edit is waiting, on web and iPhone. In [SessionCoachingTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/Coaching/SessionCoachingTests.swift), `testDepartureWaitsForUnsentEditsAndNoneCanBeAddedAfterIt` covers a log made during departure, and `testDepartureLostReplyIsAskedAgainOnce` and `testDepartureWaitsThroughRelaunchForItsAnswer` a lost reply. See [the server contract](../../ios/docs/trainer-client.md#leaving-and-deleting-when-signed-in). Verify with hosted test identities under #122.
- [ ] #219 The browser lock is web-specific. The [native transport](../../ios/WorkoutKit/Sources/WorkoutSync/LiveSync.swift) has a 30-second request timeout. Exercise a stalled connection, retry and a late reply under #120 before enabling live sync.

### Web changes through 91e7f4a

- [x] #175 Web Locks coordinate browser tabs. They do not apply to the single-process iPhone app. The native equivalent serializes access to the same store across handles. Cross-process access remains outside this scope.
- [x] #175 Account and space changes invalidate stale work. In [LifecycleTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/LifecycleTests.swift), `testLifecycleSwitchRechecksEditsAndStaleRestoreAcrossRoundTrip` covers switching away and back, `testLifecycleStaleMembershipAndDestructiveRepliesCannotClearNextAccount` protects a successor account, and `testLifecycleLateClientPageCannotReachPersonalSpaceDuringOrAfterLoading` checks isolation.
- [ ] #175 The web [space identity token](../../src/db/db.ts) treats missing legacy role and personal fields as trainer and false before comparison. Filling those defaults must preserve the destination. A real identity change invalidates the run and queues another sync. Swift does not read the browser marker. Every sync reads the memberships again. `testAccountConflictingPeerEditsSettleByRecordTime` syncs twice with the same membership and keeps the space open. Real changes are covered by `testAccountClientRoleAndMembershipRemoval`, `testSwitchSpacesToARevokedSpaceStaysAndRefreshesTheList`, `testSessionMembershipLossAndRestoredGoalGates` and `testSessionInitialMembershipRechecksConcurrentAnonymousWork`. Repeat both on the hosted service under #120.
- [x] #176 The web [goal comparison](../../src/ui/components/GoalReview.tsx) serves both backup restore and first-load sync. The iPhone Files flow already offers both choices. [BackupTests.swift](../../ios/WorkoutGuyUITests/BackupTests.swift) covers cancellation, stale review, retry, relaunch, one choice per week and unsafe comparisons in its five `testGoalReview` journeys.
- [ ] #176 Signed-in review works against the synthetic server. `AccountSyncTests.testRestoredGoalsCancelRelaunchRefreshAndFinishSync` covers cancellation, relaunch, a stale review and both logged sets. The `testAccountGoalReview` package tests also cover each choice, a second synthetic device, offline retry and token renewal. The S4 package covers both choices and stale decisions in [RestoredGoalTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/RestoredGoalTests.swift) with `testRestoredGoalChooseEitherSideAfterReopenAndCommitFailure` and `testRestoredGoalStaleAndIncompatibleReviewNeverAuthorizesMerge`. Verify convergence with a second device on the hosted service under #120 before enabling live accounts ([6.9](iphone-cutover.md#69-the-same-goal-changed-in-two-places)).
- [x] #177 Local lineup transitions update the greatest live state ID in UTF-16 order for each program, regardless of timestamp. [ProgramLineupTests.swift](../../ios/WorkoutKit/Tests/WorkoutKitTests/ProgramLineupTests.swift) covers newer lower keys and higher tombstones in `testLineupTidyUsesEffectiveStateIDAndLeavesDuplicatesAlone` and foreign ownership in `testLineupCanonicalKeyCollisionCannotOverwriteUnrelatedRecords`.
- [ ] #177 The [web assignment test](../../scripts/ios-library/assignment-order.test.ts) and [CoachingRuleTests.testAssignmentAndOverviewUseTheSameLiveStateKeysInBothOrders](../../ios/WorkoutKit/Tests/WorkoutKitTests/Coaching/CoachingRuleTests.swift) use [one shared client history](../../ios/WorkoutKit/Tests/WorkoutKitTests/AccountCases/assignment-order.json). Check the overview and the exact rows written for activation, queue replacement and an inactive copy in both delivery orders. The case includes a deleted higher key, a newer edit on a lower key, UTF-16 ordering and a key owned by an ended program. Under #122, repeat on a disposable service with trainer and client devices before enabling live accounts ([7.2](iphone-cutover.md#72-assign-a-program-three-ways)).

### Web additions through de6ab03

The web tests provide reference behavior for these iPhone checks.

- [x] #162 — Built-in program and workout templates. The [catalog comparison](../../ios/scripts/builtin-templates.test.ts) checks that both apps offer the same templates. [Package tests](../../ios/WorkoutKit/Tests/WorkoutKitTests/BuiltinTemplateTests.swift) start every program and workout and cover starting weights, rollback, repeats and mobility beside strength. [UI tests](../../ios/WorkoutGuyUITests/BuiltinTemplateTests.swift) cover filters, creating with a weight and a one-off from a template.
- [x] #164 — The [week picker](../../ios/WorkoutGuy/ProgramWeekPicker.swift) supports earlier and later weeks, direct selection and return to the current week. `testProgramWeekGridLargeTextAndLongPlan` covers 104 weeks on iPhone SE at Accessibility 1. `testWeekSelectionStartsTheViewedWeekAndKeepsActualProgress` checks that starting and relaunching a different week preserves actual progress.
- [x] #165 and #166 offline flow. [WorkoutSkipTests](../../ios/WorkoutGuyUITests/WorkoutSkipTests.swift) covers skipping from individual and combined views, Undo, week advancement, unskipping, training after relaunch and keeping an imported set when skipping the rest. Undo expires with the in-memory receipt. A fully skipped workout can still be reopened until a later week has logs.
- [ ] #120 Live peer verification remains open ([6.5](iphone-cutover.md#65-changes-on-the-phone-and-the-web)). [SQLite tests](../../ios/WorkoutKit/Tests/WorkoutKitTests/WorkoutSkipTests.swift) use synthetic peer logs and check stale actions, duplicate skips, preserved actuals, pending versions and rollback. The [web comparison](../../ios/scripts/skip-workout.test.ts) checks 13 observations against the same rules as [the web journey](../../e2e/skip-workout.spec.ts). This independent replay runs separately from the v2 parity manifest.
- [x] Phase 40 (#136, #137, #149, #150, #152, #153) — The [offline player](../../ios/docs/demo-player.md) bundles all 807 demos, and its native check compares 4,878 poses with the web viewer. Playback, heat and Reduce Motion on a phone are in [3.6](iphone-cutover.md#36-motion-contrast-and-color) and [3.7](iphone-cutover.md#37-charts-and-demos-by-hand).

**Lineup update after the static audit.** The [offline program lineup](../../ios/docs/programs.md#offline-program-lineup-121)
now has its own SQLite replay of all 16 `program-states` actions. It checks the final records and pending marks separately from the general parity registry. The original counts above describe the audit, before this addition.

| Web journey | Package evidence | UI evidence | Still needed |
| --- | --- | --- | --- |
| `new-program`, `several-programs` | Store `ProgramScheduleTests.testProgramStatesV2`, `testLineupIndependentProgressSessionAndViewAcrossReopen`, `testLineupDisplacementRollbackStaleReviewAndHandoff`, `testLineupImportedActivationPreservesBothCompleteFiles` | `ProgramLineupTests` covers opt-in activation, confirmed displacement, queue and end, grouped and combined views, independent weeks, and offline relaunch. Strength uses weighted sets and cardio uses a timed jog. | Draft, resume, discard and resize are covered above. Verify physical accessibility and offline use. |
| `delete-program`, `restore-program` | `ProgramRecoveryTests` checks trained and untrained rows, 30-day cutoff, pending marks, clock-ahead replay, stale selection, scope, rollback and reopen. Web comparison covers calendar, logs, progress and queue. | `ProgramLineupTests.testProgramRecovery*` covers confirmation, cancellation, Undo, retry, duplicate names, History and recovery after expiry and relaunch. | Check role restrictions separately, physical VoiceOver and the full Progress dashboard. |
| `per-side` | Replay `per-side-sets`, `CorrectionRuleTests.testPerSideChoiceKeepsOnlyMeaningfulSides`, `WorkoutStoreTests.testCorrectionStoresAnExplicitPerSideChoice` | `WorkoutCorrectionTests.testWeekSetsSidesAndPermanentReplacement` | Check the spoken units in the editor, logger and mixed-history comparisons on a phone. |
| `set-types` | Domain replay and [SQLite tests](../../ios/WorkoutKit/Tests/WorkoutKitTests/SetTypeTests.swift) cover reports, progression, recommendations, rest and JSON replay. See `WorkoutStoreTests.testCorrectionEditsAndClearsACompletedSetOutsideAWorkout` and `WorkoutStoreTests.testCorrectionProtectsAcceptedIntervalOnAnotherSetAcrossReopen` | `testSetTypesWarmupAMRAPDropRetryAndRelaunch`, `testSetTypesRepsAndTimeChoicesPreserveTypedValues`, `WorkoutCorrectionTests.testCorrectIntervalInWorkoutThenFromProgressAfterRelaunch` | Check a corrected set type in Progress and a CSV export on a phone. Timed intervals have no set type. |
| `notes` | Store `WorkoutEditTests.testLastOpenSetsChainRollbackRetryCancellationAndStaleActions` edits a workout note. `WorkoutStoreTests.testCorrectionFindsTheEarlierNote` checks the previous note. | `testSwapGiveBackRetryAndDiscard` saves, displays and discards a note | Check reopen, edit, clear and exercise/week isolation on a phone. Keep exercise cues, client workout notes and coach replies distinct. Verify permissions and sync with #122. |
| `library`, `howto`, `gym-floor` | Rule `ExerciseLibraryTests.testBundledCatalogIsTheWebCatalog`, `testKeysAndExactNamesMatchWeb`, `testSearchMatchesWeb`, `testSwapSuggestionsMatchWeb`, `testCuesAsNotesMatchWeb`, `testNameFieldKeepsFreeTextAndOffersProperNames`, `testGuidancePrefersTheExercisesOwnNotes` against web answers from `pnpm ios:library`. History suggestions use `CorrectionRuleTests.testDoneBeforeSearchesNewestFirst`, `CorrectionRuleTests.testHistoryFillsLastAndBestWithConventions` and `CorrectionRuleTests.testOneTapSwapUsesOnlyCompatibleLastWorkWeight` | `LibraryTests.testSuggestionsCuesCustomNamesAndCancel`, `testSwapSuggestionsCancelCustomNameAndOfflineCues`, `WorkoutCorrectionTests.testOneTapSwapCarriesLastWeightThenUndoes`. [GuideTests](../../ios/WorkoutGuyUITests/GuideTests.swift) covers the logger draft, cancelling external search and playback from Progress. | Check the [offline library](../../ios/docs/training.md#offline-exercise-library-121), past names, swap suggestions, Undo and the [guide sheet](../../ios/docs/guides.md) with VoiceOver and large text on a phone. Shared exercises and suggestions: `SharedLibraryTests` in both package test targets and the UI target. Approving them stays on the web. |
| `history`, `log-workout`, `timers` | `ExerciseProgressTests` and the [web replay](../../ios/scripts/exercise-progress.test.ts) cover session grouping, converted loads, volume, estimated 1RM, rounds, holds and records. SQLite `ExerciseRecordTests.swift` checks local days, competing logs and undo. | [ExerciseProgressUITests](../../ios/WorkoutGuyUITests/ExerciseProgressTests.swift) covers [history](../../ios/docs/exercise-history.md) search, filtering, chart navigation, live records and retained drafts alongside the existing timed and reps-only journeys. | Check VoiceOver, live announcements and chart scrubbing on a phone. File export is tracked separately. |
| `body-map`, `local/new-week` | `MuscleTests` replays web winners, all 19 groups, half-sets, bands, unclassified names and local days. `testMuscleMapReopenAndDeletedProgram` uses SQLite. | `MuscleMapTests` exercises both figures, mirrored taps, rows, chips, history, week navigation and day rollover while open. [Pinned captures and audits](../../ios/docs/muscle-map.md) include both appearances and large text. | Check VoiceOver and real midnight on a phone. Shared exercises count with their own muscles (`SharedLibraryTests`). |
| Weekly Progress · #194 | Web week buckets, streak, DST, rounding and SQLite reopen in `WeeklyProgressTests` and `testWeeklyProgressArchivedExerciseAndDeletedProgramAcrossReopen` | [Weekly evidence and reproduction](../../ios/docs/weekly-progress.md) covers the selectable twelve weeks, current totals, unequal duration bars, empty state, 16 approved images and unfiltered audits. | Check VoiceOver and rollover on a phone. |
| `body` · measurements | `BodyTrendTests` replays web account writes, mixed units, daylight saving and 30-day change. `BodyStoreTests.swift` covers validation, replacement, rollback, account isolation, backup and stale actions. | [Body measurements](../../ios/docs/body-measurements.md) covers dated weight and body fat, retry, undo, deletion, conversion, chart selection and relaunch. | Check on-device VoiceOver. Sync (#120) and opt-in sharing (#122) remain separate. |
| Workout editing and completed sets | The [correction tests](#workout-corrections) cover winner changes, week scope, replacement, rollback and Undo. | `WorkoutCorrectionTests.testCorrectionRetryKeepsTheSheetAndCommitsOnce`, `WorkoutCorrectionTests.testCorrectionFromProgressKeepsSearchAndInvalidatesObsoleteRetry`, `WorkoutCorrectionTests.testCorrectionHistoryFillsOnlyOnSelectionInManualGoal` | Check the [limits on correcting sets and Undo](../../ios/docs/workout-corrections.md#differences-from-the-web) in live use. |
| XLSX and sets CSV | `FilesSettingsTests` compares web fixtures, checks import limits and reopens SQLite. `testSetsExportReadsOnlyTheShownSpaceAndSkipsEmptyHistories` checks ownership. | [FilesSettingsTests](../../ios/WorkoutGuyUITests/FilesSettingsTests.swift) reviews and imports a workbook, retries preferences and tests damaged files. | Verify real Files providers and CSV display in a spreadsheet viewer on a phone. |
| Account preferences | `AccountPreferenceTests.swift`, `ThemeSettingsTests.swift` and `StandaloneTimerTests.swift` check field ownership, failed saves, faster-clock restores and preserved settings. The new `testCountdownAndWorkoutViewShareTheTimersAndWorkoutTabFields` checks rollback and stale writes across screens. | `testThemeAndUnitSurviveTogetherAndSeedNewExercise` checks units, the calendar mark and a chosen theme after relaunch. [FilesSettingsTests](../../ios/WorkoutGuyUITests/FilesSettingsTests.swift) adds `testNewExercisesFollowTheChosenUnit`, `testCountdownAndWorkoutViewMatchTimersAndPersist` and `testCombinedWorkoutTabFollowsAccountBothWays`. | Run the new SQLite and three UI tests on Gaius and review the [four preference captures](../../ios/docs/files-settings.md#countdown-and-workout-layout-comparison). Verify equipment, timer and account settings across two devices under #120. |
| Presets and custom themes | `ThemePaletteTests` checks the web presets, derived colors and readability. | [ThemeJourneyTests](../../ios/WorkoutGuyUITests/ThemeJourneyTests.swift) covers system appearance, custom colors, contrast limits, cancellation, retry and large text. The [visual checks](../../ios/docs/offline-training.md#reference-checks) include 12 approved theme captures. | Check VoiceOver, system appearance changes and higher contrast on a phone. |

## Reachable paths without a dedicated personal e2e scenario

Inspect [web screens](../../src/ui/screens/) and [components](../../src/ui/components/) alongside the [native views](../../ios/WorkoutGuy/). Add paired rule/store and UI tests for these gaps.

- **Program scheduling and editing** — The lineup and offline editor cover program changes and schedule structure. The [exercise editor](../../ios/docs/workout-corrections.md) can replace an exercise permanently or change set counts for a single week or all weeks from that point forward. `WorkoutStoreTests.testCorrectionChangesSetsForOneWeekOrLaterWeeks` and `WorkoutStoreTests.testCorrectionReplacesAnExerciseFromTheNextOpenWeek` cover both. **Edit bar and weight** changes the bar, unit and starting weight during a workout (`WorkoutStoreTests.testGymFloorOverrideRecomputesAndRejectsStaleLoadOrTick`). [Editing an exercise](../../ios/docs/program-editing.md#edit-an-exercise) covers every field from the program, a draft and **Edit program** (`ProgramEditingTests`). `testExerciseEditLeavesTheRowsWebLeaves` compares the rows with web. `testLineupDisplacementRollbackStaleReviewAndHandoff` ends one program, starts the next and keeps the earlier training. It doesn't check regenerated goals across that step.
- **Templates and reports** — NewProgram, ProgramResults and NextProgram expose built-in and saved templates, duplication, reports and recommended starting weights for a new draft. Native tests cover personal duplication, saving and reusing a template and starting the next draft from results. Cross-unit and per-side matching remain under review above.
- **Files** — The [native import and export paths](../../ios/docs/files-settings.md) use the existing program review and ID remapping for JSON and XLSX. See the file checks above and `program-export-import` for JSON. Verify provider cancellation and the share sheet with synthetic files on a phone.
- **Scope checks** — Set types include changing the failure tag at log time. No separate RPE/RIR entry control was found. Clarify the effort requirement in the acceptance spec before claiming coverage. Weekly check-ins are client-only in [checkIn](../../src/ui/checkIn.tsx), exercised by `trainer` under #122.

Other suites remain open in their owning slices. **#119** covers `backup` and `restore`. `BackupTests.testReminderAfterThirtyDaysLaterAndBackup` follows `local/nudge`, and `BackupReminderTests` checks which times count and what a sign-out keeps. **#120** covers `google`, `iphone-verification`, `keep-both-copies`, `loading-space`, `refused`, `switch`, `sync`. **#119** and **#120** share `local/goal-review`. **#122** covers `assign`, `clients`, `trainer`. **#123** covers `local/update` through an installed upgrade retaining pending edits.

## Verification and release evidence

From the repository root, list sources with `git ls-files 'e2e/*.spec.ts' 'ios/*Tests.swift'` and methods (including extensions in `DiskFullTests.swift` and `TrainingRecoveryTests.swift`) with `rg 'func test' ios/WorkoutKit/Tests ios/WorkoutGuyUITests`. For runtime checks use `nvm use`, `pnpm install --frozen-lockfile`, `pnpm parity:check`, `pnpm e2e` with local synthetic services and [ios/scripts/verify.sh](../../ios/scripts/verify.sh) on a Mac with Xcode. This desktop audit ran no runtime suites.

**Physical evidence outstanding.** The [real-phone checklist](iphone-cutover.md#real-phone-checklist) covers all of this in eight sittings. On a small supported iPhone run W1–W4 signed out in airplane mode. Lock and terminate during pause and rest, reopen in the originating space, check eight active minutes for W2, clamped expiry, one real alert when allowed and usable recovery when denied. Repeat for in-workout intervals. Test one-handed decimal entry in comma and point locales, keyboard dismissal, rapid double taps, VoiceOver order and announcements, large text, reduced motion and cues without color or sound. Record device, OS, revision, journey and result. Inaccessible logging or recovery blocks release.
