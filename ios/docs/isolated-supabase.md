# Browser and iPhone sync against local Supabase

Run `pnpm ios:supabase` for a focused check of the real Auth and PostgREST
protocols. It uses the web app's Supabase adapter, sync runner and IndexedDB
in Chromium. The second client is the iPhone app's `AccountService`,
`SupabaseSessionTransport` and SQLite store. macOS uses an in-memory
session vault. The simulator run uses a new namespace in the disposable
iPhone's Keychain. The test never selects a physical device.
`LiveSync.isEnabled` stays false.

## Run on an Apple silicon Mac

Use the repository's Node and pnpm versions and select the installed Xcode.
Install the pinned Supabase CLI in a separate tools folder. Its first run
downloads the [native runtime](https://supabase.com/docs/guides/local-development/docker-and-native-runtimes).
No Docker daemon, Supabase account, project link, API key or `.env` file
is needed.

```sh
nvm use
pnpm install --frozen-lockfile
pnpm exec playwright install --only-shell chromium
tools="$(mktemp -d)"
pnpm --dir "$tools" add --ignore-scripts --save-exact supabase@3.8.0
WORKOUT_SUPABASE_CLI="$tools/node_modules/.bin/supabase" pnpm ios:supabase
```

With this CLI version on PATH the last command is just `pnpm ios:supabase`.
To reuse downloads, set `WORKOUT_SUPABASE_CACHE` to an existing native CLI
artifact cache directory, the parent of `stack/`. Use a dedicated cache.
A run does not need or accept an existing project directory or service URL.

For the iPhone test, select a simulator as a template using the same
`SIMULATOR_UDID` setting as `ios/scripts/verify.sh`. The default template
is the iPhone 17 on iOS 26.3.x when there is exactly one. Both modes use
the shared Mac verification queue before starting any services.

```sh
xcrun simctl list devices available
SIMULATOR_UDID="<template UDID>" WORKOUT_SUPABASE_CLI="$tools/node_modules/.bin/supabase" pnpm ios:supabase --simulator
```

The [runner](../scripts/supabase_check.py) takes only the device type and
runtime from the template. It creates a separate simulator, runs the
isolated integration case and deletes that simulator even on test failure.

Xcode runs the test inside a [dedicated Debug app](../IsolatedSync/Host.swift)
with the [`TEST_HOST` build setting](https://developer.apple.com/documentation/xcode/build-settings-reference).
The project supports only iPhone simulators. It uses local ad hoc signing
with an empty development team. No Apple account, certificate, profile or
Workout Guy installation is needed. The test checks the host bundle ID,
starts with a new Keychain namespace, reads the saved session on reopen,
checks refresh rotation and verifies removal. A Keychain error fails the
test. The signed physical device still needs its own check.

## Manual goal conflicts

Use the same CLI and optional cache as above. With the CLI on PATH,
run each command from the repository root.

```sh
pnpm ios:supabase --goals
SIMULATOR_UDID="<template UDID>" pnpm ios:supabase --goals --simulator
```

Each command creates its own empty database. The optional scenario
reads the [web version](../../src/sync/goal-draft/version.ts) and
[iPhone version](../WorkoutKit/Sources/WorkoutDomain/ManualGoals.swift)
from this checkout. Both must match the draft protocol before the
runner can install its private version table and SQL in the scratch
stack. An iPhone, browser or service reporting a different version
pauses the draft. The normal run omits this step and exercises the
unchanged schema.

The [driver](../../scripts/ios-supabase/goal-run.ts) uses synthetic
addresses, a fresh Chromium profile, the actual Account review sheet on
web and the iPhone account service. The [browser
scenario](../../scripts/ios-supabase/goal-scenario.ts) checks these outcomes.

- An older client cannot read or write the space. An unrelated user
  cannot fetch the comparison. The iPhone retains its queued edit.
- The browser changes an 80 lb goal to 85 lb during a review. The
  earlier answer is refused. The owner picks the iPhone's 70 lb goal
  from the updated comparison. A lost acknowledgement and restart
  leave the accepted revision unchanged.
- The iPhone clears the goal while a 95 lb edit without a reliable
  decision time is pending in the browser. Switching browser accounts
  exposes no training, preferences or pending comparison to the other
  account. The original owner can cancel, reload and accept the clear.
- A third browser profile restores an older, incompatible exercise.
  Cancelling the **Keep both copies** prompt leaves every server record
  and revision unchanged. Confirming it preserves the older 60 lb goal,
  leaves the original decision intact and counts the shared workout once.
- SQLite, IndexedDB and PostgREST must agree on all nine space tables,
  the private settings and both cursors. Pending and refused queues must
  be empty.

On a desktop, `node scripts/ios-supabase/goal-browser.ts` exercises the
web side with two isolated Chromium sessions and PGlite. It also simulates
a mismatched release and checks that the version probe is the only data
request. When one browser changes the goal during the other browser's
review, confirming the stale selection must leave the records and
revisions unchanged. The replacement review starts with both choices
unselected. The native test uses real local Auth and PostgREST responses.

## Boundaries

- [Stack setup](../../scripts/ios-supabase/stack.ts) makes a temporary CLI
  home and a unique stack, copies [schema.sql](../../supabase/schema.sql)
  and disables seed files. Only `--goals` adds a second migration generated
  from the [isolated draft](../../src/sync/goal-draft/install.ts) in that
  temporary directory. The CLI uses a separate
  environment. The test reads only loopback API and Mailpit endpoints and a
  public client key from CLI status.
- [Web peers](../../scripts/ios-supabase/browser.ts) start with fresh browser
  storage. Vite builds the test entry in memory without the project config
  or an environment file. Browser traffic is limited to local Auth and
  PostgREST. Only the driver reads Mailpit. All addresses use `example.invalid`.
- [Swift test](../WorkoutKit/Tests/WorkoutKitTests/IsolatedSupabaseTests.swift)
  compiles only with `WORKOUT_ISOLATED_SUPABASE` in Debug on macOS or iOS
  Simulator. The [driver](../../scripts/ios-supabase/phone.ts) supplies local ports and a
  per-run token. The ordered checkpoints also catch an empty Swift test
  selection. The coordination service never supplies database results.
- A normal completion or test exception closes Chromium and destroys that
  named stack and temporary directory. If cleanup fails, use the exact home,
  stack name and directory printed by the runner to finish destroying it.
  Do not clean up unrelated stacks. Treat the temporary directory and raw
  CLI output as private. Save only stage names, versions, revisions, counts
  and timings.

## Recorded results

### Isolated goal protocol on December 28, 2026

Gaius ran the full goal scenario at [`ee04664`](https://github.com/aparke15/workouts/commit/ee04664c23f17e4090ea05868fde1d687a22bfe2).
Each run used its own stack and synthetic accounts. All four completed
the account switch, reopened the original comparison and agreed on the
nine space tables, settings and both cursors.

| Client paired with Chromium | Session storage | Result | Elapsed |
| --- | --- | --- | --- |
| macOS 27.3 | In memory | Passed | 32.6 s |
| macOS 27.3, fresh repeat | In memory | Passed | 29.5 s |
| iPhone 17 simulator, iOS 27.3 | iOS Keychain | Passed | 66.8 s |
| iPhone 17 simulator, iOS 26.3.1 | iOS Keychain | Passed | 69.9 s |

The [follow-up at `04db255`](https://github.com/aparke15/workouts/commit/04db255fb2d71bb143d9c19fdfe277d33cfe60df)
added an explicit confirmation before creating copies. All three
fresh stacks passed, on macOS in 37 seconds, iOS 27.3 in 67 seconds
and iOS 26.3.1 in 71 seconds. Chromium cancelled the prompt, verified
that the records and revisions stayed unchanged, then approved one copy.
The clients agreed on all nine tables and both cursors.

The earlier run at `994d049` covered the same goal conflicts before
the account switch was added. The standard macOS scenario also passed
at that revision in 39.4 s, reaching space and account cursors 22 and 11.

### Existing protocol on December 27, 2026

On 2026-12-27, Gaius ran [the scenario](../../scripts/ios-supabase/run.ts)
using Node 26.15.0, pnpm 10.29.2, Xcode 27.3, Swift 6.4.4, Supabase
CLI 3.8.0, Auth 2.200.0, PostgreSQL 17.12, PostgREST 16.8 and Mailpit
1.31.3. The browser, Swift client, test fixture and schema all came
from [`811b2cc`](https://github.com/aparke15/workouts/commit/811b2cca57cd2ecc71af6f3072cfd9d1b19e8056).

| Client paired with Chromium | Session storage | Result | Elapsed |
| --- | --- | --- | --- |
| iPhone 17 simulator, iOS 27.3 | iOS Keychain | Passed | 75.2 s |
| iPhone 17 simulator, iOS 26.3.1 | iOS Keychain | Passed | 74.3 s |
| macOS 27.3 | In memory | Passed | 39.7 s |

Each simulator result bundle contained one executed XCTest with zero
failures and zero skips. Both saved the session, reopened the store,
rotated the refresh token and cleared the saved session on sign-out.
The three runs agreed at every comparison. The disposable stacks,
simulators, databases and test output were removed after verification.

The test drops selected HTTP responses *after* the service processes the
request. The clients receive real server responses throughout. Each run
starts from an empty database. All program names and results are synthetic.

| Sequence | Observed on all three platforms |
| --- | --- |
| Browser signup and returning Swift sign-in | Correct codes worked. Wrong, spent and expired codes were rejected. Only Mailpit received email. |
| Browser seed | Three programs including a deletion and one private preference. Space and account cursors were 4 and 1. |
| Empty phone, interrupted download | With a one-row page size, page two was lost. Neither app access nor a direct scoped read exposed a partial program. Reopening SQLite resumed at the last committed revision. |
| Offline edits in both time orders | Swift won the first name and web won the second. The countdown changed on both clients. The refresh token rotated. Space and account cursors reached 9 and 8. |
| Session ended from web | The phone had a finished workout, two logged sets, a rename and a settings edit waiting. Another identity could not claim them. The original owner signed back in. |
| Lost set upload response | Both sets were present on the server before retry. Their revisions remained unchanged after retry. The browser, Swift and PostgREST agreed on all nine space tables and the private settings record. Cursors reached 22 and 11 and stayed there on reread. No pending or refused rows remained. |
| Trainer and client | A direct table write and a client attempt to create a training program were refused. The trainer saw zero, one and zero body entries as the client turned sharing on and off. Removing the offline client closed the old space on reconnect and kept the trainer's program. |
| Lost global sign-out response | The phone stayed closed while sign-out was pending. Reopening completed cleanup. The browser could no longer renew its session. |
| Second account on the same installation | The old anonymous generation was rejected. With local training already present, a partial download left that program editable while incoming programs stayed hidden. After reopening, the second owner had three programs and one day in their personal space, no previous-owner logs or settings and no local program in the trainer space. |

### Earlier runs

The unhosted simulator test at `3b34055` failed on iOS 26.3.1 and 27.3
at the initial Keychain read with
[`errSecMissingEntitlement` (−34018)](https://developer.apple.com/forums/thread/114456).
The macOS run passed in 39.49 seconds. This is why the simulator test
uses its own app host and requires a successful protected Keychain read.

The expanded macOS test at `a8422a0` passed twice in 38.75 and 38.46
seconds. The earlier test at `5bb85fd` passed twice before the finished
workout and second sign-in were added.

## Scope

`pnpm exec vitest run scripts/ios-supabase` checks the desktop driver,
including cleanup and detection of a missing XCTest run. It launches
neither the Supabase CLI nor Swift. The Python runner tests cover
simulator selection and cleanup after boot or test failure.

[The other loopback test](auth-sync.md#local-web-and-iphone-sign-in-rehearsal)
uses a simulated provider. The local Supabase test runs real Auth with
CAPTCHA disabled and email captured locally. It calls the account
service directly. The app's verification sheet, Google callback,
external delivery and signed-device checks in
[the live gate](auth-sync.md#the-live-gate) still need a separate test
environment.
