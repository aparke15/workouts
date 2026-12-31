# Native workout and feature acceptance

Draft for #118 and #121. Use the web behavior at b8ae2e6 as the reference. No login is required to train. Approved for version 1 on December 30, 2026, although web needs an account.

## First usable slice

- W1. In airplane mode create a two-day program with two exercises in a superset. Set a manual goal. Start a workout, log a round, undo the last set and record it again. Compare ordering, completed sets, recommendations and next goals with src/domain and src/db/repo.ts. Force a failed write and retry. Only the committed set advances the UI.
- W2. Start at 10:00, pause at 10:03, resume at 10:05 and finish at 10:10. Expect eight active minutes. Lock, terminate and reopen during pause and rest. Restore the active session only in the originating space. Recompute remaining rest from a deadline, clamp at zero and avoid duplicate alerts. A timer ending never finishes the workout.
- W3. Quick swap midway, log on the replacement and give back. Check planned identity and remaining sets. Discard a separate session and verify earlier logs survive, session-only additions disappear and a discarded one-off removes its day. Compare with src/db/workout.ts and src/db/swap.ts.
- W4. Finish early twice. Expect one finished workout and remaining sets skipped. Edit its times, verify history and calendar across midnight and daylight-saving boundaries, then delete the workout and verify logged sets remain. Relaunch after each mutation.

## Broader journey coverage

Each group names Playwright files under e2e without the .spec.ts suffix. Add an XCTest for rule outcomes and XCUITest for user-visible transitions. Track each test name and any approved difference on the issue.

| Issue | Web journeys | Required native outcome |
| --- | --- | --- |
| #118 | log-workout, edit-workout, superset, one-off, timers, gym-floor | W1-W4, warm-ups, plates, rest and interval recovery |
| #121 | per-side, set-types, history, notes | Preserve side, effort, set type, note ownership, filters and totals |
| #121 | new-program, templates, several-programs, delete-program, restore-program, skip-workout, local/new-week | Preserve activation, week rollover, copy, archive, restore, skipping and schedule |
| #121 | library, howto, body, body-map | Exercise search, cues, demo fallback, measurements, muscle bands and last trained |
| #119 | backup, restore, local/goal-review, local/nudge | Preview, merge, recovery and backup reminders |
| #120 | google, iphone-verification, keep-both-copies, loading-space, local/goal-review, refused, switch, sync | Authentication, first load, goal conflicts, rejection recovery and isolation |
| #122 | assign, clients, trainer | Assignment modes, client overview, invitations, replies and consent |
| #123 | local/update | Replace service-worker update scenario with an installed-app upgrade retaining pending edits |

Templates, sheet import (src/import), saved timers, appearance, units, check-ins and exercise demos are in the iPhone app too. Suggesting and approving exercises for the shared library is not. [Personal coverage](iphone-personal-coverage.md#whats-left) lists what's missing and which differences are approved. Future phase documents alone do not establish shipped behavior.

On a small supported iPhone, in [sitting 3](iphone-cutover.md#sitting-3-voiceover-large-text-and-typing) of the phone checklist, test one-handed numeric entry, decimal separator, keyboard dismissal, accidental double taps, VoiceOver reading order, large text, reduced motion and cues without color or sound. Record failures by journey. An inaccessible primary logging or recovery action blocks release.
