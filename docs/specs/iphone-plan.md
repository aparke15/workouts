# Native iPhone migration plan

Draft for [epic #115](https://github.com/aparke15/workouts/issues/115) against b8ae2e6. The first deliverable is a workout that survives termination in airplane mode. Keep the PWA supported throughout. No production schema change, automatic browser extraction, watch app, HealthKit integration or PWA sunset is proposed.

### Baseline refresh and remaining acceptance work

Track web changes through de6ab03 in [personal coverage](iphone-personal-coverage.md#web-additions-through-de6ab03). Under #121 add program and workout templates (#162), single-row week selection (#164), whole and partial workout skipping with Undo (#165, #166), and the Phase 40 demo catalog. Pair the new template and skip journeys with native replay and UI tests before counting them as covered.

As each screen changes, extract feature views and move debug fault injection out of TrainingModel. Record the typed-model versus JSON decision in an ADR. Move verification logs into area guides linked by a short iOS README. Check these items against the [December audit](../audits/2026-12-17-iphone-refactor.md) before beta. Live sign-in, mixed-client convergence, coaching, signing and device recovery still require separate evidence.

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

The longest dependency chain runs through replication and coaching. While Xcode is pending, start Swift package work and fixture review. After #118 split file transfer, sync and personal features. Subdivide each journey group before assigning implementation. Re-estimate after measuring the first slice.

## Design and contracts

- [ADR 0007](../adr/0007-native-iphone-client.md) defines SwiftUI and package boundaries.
- [ADR 0008](../adr/0008-native-local-store.md) defines local commits and migration recovery.
- [ADR 0009](../adr/0009-web-native-compatibility.md) defines mixed-client compatibility.
- [Workout acceptance](iphone-workout.md) maps web journeys to native outcomes.
- [Transfer and sync](iphone-transfer-sync.md) defines import, conflict, interruption and authorization checks.

## Verification protocol

1. Desktop runs Node 26 with the pinned pnpm version. Reproduce .github/workflows/test.yml with pnpm install --frozen-lockfile, pnpm typecheck, pnpm test and pnpm e2e with Chromium installed. Keep real-schema PGlite and fake-server browser suites separate. Never use local-assets.
2. Generate fixtures twice from clean state. Each case includes source SHA, registry version, initial rows, UTC instant, local zone, ID sequence, ordered actions, expected rows and diagnostics. Diff canonical JSON by scope, kind and ID. Preserve array order and exact integers. Add fractional weights and clocks crossing midnight. Fail CI on missing kinds, unreviewed drift or a new unmapped journey.
3. Gaius runs swift test on identical fixtures. Include old-store upgrades and termination at transaction boundaries. Once Xcode is available, record xcodebuild -version and xcrun simctl list devices available. Run xcodebuild test on a named shared scheme and pinned simulator destination from a fresh checkout. Retain failing xcresult bundles with synthetic data only.
4. Pair browser and native against disposable Supabase. Alternate the writer and replay delayed responses. After quiescence compare visible authorized rows and tombstones, pending and refused lists, and per-client cursor progress. Require no unexplained differences. Exercise #104, #107, #109 and #111 before enabling affected flows. Require resolution or a tested exclusion approved on #115.
5. On the oldest supported phone and a current phone run ten cold launches, ten space switches on typical and year-long histories, and a 100-set offline session. Record median and worst timings, device, OS, dataset and network. Set budgets on #116 before the beta comparison. Require zero dropped or duplicate sets, crashes, cross-account reads or partial restores.

## Release and reversal

The maintainer decides minimum OS, signing team and distribution on #116. Before external testing record privacy disclosures, credential handling, data retention, account deletion, third-party assets and any parity exceptions on #123. Confirm account recovery and sharing revocation on device.

Start with disposable offline histories, then opt-in personal cloud accounts, then paired trainer and client testers. Require the preceding cohort to pass its recovery drill before expanding. Stop distribution on data loss, disclosure or unexplained divergence. Pause writes on affected devices, preserve a private backup and compare pending edits before reopening web. For a healthy cloud history verify web after sync. For local-only or refused edits restore through preview in the correct space. Never uninstall as a recovery step. Reconcile counts and sampled goals, logs and notes before resuming. A build rollback cannot reverse a server write.
