# Personal iPhone coverage · #121

Static audit at `557ae3a` against [workout acceptance](iphone-workout.md) and [synthetic v2 fixtures](../../fixtures/parity/v2/manifest.json) from `b8ae2e6`. Web source and e2e are unchanged between those revisions. **No parity exceptions approved.** Keep each difference open until implemented or linked to an owner decision with scope, reason and web fallback.

## Reading the evidence

- All 31 [Playwright files](../../e2e/) appear below by stem. The personal matrix uses 19 distinct files, including mixed trainer journeys. The other 12 are routed below. Repeated files count once. Seven of 16 rows cite some UI evidence, all partial. The other nine lack a matching UI test.
- Package cells name [XCTest](../../ios/WorkoutKit/Tests/) methods. **Rule** checks calculations or fixture outcomes. **Store** exercises persisted commands. **UI** names [TrainingTests](../../ios/WorkoutGuyUITests/TrainingTests.swift) methods. A dash means no matching evidence identified. The matrix cites 17 distinct package methods and all 12 training UI methods. The two [HomeTests](../../ios/WorkoutGuyUITests/HomeTests.swift) check launch and HTTP requests only.
- **Replay** means `ParityTests.testReplayV2` with the named case. Check [Registry.deferred](../../ios/WorkoutKit/Tests/WorkoutDomainTests/Registry.swift) before crediting an operation. For example, `program-states` and `program-regeneration` have no replayed action steps there. The [web fixture map](../../scripts/parity/journeys.ts) alone proves no native journey. Counts are inventory, not pass rates.

## #118 workout foundation

| Web journey | Package evidence | UI evidence | Still needed |
| --- | --- | --- | --- |
| W1 · `log-workout`, `superset` | Store `TrainingStoreTests.testSupersetRoundUndoFailureAndRetry`, `TrainingStoreTests.testRecommendationAndNextGoalsFromStoredSets`, `WorkoutStoreTests.testDiskFullRollsBackRoundAndRetryCommitsOnce` | `testOfflineRoundRetryReopenAndUndo`, `testGoalPickerZeroRepsAndCorrectedFinish` | Verify visible next goals against stored values. Cover adding sets mid-workout, editing and clearing earlier logs with undo. |
| W2 · pause, rest, resume during `log-workout`, `superset` | Store `TrainingStoreTests.testW2PauseRestAndFinishAcrossSpaces`, `WorkoutStoreTests.testLegacyW2RestExpirySurvivesFailureRewindReopenAndReplacement` | `testPauseRestFailureBackgroundAndProcessRelaunch`, `testForegroundExpiryThenRelaunchWithEarlierClock`, `testDeliveredRestAndRewoundPausedFinishAcrossRelaunch` | Injected time and delivery leave real lock, termination and notification behavior open. |
| W3 · `gym-floor`, `superset` | Store `WorkoutEditTests.testSwapGiveBackDiscard`, `SupersetSwapTests.testSecondMemberThenUnevenChainWithSkip` | `testSwapGiveBackRetryAndDiscard`, `testQuickSwapKeepsSupersetRounds` | Cover library suggestions, immediate undo swap, undo discard and trainer visibility (#122). [Give back](../../src/db/swap.ts) requires an unlogged replacement. Undo its only log first if still available. |
| W3 · `one-off` | Store `WorkoutEditTests.testOneOffDays`, `SupersetSwapTests.testOneOffVisiblePairRollbackUnlinkAndCopy` | `testDiscardOneOffAfterRelaunch`, `testLinkVisibleOneOffPairAndRepeat` | Assert the finished one-off on the calendar, absence of copied notes alongside the tested zero log count, and trainer receipt (#122). |
| W4 · `edit-workout`, `log-workout` | Store `WorkoutHistoryTests.testFinishTwiceMidnightEditDelete`, `WorkoutHistoryTests.testSpringGapAndFallFold` | `testFinishEarlyEditAndDeleteAcrossMidnight`, `testFinishEarlyThroughDaylightSavingChanges`, `testHistoryPickerKeepsOpeningZoneAcrossMidnight` | Web Today and EditWorkout offer undo after early finish and deletion. Native confirms first. Restore the session and skipped sets or deleted workout respectively on undo, then relaunch. Confirmation remains an open difference. |
| `gym-floor` · plates and warm-up ramp | Rule `RuleTests.testPlateTiesNearestLoadsAndWarmups` | — | Save bars and plates per unit, respect exercise overrides, show per-side and nearest loads. Tick ramp steps, navigate away and back, verify no logs or progress changes. |
| `timers` · standalone and in workout | Rule `RuleTests.testIntervalBoundariesAndFinalRest` | — | Build, save, edit, delete and rerun timers. Check countdown, Tabata, HIIT blocks, EMOM and AMRAP rounds plus extra reps. Test pause, lock, interruption and relaunch across phases, missed cues and expiry without auto-finishing. Rest recovery does not exercise intervals. |

## #121 personal journeys

| Web journey | Package evidence | UI evidence | Still needed |
| --- | --- | --- | --- |
| `new-program`, `several-programs` | Rule `RuleTests.testFrozenWeekAndPropagatingOverride` | `testGoalPickerZeroRepsAndCorrectedFinish` covers a single strength program and week advance | Draft, resume, discard, resize and opt into activation. Run strength and cardio together, switch grouped/combined view, keep independent weeks and next days. |
| `delete-program`, `restore-program` | — | — | Confirm only with training, undo, restore after toast expiry, recover logs, calendar and progress. Check role restrictions separately. |
| `per-side`, `set-types` | Replay `per-side-sets` guesses and plate views, `set-types` allowed types, last set, drop weight and type views | — | Override weight and reps independently, label goals and inputs. Plan AMRAP, log plain, warm-up, failure and drop sets. Check rest, work totals, progression exclusions, CSV and JSON round trip. A logged warm-up differs from a ramp tick. |
| `notes` | Store `WorkoutEditTests.testLastOpenSetsChainRollbackRetryCancellationAndStaleActions` edits a workout note | `testSwapGiveBackRetryAndDiscard` saves, displays and discards a note | Reopen, edit, clear, read earlier weeks and isolate by exercise/week. Keep exercise cues, client workout notes and coach replies distinct. Verify permissions and sync with #122. |
| `library`, `howto`, `gym-floor` | — | — | Search suggestions, submit for review, approve and see shared results with appropriate roles. Fill cues, prefer exercise notes, open from logger and swap. Check cached text, animation assets, playback, angle, theme, offline fallback and recovery. |
| `history`, `log-workout`, `timers` | Rule `RuleTests.testSupersetGoalsAndProgressAtCheckpoint` checks program progress only | — | Search and filter exercise history, use last/best to fill goals, verify sessions, records, estimated 1RM, rounds, weekly counts/time, 12-week charts and CSV. W4 calendar edits do not cover these views. |
| `body-map`, `local/new-week` | — | — | Test muscle bands, unclassified sets, figure/row/chip selection, theme and week navigation. Leave Progress open across midnight and week rollover. Refresh last trained and clear stale selection. |
| `body` · measurements | — | — | Log dated weight and optional body fat, delete, verify conversion, seven-day average and 30-day change. Reopen locally, sync (#120) and check opt-in sharing (#122). |
| `body`, `several-programs`, `gym-floor`, `timers` · settings | — | — | Persist default units, workout view, calendar mark, preset/custom themes and contrast checks, countdown and equipment. Verify offline relaunch and second phone. Exercise units alone do not cover account settings. |

## Reachable paths without a dedicated personal e2e scenario

Inspect [web screens](../../src/ui/screens/) and [components](../../src/ui/components/) alongside the [native views](../../ios/WorkoutGuy/). Add paired rule/store and UI tests for these gaps.

- **Program scheduling and editing** — Today, programs, ProgramEditor, DayEditor and ExerciseDetail expose make current with displacement, queue/unqueue, end, extend cycles, tags, program notes, reorder, archive/restore exercises, permanent swap and week-only versus future set changes. Exercise the next-program transition and regeneration with earlier training intact.
- **Templates and reports** — NewProgram, ProgramResults and NextProgram expose built-in and saved templates, duplication, reports and recommended starting weights for a new draft. Built-in setup in e2e and trainer duplication do not verify personal save-as-template, copy isolation or completing this flow.
- **Files** — programs accepts JSON and XLSX via [sheet import](../../src/import/). Replay `program-export-import` checks JSON parsing/import rules. Add file selection, malformed sheet recovery, new IDs, preserved references and round-trip checks with #119.
- **Scope checks** — ExerciseForm and Logger expose reps-only and timed sets beyond weighted logging. Cover both and the failure tag. No separate RPE/RIR entry control was found. Clarify the effort requirement in the acceptance spec before claiming coverage. Weekly check-ins are client-only in [checkIn](../../src/ui/checkIn.tsx), exercised by `trainer` under #122.

Other suites remain open in their owning slices. **#119** covers `backup`, `restore`, `local/nudge`. **#120** covers `google`, `loading-space`, `refused`, `switch`, `sync`. **#122** covers `assign`, `clients`, `trainer`. **#123** covers `local/update` through an installed upgrade retaining pending edits.

## Verification and release evidence

From the repository root, list sources with `git ls-files 'e2e/*.spec.ts' 'ios/*Tests.swift'` and methods (including extensions in `DiskFullTests.swift` and `TrainingRecoveryTests.swift`) with `rg 'func test' ios/WorkoutKit/Tests ios/WorkoutGuyUITests`. For runtime checks use `nvm use`, `pnpm install --frozen-lockfile`, `pnpm parity:check`, `pnpm e2e` with local synthetic services and [ios/scripts/verify.sh](../../ios/scripts/verify.sh) on a Mac with Xcode. This desktop audit ran no runtime suites.

**Physical evidence outstanding.** On a small supported iPhone run W1–W4 signed out in airplane mode. Lock and terminate during pause and rest, reopen in the originating space, check eight active minutes for W2, clamped expiry, one real alert when allowed and usable recovery when denied. Repeat for intervals once available. Test one-handed decimal entry in comma and point locales, keyboard dismissal, rapid double taps, VoiceOver order and announcements, large text, reduced motion and cues without color or sound. Record device, OS, revision, journey and result. Inaccessible logging or recovery blocks release.
