# Native iPhone migration plan

Plan for [epic #115](https://github.com/aparke15/workouts/issues/115). The [iPhone app](../../ios/README.md) works offline, including recovery after termination. An account is optional and adds sync and coaching. The PWA stays supported throughout. No production schema change, automatic browser extraction, watch app, HealthKit integration or PWA sunset is proposed.

### Baseline refresh and remaining acceptance work

Track [sign-out, account ownership and startup](iphone-personal-coverage.md#sign-out-account-ownership-and-offline-startup) through #250. The app has program and workout templates (#162), week selection (#164), whole and partial workout skipping with Undo (#165, #166) and exercise demos. Under #120, verify the first screen during a slow sign-in and space switch, a revoked session with unsent personal and client workouts, an expired session on relaunch, blocked goal recovery and the effect of device copies on shared history.

The [feature split](https://github.com/aparke15/workouts/pull/187) moved test faults into [TrainingDebug](../../ios/WorkoutGuy/TrainingDebug.swift). Use [ADR 0010](../adr/0010-native-record-models.md) for record and presentation boundaries. The [iPhone guide](../../ios/README.md) links the verification notes by area. Recheck the [December audit](../audits/2026-12-17-iphone-refactor.md) before beta. Sign-in, sync and coaching are on in Release builds with their [account settings](../../ios/docs/account-settings.md). Real phones, signing and [device recovery](iphone-cutover.md) still require separate evidence.

| Decision | Required evidence |
| --- | --- |
| Merge code that changes accounts or sync | Review the combined diff against current main. Record the desktop checks and a [run on every iOS version](../../ios/docs/verification.md#verify-on-github) for the final inputs. Match changed images to approved references and record any remaining differences. Obtain the maintainer's merge decision. |
| Release sign-in and shared training | The code is on. Before the App Store, complete the [checks on test phones](../../ios/docs/auth-sync.md#checks-on-the-test-phones) with a test account, and the [coaching checks](../../ios/docs/trainer-client.md#leaving-and-deleting-when-signed-in). |
| Expand the beta | Complete the [real-phone checklist](iphone-cutover.md#real-phone-checklist), [device decisions](../../ios/docs/device-setup.md) and release review below. |

## Parallel implementation and visual review

1. Split the app shell, training model, program and workout views by feature. Isolate debug fault injection. Review the move and verify unchanged behavior before changing presentation.
2. The design lane owns shared SwiftUI components and the app shell. Start with the web default dark palette, type scale, spacing and radii from `src/index.css` and `src/domain/theme.ts`. Prioritize centered full-width and prominent buttons and editable fields with 44 pt minimum targets. Weight and rep fields select once on focus, allow subsequent caret placement and use the appropriate keyboard. Add the set row, card and day header.
3. The logic lane owns WorkoutKit and new screens for #120, #121 and #122. Use shared components as they land. The coordinator assigns one owner per screen and its tests before either lane edits them. Migrate the 68 existing UI journeys to stable accessibility identifiers alongside each screen, preserving spoken labels and checking user-visible values separately.
4. Keep the [four tabs](../../ios/docs/navigation.md) in sync with the web layout. Workout opens Today and contains Timers. Progress, Calendar and Account have their own tabs. Apply the [selected theme](../../ios/docs/themes.md) to new screens. Track deliberate differences and their approval [here](iphone-personal-coverage.md#differences-from-web) and under #123.

### Initial cutover and follow-up

The 20 navigation images in #191 establish the initial cutover baseline. After cutover, run another UI pass with feedback from the phone. Revisit the hierarchy of disabled actions, large-text navigation and screen layouts alongside the web app. Keep checking any changed references against the approved baseline.

The interactive [muscle map](../../ios/docs/muscle-map.md), [offline demos](../../ios/docs/demo-player.md), [weekly trends](../../ios/docs/weekly-progress.md) and [exercise history](../../ios/docs/exercise-history.md) have simulator comparisons. See [personal coverage](iphone-personal-coverage.md) for the remaining physical-device checks.

### Design review evidence

- Record reference PNGs only on Gaius. Pin device, OS build, scale, locale, time zone and clock. Use deterministic fixtures and disable animations. Exercise empty, typical and long content in dark and light appearances at default and large Dynamic Type. Light appearance checks are independent of theme selection.
- For each design PR, provide a reviewable gallery pairing web Playwright captures at 390 by 844 with simulator captures of the same states. Include before, after and difference images for changed references. Fail comparisons on unapproved changes. Keep candidate images separate until independent visual review approves the references.
- Run `XCUIApplication.performAccessibilityAudit()` on the main journeys. Review alignment, spacing, hierarchy, hit areas, truncation, contrast, Dynamic Type and consistency with web. Verify cursor placement and selection on a phone. Simulator evidence alone cannot establish touch behavior on hardware.
- Use focused selectors during iteration. Run the whole suite once [on GitHub](../../ios/docs/verification.md#verify-on-github) for each final merge candidate. Keep the desktop-only path for changes with no native or fixture impact.

## Work order

| Issue | Lead environment | Starts after | Evidence to exit |
| --- | --- | --- | --- |
| [#116](https://github.com/aparke15/workouts/issues/116) | Gaius | Now | Clean package and simulator builds, smoke test, pinned OS and toolchain |
| [#117](https://github.com/aparke15/workouts/issues/117) | Desktop | Now | Deterministic fixtures and existing web CI green |
| [#118](https://github.com/aparke15/workouts/issues/118) | Gaius | #116, #117 | Offline W1-W4, transactional failure injection and upgrade |
| [#119](https://github.com/aparke15/workouts/issues/119) | Gaius with desktop replay | #118 | B1-B4 round trips through Files |
| [#120](https://github.com/aparke15/workouts/issues/120) | Both | #118 | S1-S5 with a web peer and real test accounts |
| [#121](https://github.com/aparke15/workouts/issues/121) | Gaius | #118 | Personal journeys and accessibility evidence |
| [#122](https://github.com/aparke15/workouts/issues/122) | Both | #120 | Trainer and client role reversals, revocation and isolation |
| [#123](https://github.com/aparke15/workouts/issues/123) | Device owner with desktop recovery | #119, #120, #121, #122 | Signed beta, recovery rehearsal and release decision |

The longest dependency chain runs through replication and coaching. Simulator tests exercise those paths with synthetic providers. Mixed-device tests need separate trainer and client identities and a browser peer.

## Design and contracts

- [ADR 0011](../adr/0011-native-iphone-client.md) defines SwiftUI and package boundaries.
- [ADR 0008](../adr/0008-native-local-store.md) defines local commits and migration recovery.
- [ADR 0009](../adr/0009-web-native-compatibility.md) defines mixed-client compatibility.
- [Workout acceptance](iphone-workout.md) maps web journeys to native outcomes.
- [Transfer and sync](iphone-transfer-sync.md) defines import, conflict, interruption and authorization checks.

## Verification protocol

1. Desktop runs Node 26 with the pinned pnpm version. Reproduce .github/workflows/test.yml with pnpm install --frozen-lockfile, pnpm typecheck, pnpm test and pnpm e2e with Chromium installed. Keep real-schema PGlite and fake-server browser suites separate. Never use local-assets.
2. Generate fixtures twice from clean state. Each case includes source SHA, registry version, initial rows, UTC instant, local zone, ID sequence, ordered actions, expected rows and diagnostics. Diff canonical JSON by scope, kind and ID. Preserve array order and exact integers. Add fractional weights and clocks crossing midnight. Fail CI on missing kinds, unreviewed drift or a new unmapped journey.
3. Run every iPhone test [on GitHub](../../ios/docs/verification.md#verify-on-github), on iOS 18, 26 and 27. Include old-store upgrades and termination at transaction boundaries. Retain failing xcresult bundles with synthetic data only.
4. Pair browser and native against disposable Supabase. Alternate the writer and replay delayed responses. After quiescence compare visible authorized rows and tombstones, pending and refused lists, and per-client cursor progress. Require no unexplained differences. Exercise #104, #107, #109 and #111 before enabling affected flows. Require resolution or a tested exclusion approved on #115.
5. On the oldest supported phone and a current phone run ten cold launches, ten space switches on typical and year-long histories, and a 100-set offline session. Record median and worst timings, device, OS, dataset and network. Set budgets on #116 before the beta comparison. Require zero dropped or duplicate sets, crashes, cross-account reads or partial restores.

## Release and reversal

Decided on December 30, 2026: iOS 18 is the oldest supported version, the bundle ID is `dev.integratedsoftware.workoutguy`, and version 1 also works without an account. On January 1, 2027 the median times in the [performance budgets](iphone-cutover.md#performance-budgets) were approved. Only the signing team is still open on #116. Before external testing record privacy disclosures, credential handling, data retention, account deletion, third-party assets and any parity exceptions on #123. Confirm account recovery and sharing revocation on device.

Start with disposable offline histories, then opt-in personal cloud accounts, then paired trainer and client testers. Require the preceding cohort to pass its recovery drill before expanding. Stop distribution on data loss, disclosure or unexplained divergence. Pause writes on affected devices, preserve a private backup and compare pending edits before reopening web. For a healthy cloud history verify web after sync. For local-only or refused edits restore through preview in the correct space. Never uninstall as a recovery step. Reconcile counts and sampled goals, logs and notes before resuming. A build rollback cannot reverse a server write.
