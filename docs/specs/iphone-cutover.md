# iPhone recovery rehearsal (#116, #118, #119, #123)

Use disposable stores with synthetic data only. Keep the phone that holds real
workouts out of this rehearsal. The generated files include a test weigh-in
and a settings row. Importing into an existing profile can change that profile.

## Repeatable offline comparison

On a Mac with the repository dependencies and Xcode installed, run
`bash ios/scripts/cutover.sh` from the repository root. Save the Git revision,
Xcode version, command output and six file digests. The script prints a new
temporary directory and leaves the files there for inspection. It requires
no account, device access or server. To generate only the three inputs on
another machine, set `WORKOUT_CUTOVER_DIR` to a new empty directory and run
`pnpm exec vitest run scripts/ios-library/cutover.test.ts`.

| File | Completed weeks | Completed sessions | Logged sets | Open sets |
| --- | ---: | ---: | ---: | ---: |
| eight-weeks.json | 8 | 24 | 360 | 45 |
| one-year.json | 52 | 156 | 2,340 | 45 |
| offline-100.json | 0 | 0 | 0 | 100 |

Each history has three days per week, a further untrained week, a manual
22.5 kg goal at the start of each new day in that week, and three deleted
first-week notes. Each file has one synthetic 72.5 kg entry and kg settings.

1. The [web test](../../scripts/ios-library/cutover.test.ts) generates the files,
   restores each twice in a fresh IndexedDB and checks every exported row.
   A repeated restore must write zero rows.
2. The [native replay](../../ios/WorkoutKit/Tests/WorkoutDomainTests/CutoverReplay.swift)
   restores the same files with account rows included, repeats the restore,
   reopens SQLite and compares all records and pending set counts.
3. The native replay also logs the 100 slots offline in separate transactions,
   reopens the store after set 50, finishes the workout and checks that 100
   sets and one workout await sync. It exports all three databases.
4. A fresh web database restores each Swift export twice. Check identical
   histories and the 100 distinct plan slots with exact actuals and session
   duration. The test checks data integrity. It cannot time an app launch,
   validate signing or simulate a phone locking.

## Hardware record for the maintainer

Run on the oldest supported phone and a current phone. Use the same builds,
datasets and network schedule for comparisons. Record the timing budgets on
#116 before comparing. Keep all raw timings alongside the median and worst.

| Evidence | What to record for each phone |
| --- | --- |
| Setup | Model, OS and build, installed app revisions before and after upgrade, fixture hashes, offline or test network |
| Cold launch | Ten samples per history from launch to the first usable Workout action, plus fresh-install behavior |
| Space change | Ten samples per history from selection to the requested space becoming usable. Confirm no prior account content appears, even briefly |
| Interrupted workout | In the blank 100-slot case, enter synthetic values only. Lock, resume, force-quit around set 50 and continue. Verify 100 distinct sets and one finish, including after a signed, in-place upgrade |
| Backup and reversal | Keep edits pending offline, export through Files, restore into a clean web profile and compare counts, exact values, notes, deleted records and manual goals. Restore again and confirm zero writes |
| Access | Revoke sharing during a request, switch accounts and check backups, weight, check-ins, timers and credentials remain private |
| Decision | Link any discrepancy to its reproduction and owner. Record privacy, distribution and rollback sign-off and an explicit go or no-go on #123 |

The signed-in and trainer checks require a separate disposable backend,
test accounts and the [sync acceptance work](iphone-transfer-sync.md). Leave
them open until that setup is approved. Pause rollout for any lost or
duplicate sets, unexpected exposure, failed restore or unexplained difference.
