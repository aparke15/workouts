# Audit: native iPhone refactor (#115), 2026-12-17

The native iPhone work is coordinated in a T3 thread and integrated on `t3/iphone-refactor-planning`. This audit records where it stood mid-way, so the finished work can be checked against it.

## Baseline

| | Commit |
|---|---|
| Integration branch `t3/iphone-refactor-planning` | `ee47a8af5ad5bef28b0b981496306a0f2398f623` (merge of #172) |
| `main` | `de6ab031ca852af7fef2e1df2f9b6b291bfea7c8` (#166) |
| Open PR into the branch | #173, set types (#121) |

- The branch has 172 commits from 40 PRs and adds about 127k lines.
  - About 44k of those are outside `ios/`, mostly fixtures, scripts and specs.
  - About 100 of the changed files are outside `ios/`, including core web code under `src/`.
- The Swift code is 142 files: about 0.8 MB of source and 1.1 MB of tests.
- The coordinator estimated 75–80% of the implementation complete.

## What was verified

- **Web checks on the branch as it stood:** `pnpm typecheck` passed, and `pnpm test` passed with 896 tests and 2 skipped. These ran on desktop.
- **Native tests were not rerun for this audit.** The coordinator reported 840 native tests passing twice on #173.
- **Constraints held:**
  - `main` had not been touched.
  - No secrets, `local-assets/` files or `package-lock.json` were committed.
  - The app's test hooks, such as the guard that stops network requests during the offline-launch test, only exist in debug builds.
- **Review process:** every PR got an independent review, two clean native runs and CI before merging into the branch. Reviews caught real data-loss bugs, for example an Undo that could let an older result replace a newer one.

## Findings

### F1. The branch has drifted from main and no longer merges cleanly (high)

`main` had 10 commits the branch didn't, among them #162 (templates for one-off workouts), #165 and #166 (skipping a workout) and the Phase 40 demos. Merging `main` into the branch gives:

- a conflict in `.gitignore`;
- a `pnpm typecheck` failure at `scripts/parity/views.ts:33`, because `description` is no longer a field of `BuiltinTemplate`;
- a failing `scripts/parity/parity.test.ts`, because the committed parity fixtures (the web test cases the iPhone code is checked against) no longer match a fresh generation.

As a result, the native app's web parity was measured against an outdated web app. Workout skipping and the #162 templates are missing on iPhone, and `docs/specs/iphone-personal-coverage.md` doesn't list them.

**Done when:**
- `main` merges into the branch with no conflicts;
- typecheck passes and the parity fixtures have been regenerated;
- the coverage checklist includes every web feature on `main` at merge time.

### F2. Unshipped web behaviour changes on the iPhone branch (high)

The branch changes the web app's sync, space switching, backup restore, Undo and program status code. The main changes are:

- sync holds a lock across browser tabs (`src/sync/acrossTabs.ts`);
- each space gets an identity token, so an action started in one space can't land in another (`spaceIdentity` in `src/db/db.ts`);
- Undo checks that records haven't changed since the action (`src/db/undo.ts`);
- the user reviews conflicts between restored and synced goals (`src/db/restoredGoals.ts`, `GoalReview.tsx`);
- each program's current status now comes from the highest live record ID (`src/domain/programState.ts`).

These look like real fixes, but web users don't have them. Kept on this branch, they will reach `main` as one very large change.

**Done when:** the web fixes are in their own reviewed PRs against `main`, and the branch's diff outside `ios/` is down to fixtures, scripts and docs. Merging into `main` stays the user's decision.

### F3. Sync status can stay on "syncing" (medium, web)

At `src/sync/runner.ts:166`, a `GoalConflict` during sync returns early. If the session or space changed meanwhile, it returns without setting a status or queuing another sync. The phase then stays `syncing` until something else starts a sync.

**Done when:** that path either sets a final status or queues another sync (`again = true`), and a test covers it.

### F4. A damaged saved-space setting breaks editing (low, web regression)

`spaceIdentity()` at `src/db/db.ts:369` calls `JSON.parse` on the saved space with no error handling. The `storedSpace()` it replaces handled bad values. Every action with Undo and every sync now calls `spaceIdentity()`, so a corrupt value would make them all fail.

**Done when:** a bad value is handled the way `storedSpace()` handles it, and a test covers it.

### F5. Large, mixed iPhone app files (maintainability)

- `ios/WorkoutGuy/WorkoutGuyApp.swift` is 39 KB, `ProgramView.swift` 31 KB and `WorkoutView.swift` 28 KB.
- Many `#if DEBUG` fault-injection hooks for UI tests live in `TrainingModel` itself.
- Records are handled as loose JSON rather than typed Swift models. That keeps them in step with web, but makes mistakes easier.

**Done when:** the screen logic is split by feature, the test hooks are separate from the main logic, and the decision on typed models is recorded in an ADR.

### F6. Documentation and process (low)

- `ios/README.md` is 160 KB and reads like a log of each issue's work. **Done when:** it is a short entry point that links to docs for each area.
- The coordinator thread still listed a background task from early on, "#119 B1 offline backup round-trip and SQLite identity on Gaius". **Done when:** it is confirmed finished or cancelled.
- The 75–80% estimate understates the remaining risk. Still left were analytics, trainer and client features, live sign-in and sync, and physical-device testing (signing, accessibility).

## Final verification checklist

Before the refactor is called done, check:

- [ ] F1–F6 are resolved, each against its "Done when".
- [ ] The branch is up to date with `main`, and `pnpm typecheck`, `pnpm test`, `pnpm e2e`, `pnpm parity:check` and `pnpm replication:check` pass.
- [ ] `ios/scripts/verify.sh` passes twice from a fresh clone on Gaius.
- [ ] The coverage checklist has nothing left open, and anything the iPhone app deliberately leaves out is marked as such.
- [ ] Live sign-in and sync have been tested against a throwaway Supabase project, never production data.
- [ ] The app has been checked on a physical device: signing, VoiceOver and Dynamic Type.
- [ ] The user has decided on the open items on #116: minimum iOS version (currently `.iOS(.v18)` in `Package.swift`), signing team and performance budgets. iOS 18 was approved on December 30, 2026, and the median times in the performance budgets on January 1, 2027. Only the signing team is open.
- [ ] Nothing reached `main` without the user's approval.
