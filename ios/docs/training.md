# Offline workouts and recovery

[Back to the iPhone guide](../README.md)

These sections record the scope and checks for each implementation step.
See [current coverage](../../docs/specs/iphone-personal-coverage.md) and
[the migration plan](../../docs/specs/iphone-plan.md) for follow-up work.

- [W1 offline workout](#w1-offline-workout)
- [W2 pause and rest recovery](#w2-pause-and-rest-recovery)
- [W3 quick swaps, one-off workouts and discard](#w3-quick-swaps-one-off-workouts-and-discard)
- [Offline exercise library (#121)](#offline-exercise-library-121)
- [W4 finish early and history](#w4-finish-early-and-history)

## W1 offline workout

Create a program, add days, then add exercises to a day in the order
you want to train. Choose **Superset with next** between adjacent exercises.
**Set manual goal** opens with the effective weight, reps and propagation
choice for the selected set. Switching sets loads that set’s values. A weighted goal
requires positive reps when specified. Enter zero actual reps to record a
failed attempt at a weight. This counts as a logged set.
Each saved set advances to the next exercise. Scroll down for workout
order, suggested starting weights and next week's goals. Undo remains available
after relaunch. Finish is available once all sets for that day are logged.
For an unfinished day, see **Finish early** below.

The workout logger supports one level of undo for both metrics. The workout in progress carries a local undo sequence. The undo
row saves the logged set, its plan, and the before and after values of
plans changed by regeneration. Undo soft-deletes the log, restores those
plans and regenerates in one transaction. A failed save preserves the previous snapshot and entered values.
Retry uses the original plan ID. A late second submission for a completed set
cannot advance another set. After a successful log, the next Log set or
Finish workout button is disabled for half a second so a double tap cannot
submit a new plan in the same position. The input fields remain editable.

**Finishing after a long interruption.** Exactly seven active days is valid.
If the timer exceeds seven days, Finish workout asks how many whole minutes
were spent training (0–10,080). No duration is suggested or silently capped.
The proposed finish keeps the original start and the time Finish workout
was tapped. Save and finish validates the corrected active duration with
`WorkoutTimes` and records the edit time at confirmation. It never rewrites
the logs. Cancel or termination drops the proposal, leaving the workout in
progress and its undo intact. The next finish tap proposes a new end time.

If a clock change puts the finish before the start, the correction sheet
explains that confirming will set the start to the finish tap minus the
entered duration. The original set logs keep their timestamps.

Run `ios/scripts/verify.sh` for these synthetic tests on Gaius.

- `TrainingStoreTests.testSupersetRoundUndoFailureAndRetry` drives the v2
  `w1-superset-round-undo-retry` actions through SQLite. It checks ordering,
  goals, completion, after-set decisions, ID draws, the first-round checkpoint,
  rollback and the final space records and pending keys after finishing.
- `TrainingStoreTests.testRecommendationAndNextGoalsFromStoredSets` seeds
  `recommendations-next-goals` from its initial rows, logs both weeks and
  compares next goals and recommendations. It omits PR awards and program copies.
- `WorkoutStoreTests.testSessionWriteFailureRollsBackBumpAndUndoThenRetryOnce`
  uses a SQLite trigger on the final session write. The existing
  `testDiskFullRollsBackRoundAndRetryCommitsOnce` separately exercises SQLITE_FULL.
- `TrainingTests.testOfflineRoundRetryReopenAndUndo` creates a program through
  the UI with a fresh UUID-scoped database. Debug-only `-failFirstLog` throws
  inside the transaction after logging. The test retries, terminates, reopens,
  undoes, logs different actuals and reopens again. This injection does not
  fill the simulator disk. It also double-taps Log set with the undo row
  already visible, checks the button position, and repeats through the last set.
  It compares the offset from Undo across relaunch and scrolling, then
  checks absolute position within one point during repeated logging.
- `TrainingTests.testGoalPickerZeroRepsAndCorrectedFinish` edits a propagated
  goal, switches sets, records zero reps and reopens eight days later. It
  cancels a correction, confirms another and checks the next week on relaunch.
  The Debug clock override requires a UUID-scoped UI test database.
- `TrainingRecoveryTests.swift` covers the seven-day boundary, correction
  validation, timestamps and exactly-once finish, zero reps, undo after a
  rolled-back log, stale undo and matching record IDs in different spaces.

These store tests supplement the domain replay counts below. They use the same
fixture files. A physical device run with airplane mode enabled and Wi-Fi off
is still needed.

## W2 pause and rest recovery

Use **Pause workout** to freeze both clocks. Logging and skipping are
disabled until **Resume workout**. Finishing a fully logged day while
paused normally uses the pause instant as its end. If the clock moved
back before that instant, Finish workout asks for active minutes. For
example, after starting at 10:00 and pausing at 10:03, a finish tap at
10:02 proposes 10:02 as the end. Confirming three active minutes sets
the start to 09:59. Cancel keeps the paused workout. A retry of the
confirmation keeps the original finish tap. Logged sets retain their
timestamps. Rest counts as active time unless paused. **Dismiss rest**
clears only the countdown. Neither expiry nor the last set finishes a
workout.

Set rest to 0–3,600 seconds when adding an exercise (default 90).
Logging or skipping uses the pre-write day and the same after-set rules
as web. Adjacent superset members share the longest rest, once per round,
including uneven rounds. No rest starts mid-round, before a planned drop
outside a superset, after the last set of the day or for a zero-rest
exercise. The domain preserves rest on an edit. Editing logged sets is
outside this UI slice. Undo cancels the rest from the undone set.

The local session stores an optional rest label, sequence and absolute
deadline in milliseconds. W1 sessions lack this field and decode with
no rest. SQLite commits it with the log, regenerated plans and undo.
Pause uses the saved pause instant to freeze the remaining time. Resume
moves the deadline by the pause duration. The countdown rounds up to
whole seconds and clamps at zero.

When the foreground countdown reaches zero, or launch or activation
finds a passed deadline, the app saves a completion flag once in the
local session. There are no SQLite writes per tick. Older W2 JSON
without the flag still decodes. **Rest complete** survives a backward
clock change and relaunch until dismissal, undo or another set.
The store checks the owner, space, visit generation and running rest
(including its sequence and deadline) before accepting an expiry.
A pause cancels the pending request and freezes the clock at the tap.
It retains the rest identity and any matching delivery, including on a
cold launch. Paused wall time cannot cause expiry. A delivery captured
before or during the pause write can still complete that exact rest.
The app drains observations that arrived during a write after it commits.
Resume waits for outstanding delivery reads and checks again before
changing the deadline. It saves any observed expiry in the same transaction
as resume. On rollback the old deadline and delivery evidence survive for
retry. A stale response cannot affect another rest or owner.
A failed expiry write retains the observation in memory and suppresses
rescheduling. Retry, reactivation or the next workout action can commit
it even if the clock has moved back. The offline app still exposes only
the anonymous local space. [Accounts and sync](auth-sync.md) covers signed-in spaces.

**Enable rest alerts** requests local notification permission. A denial
leaves the visible timer available. A single generic, nonrepeating request
uses the rest sequence and deadline to detect an already pending alert.
On launch, foreground entry and committed changes the app reads permission
even during pause. Only a running rest can schedule an alert. A matching
notification still visible in Notification Center proves delivery even
if the clock now precedes the deadline. The app completes that rest
without scheduling it again. Pausing, undoing, dismissing, replacing or
finishing cancels the old request.

**The end of a rest with the app open.** The phone beeps three times, vibrates
three times and VoiceOver says "Rest complete". The sound mixes with music and
silent mode mutes it. The vibration also works in silent mode, unless haptics
are turned off in Settings. iOS shows no banner for an app that is in front, so
the two never come together. `RestAlerts` decides when to give the cue and
`RestCue` plays it.

- It comes once for each rest. A retry of a failed save, activation or a
  relaunch never repeats it.
- A rest whose deadline passed before the app came to the front gets no cue.
  The alert covers that one. Control Center or a call on top doesn't count as
  leaving the app.
- There is none while the workout is paused, after **Dismiss rest**, or for a
  rest that a notification already completed.

The countdown stays at the top of the screen when the header scrolls away. It
has no buttons, so it stays one line high at every text size and leaves room for
a pinned **Log set** at the bottom. In landscape it doesn't appear.

**−15 sec** and **+15 sec** follow web's `adjustRest`. They show while the rest
is counting down, with no upper limit. Taking off more than is left ends the
rest now, with its cue. The new deadline is saved in the session, so it survives
a force-quit, and it replaces the pending alert. A deadline that passes between
the tap and the commit gives no cue.

Notification Center runs outside SQLite. Termination between commit and
scheduling or cancellation may leave a missed or stale alert. iOS does
not provide a complete delivery history. An alert already opened,
dismissed or removed may be absent from both pending and delivered lists.
If no expiry was saved and the clock was rewound before the next
observation, the app cannot distinguish that case from a request never
scheduled. Another alert is possible then. Termination before a failed
expiry write can be retried also loses the in-memory observation.

Run `ios/scripts/verify.sh` from the repository root. The tests use
synthetic records and the same v2 reference revision as W1.

- `RestAlertTests` checks when the cue comes: once in front of the person,
  not after leaving, closing, pausing, dismissing or a delivered alert. A
  simulator can't show the sound or the vibration. Check 2.8 of the
  [real-phone checklist](../../docs/specs/iphone-cutover.md#real-phone-checklist)
  covers those.
- `RestAlertTests.testAdjustedRestMovesTheAlertAndSurvivesRelaunchAndAFailedSave`
  and `TrainingTests.testAdjustRestAcrossPauseAndRelaunch` check ±15 seconds.

- `TrainingStoreTests.testW2PauseRestAndFinishAcrossSpaces` seeds
  `w2-workout-timing-pause-resume`, reopens during rest and pause, checks
  repeated taps, space isolation and expiry, then compares the first
  finished workout row. Start at 10:00, pause at 10:03, resume at 10:05
  and finish at 10:10 gives 480,000 active milliseconds. This test
  explicitly skips open plans before finishing.
- `RestTests` covers drop sets, uneven supersets, skip, edit, no rest,
  expiry and request decisions for denied, pending, replaced and expired
  alerts. The W1 fixture also checks the persisted first-round deadline.
- `WorkoutStoreTests.testRestMutationRollbackRetryAndStaleCancel` aborts
  the SQLite session write during pause, resume, dismissal, skip and undo,
  then reopens and retries. `testW1SessionDecodesAndFinishesWhilePaused`
  checks older JSON and the paused finish timestamps.
  `testPausedRestBelongsToTheOriginalOwnerAndSpace` reopens the same
  space ID under a second owner before returning to the first.
- `TrainingTests.testPauseRestFailureBackgroundAndProcessRelaunch` uses
  the UUID-scoped Debug clock. It checks a simulated denial, injected
  pause failure and retry, Home and reactivation, process termination
  during rest and pause, expiry, dismissal, skip, undo and explicit finish.
  It rewinds the clock and reopens after expiry.
- `RestAlertTests` uses the app's coordinator with a controllable
  notification center. It suspends permission, pending and delivered
  reads, reorders responses around pause, undo and replacement, and checks
  request order, delivery, foreground expiry and late submission failures.
- `WorkoutStoreTests.testLegacyW2RestExpirySurvivesFailureRewindReopenAndReplacement`
  checks the old session layout, SQLite rollback, retry, the single
  version bump and isolation from a newer rest.
  `testStaleDeadlineAfterResumeIsIgnored` covers stale deadlines.
- The gated `RestAlertTests` use the production coordinator with SQLite.
  One holds delivery across pause and into a failed resume. Another
  delivers after the pause write captures its inputs. Both check retry,
  reopen and zero duplicate submissions. A paused launch without delivery
  waits through two minutes of simulated wall time and schedules only the
  original 30 seconds left. A separate test invalidates an old visit
  while its delivery response is suspended.
  `testRewoundPausedFinishCancelReopenFailedConfirmationAndRetry` checks
  exact times, log preservation and a single saved workout.
- `TrainingTests.testForegroundExpiryThenRelaunchWithEarlierClock`
  lets a three-second rest reach zero using the live simulator clock,
  then reopens with a fixed time before the log.
- `TrainingTests.testDeliveredRestAndRewoundPausedFinishAcrossRelaunch`
  injects a matching delivered notification before the deadline, then
  reopens without it. It cancels a corrected finish, reopens, fails the
  confirmation once, retries and checks the next week after relaunch.
  UI tests replace only the notification center, leaving simulator
  permissions unchanged.

On a physical iPhone with Wi-Fi off in airplane mode, still test locking
and unlocking during rest and pause. Repeat across termination, grant
and deny notifications, verify delivery once while locked and check
cancellation near the deadline. Simulator tests do not establish sound,
Focus behavior, actual lock-screen delivery or power-loss durability.

## W3 quick swaps, one-off workouts and discard

Choose **Swap for today** beside the next exercise. Enter a replacement name
and optionally a starting weight. The workout shows the planned name and
open count. Only open sets in this week move. Logged sets keep their
exercise, the replacement has its own logs, and recommendations still
use the planned exercise's history by name. **Give back** returns the
sets before the replacement has any logs, including skips. If its only
log is still undoable, **Undo last set** makes Give back available again.
Swapping an unlogged replacement renames it. Swapping after logging on
it creates another replacement with the same planned identity.

A quick swap keeps the planned exercise’s turn in each superset round.
For example, log A1 and B1, then swap A for X. The next sets are X1, B2,
X2 and B3. There is no rest after X1 or X2. B2 starts the group’s longest
rest and B3 ends the day without rest. The labels and rest names still
include every visible exercise, as in the web logger. The local workout
saves the next exercise from `afterSet` alongside rest and undo. Reopening
follows that choice. Undo restores the previous choice. When a destination
is absent or has no open sets, the logger uses the first open set in round
order. The display never renumbers stored plans or logs.

Superset buttons send both visible exercise IDs. The store rechecks the
day, week, adjacency and link state inside the write. It applies the web
`linkToNext` rule to `sortedExercisesFor` for that week. This deliberately
narrows the web database helper’s all-week list to match what the phone
shows. A fully swapped exercise or an earlier week’s replacement cannot
intercept the tap. A repeated one-off copies the visible group with a
fresh superset ID.

A day's notes appear under the workout's title, two lines until tapped.
A one-off from a template shows the template's guidance there.

**Log set** is on screen whenever a workout opens. At accessibility text
sizes it's pinned to the bottom, above the keyboard, and **Skip set** stays
in the list. At other sizes it stays beside **Skip set** unless the row
ends below the screen, as on a small phone or in landscape. It's then
pinned for the rest of the workout. See
[set controls](controls.md#keeping-log-set-on-screen).

Use **Workout options** (ellipsis) to add an exercise just for today,
write a workout note for the next exercise or choose **Discard workout**.
**Keep workout** cancels. Confirming removes sets and notes created on
this day and week since the start, including skipped sets. An older note
keeps its latest text. Swaps unwind newest first and exercises added just
for this workout disappear. As on web, this cutoff uses creation times,
so a manual clock change can affect which records qualify. Discard saves
no finished workout.

**Start one-off workout** is available with or without an active program.
Start blank, add exercises, or start like a recent one-off. Copies use new
superset IDs and the heaviest completed non-warm-up weights. Discard removes
the entire day and its exercises from the hidden one-offs program. The
active program stays selected.

The store checks the owner, space, visit and local workout revision when
applying an edit or confirmation. Older sessions fall back to their undo
sequence if present. A structural edit retires the old undo and preserves
the rest deadline. Regeneration keeps the workout week editable while
moving the last open sets, even if removing them briefly makes the day
look complete. Discard clears undo and the workout in progress in the same
transaction as tombstones, regenerated goals and pending marks. Set plans
of removed exercises remain stored but hidden, as on web. The notification
coordinator retires rest alerts after a successful discard.

Run `ios/scripts/verify.sh` for these synthetic checks.

- `WorkoutEditTests.testSwapGiveBackDiscard` and `testOneOffDays` load
  the v2 initial rows and reopen SQLite for all 32 and 16 actions in
  `w3-quick-swap-give-back-discard` and `one-off-days`. They check ID
  draws, day views, logs, recent one-offs, calendar and the complete final
  rows and pending lists (76 and 25). The two expected refusals check
  rejection, not localized error wording. Store replays supplement the
  domain-only counts below. They exercise permanent swap, loose logs,
  selected sets and explicit early skips at the store layer.
- `SupersetSwapTests` checks both positions, chained swaps, uneven rounds,
  skips, rest labels and deadlines, navigation after a selected set, undo,
  reopen, wrong pairs, rollback, later weeks and copied one-offs.
  `TrainingTests.testQuickSwapKeepsSupersetRounds` checks the next set and
  rest through undo, relaunch and a later week’s unlink and relink.
  `TrainingTests.testLinkVisibleOneOffPairAndRepeat` swaps all remaining
  sets of the second exercise, links and unlinks its replacement, then
  trains the copied superset after relaunch.
- `WorkoutEditTests.testLastOpenSetsChainRollbackRetryCancellationAndStaleActions`
  covers a failed swap, retry, chained replacements, earlier logs and
  notes, recommendations, cancellation before commit and stale actions
  across workouts and spaces. `testUndoReplacementLogBeforeGivingBack`
  reopens before undo and checks the restored next plan.
- `RestAlertTests.testDiscardRetiresUndoAndRestOnlyAfterCommit` checks
  rollback, retry, pending deletion marks and notification cancellation.
- `TrainingTests.testSwapGiveBackRetryAndDiscard` enters the workout
  through SwiftUI, cancels and retries a swap, gives back, logs on a new
  replacement, finishes, then cancels and retries discard on a separate
  workout. `testDiscardOneOffAfterRelaunch` discards a paused one-off and
  checks the chooser after relaunch. Debug-only `-failFirstSwap` and
  `-failFirstDiscard` throw before commit in UUID-scoped test databases.

## Offline exercise library (#121)

The add-exercise and **Swap for today** forms suggest names from the web's
built-in catalog. It ships inside the app, so it works signed out in
airplane mode. Signed in, the [shared library](#shared-exercise-library)
is searched with it. A name is still any text. The library never renames an
exercise, changes how it is logged or saves anything by itself.

- **Add exercise.** Type part of a name, an alias such as "rdl" or several
  words in any order. Up to five suggestions appear under the field. Tapping
  one fills in its name. Names you have logged before come first, under
  **Done before**, signed in or not. They match any metric, and picking one
  also selects how you logged it. A name listed there isn't repeated in the
  suggestions. Once the text is a library name, the form shows
  what it works and its **Coaching cues**. **Use coaching cues** copies them
  into **Notes** when the notes are empty. It is not offered over notes you
  have written. Suggestions cover every metric. Picking one also selects
  how it is logged. A new metric gets its own range. Rest and progression
  follow unless you changed them.
- **Swap for today.** Before you type, up to five **Similar exercises** to
  the planned one appear, ranked as on web. Typing searches exercises logged
  the same way, or all of them when you swap a timer. Choosing one fills
  in the name. Add a starting weight if you want one, then **Save swap**. Any other name still works. As on web, a
  replacement starts without the planned exercise's notes.
- **Logging.** Notes written on the exercise appear below **Log set** and
  **Skip set**. Without notes, an exercise named after a library entry or
  one of its aliases shows that entry's **Coaching cues**, closed until you
  open them. They stay open for that exercise until the app closes. Opening
  them never moves **Log set**.

At accessibility text sizes the suggestions stack instead of scrolling
sideways. Each announces its name and what it works.

`WorkoutDomain` reads `Resources/exercise-library.json`: all built-in
exercises in catalog order with their aliases, related names, metric,
muscles, equipment and cues. If the file is missing or from another format
version, the library is empty and the forms take typed names as before.
`ExerciseLibrary` follows `searchLibrary`, `findInLibrary` and `similarTo`
in `src/domain/library.ts`, the name field in
`src/ui/components/LibraryPicker.tsx` and `cuesAsNotes` in
`src/domain/howto.ts`. The file's `curated` flag and alphabetical `rank`
stand in for the web's hand-written list and its final `localeCompare`.

`ExerciseGuide.find` resolves an exact built-in name or alias before
loading setup, steps and common mistakes from `Resources/exercise-guides.json`.
The picker and logger keep their own lightweight cues even if the guide
resource cannot be loaded. Only a resolved catalog name can be used to
construct a demo search URL. Lookup itself makes no network request.

### Shared exercise library

Signed in, search, swap suggestions, the muscle map, coaching cues and
[guides](guides.md) also know the exercises other people suggested and we
approved, plus your own that are **Waiting for review**. A built-in name
always wins over a shared one with the same name.

- **Suggesting.** When a new name isn't in the library, the add-exercise
  form offers **Add to the shared exercise library**. It starts on, as on
  web, and turning it off keeps the exercise to yourself. Muscles, equipment
  and a how-to are optional. The name, how it is logged and those choices
  are sent, never sets, notes or who added it. A how-to that breaks a limit
  or has a link says so and is left out. Timers are never shared.
- **Review.** Suggestions are approved, corrected or rejected on the web only, by a
  library admin. The phone has no review screen. Until one is
  approved, only its author can see it. An admin can also withdraw an approved
  one on the web. It leaves the phone's library after a sync, at most an hour
  later. Programs and logged sets stay.
- **Reporting.** An exercise someone else suggested has **Report a problem**, at
  the end of its guide or, without a how-to, under its name in the form. See
  [removing an exercise and blocking a sender](../../docs/shared-library-moderation.md).
- **Offline.** The suggestion is saved in the same transaction as the
  exercise and waits on the phone, up to 50 of them. It is
  sent with a later sync, only for the account that made it. The last list
  received stays on the phone, so shared exercises keep working when the
  connection drops. Signing out sends what is waiting if it can, then clears
  the saved list and the queue. See [Accounts and sync](auth-sync.md#shared-exercise-library).

`SharedLibrary` in `WorkoutDomain` follows `parseSharedEntry` and
`combineLibrary` in `src/domain/library.ts`. Everything from the server is
untrusted text: a row with a bad name, metric or id is dropped, unknown
muscles and equipment are removed, and a how-to outside the limits of
`src/domain/howto.ts` is ignored. A shared exercise has no demo or external
search.

### Refresh the bundled library

Nothing in the bundled file is typed by hand. After changing the catalog
or the how-tos, run this from the repository root and commit the changed outputs.

```sh
pnpm ios:library
```

It writes the bundled library, exercise guides and
`Tests/WorkoutDomainTests/LibraryCases/library-search.json`, the web's
answers to synthetic searches, exact names, swap suggestions and cues as
notes. It also writes `LibraryCases/shared-library.json`: which server rows
and how-tos the web accepts, and its search, swap and muscle answers with
shared exercises added.
`SharedLibraryTests` replays that file in Swift. `pnpm test` checks for outdated outputs, reconstructs the full
instructions and checks every animation key against the catalog. It also
applies the phone's rules to the bundled file for every name, alias and
related name in the catalog and compares them with the web functions.
`ExerciseLibraryTests` checks the Swift code against the committed cases.
`LibraryTests` covers picking, cancelling, custom names, existing notes,
swap suggestions and cues after an offline relaunch in the simulator.
`ios/scripts/verify.sh` runs both.

### Differences from web

- Reviewing suggestions is on the web only.
- [Exercise guides](guides.md) include offline instructions and
  [64 native demos](demo-player.md). Tap Play to load a demo.
  The app updates media with the installed build. External searches
  require confirmation and an internet connection.
- A swap suggestion fills in the name instead of swapping in one tap, and
  the starting weight is typed, not taken from your last session.
- While logging, cues give way to the exercise's own notes. Web shows the
  notes and a closed how-to together.
- Cut at the 2000-unit notes limit, cues never end on half a character. No
  built-in how-to comes near that length.

## W4 finish early and history

In **Workout options**, choose **Finish early**. Check the open set count
and choose **Finish and skip** or **Keep training**. You can finish during
rest or a pause. A paused finish ends at the pause instant. Clock corrections
follow W2. Confirmation writes one skip per open plan in primary key order,
regenerates goals, saves the workout, retires undo and clears the workout
in progress together. A repeat with no workout draws no IDs. An old
confirmation cannot finish a new workout. Alerts retire only after commit.

Open **History** from the home screen. Use the month arrows and select a
marked day. The calendar counts workouts on their local end dates. Select a
workout to change its start, end or active minutes. Editing minutes alone
preserves seconds and the exact instant of a repeated hour. Moving either
endpoint uses both displayed local times to the minute and resets active
time to elapsed time unless you enter minutes yourself. A spring gap moves
forward and a repeated hour uses its first occurrence. The editor validates
the result again in the transaction.

The editor keeps the time zone in effect when you opened it. If the phone
changes zones while the sheet is open, both date pickers and conversions
between local times and instants keep using the opening zone until you
save or cancel. History groups the saved workouts in the new zone.
Reopening the editor uses that zone too.

**Delete workout** asks for confirmation and marks only that workout as
deleted. All logs stay, including skips. When the last workout for a
program, day and week is gone, completed work sets reappear on their own
local dates, counted once per plan. These entries have no time editor.
The phone uses confirmations for early finish and deletion. Web offers
undo after these actions. The phone's undo covers the last set during
training.

The following synthetic checks supplement the domain-only replay below.

- `WorkoutHistoryTests.testFinishTwiceMidnightEditDelete` runs all 15
  actions in `w4-finish-early-twice-midnight-edit-delete`. One logged set
  and five skips survive both finish calls, two edits, two validation
  failures, deletion and an edit refused after deletion.
- `testSpringGapAndFallFold` runs all 23 actions in
  `w4-clocks-dst-and-midnight`. The New York transitions measure 60 and
  90 elapsed minutes. Both replays seed the committed initial rows,
  reopen SQLite between actions, resolve references from actual results,
  and check ID draws, errors, projections, returned rows, persisted
  payloads and pending keys separately. The final snapshots have 55 and
  63 pending rows respectively. Dexie's returned dirty flag is checked
  against SQLite metadata and stays out of the stored JSON.
- `testDraftPreservesSecondsAndUsesLocalMinutesWhenMoved`,
  `testPausedFinishCancellationRetryAndStaleActions`,
  `testRewoundEarlyFinishWithRestExpiryDuringCorrection` and
  `testEditDeleteRollbackRetrySameClockAndIsolation` cover the form,
  pauses, rollback, cancellation, retries, stale taps and changes of
  owner, space and visit. `RestAlertTests.testEarlyFinishRetiresUndoAndRestOnlyAfterCommit`
  checks failed and committed finishes with an active alert.
- `HistoryTrainingTests.testFinishEarlyEditAndDeleteAcrossMidnight` uses a real
  SwiftUI workout, cancels and retries early finish, edits active minutes,
  cancels and retries deletion and checks the remaining set after relaunch.
  `testFinishEarlyThroughDaylightSavingChanges` checks both elapsed times
  after relaunch. Debug-only `WORKOUT_TEST_ZONE`, `-failFirstFinish` and
  `-failFirstHistory` require UUID-scoped test databases.
- `HistoryTrainingTests.testHistoryPickerKeepsOpeningZoneAcrossMidnight` opens the
  editor in New York, switches the surrounding SwiftUI environment to
  Los Angeles with the sheet open and uses the native **Ended** date
  picker to move October 31, 2026 at 00:15 back to October 30 at 00:15.
  From an October 30 start at 00:10, the duration drops from 24 hours
  and 5 minutes to 5 minutes. The test checks the calendar move from
  October 30 to 29 in Los Angeles and from October 31 to 30 after a
  New York relaunch. It verifies both stored instants after reopening.
  Debug-only `-testPickerZone` requires a UUID-scoped test database.
  Its button changes only the history environment and reports the
  surrounding zone, picker zone and calendar, bound end instant and
  stored endpoints. The simulator and host keep their system settings.
  The test launches the picker in US English for its accessibility labels.
