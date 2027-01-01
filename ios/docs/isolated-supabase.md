# Browser and iPhone sync against local Supabase

Run `pnpm ios:supabase` for a focused check of the real Auth and PostgREST
protocols. It uses the web app's Supabase adapter, sync runner and IndexedDB
in Chromium. The second client is the iPhone app's `AccountService`,
`SupabaseSessionTransport` and SQLite store. macOS uses an in-memory
session vault. The simulator run uses a new namespace in the disposable
iPhone's Keychain. The test never selects a physical device.
It builds Debug, so it never reads the production
[account settings](account-settings.md).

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

## Boundaries

- [Stack setup](../../scripts/ios-supabase/stack.ts) makes a temporary CLI
  home and a unique stack, copies [schema.sql](../../supabase/schema.sql)
  as the sole migration and disables seed files. The CLI uses a separate
  environment. The test reads only loopback API and Mailpit endpoints and a
  public client key from CLI status.
- [Web peers](../../scripts/ios-supabase/browser.ts) start with fresh browser
  storage. Vite builds the test entry in memory without the project config
  or an environment file. Browser traffic is limited to local Auth and
  PostgREST. Only the driver reads Mailpit,
  and only the driver's stack control uses the service key, to block an account. All addresses use `example.invalid`.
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

### Later additions

On 2026-12-31 the whole run passed on macOS 27.3 with the in-memory vault, at
[`8972fbc`](https://github.com/aparke15/workouts/commit/8972fbc), in 165 s
including the Swift build. The tools were the ones above.

On 2027-01-01 the whole run also passed on an iPhone 17 simulator with iOS
26.3.1 and the iOS Keychain, at
[`d575557`](https://github.com/aparke15/workouts/commit/d5755570), in 225 s.
Nothing here covers iOS 27 with the later additions, a real iPhone's
Keychain, the CAPTCHA sheet, Google or real emails.

The first scenario has gained two things since the table above. The second
account is deleted from the phone, the reply is lost, and a reopened app
confirms it and clears itself. Another browser still signed in to that
account must then find nothing. Before the trainer removes the client, a set
the client logged on the iPhone must reach the trainer's browser. A set
logged offline must reach nobody once the client is removed.

Two more tests then run on the same stack
([driver](../../scripts/ios-supabase/edges.ts),
[Swift](../WorkoutKit/Tests/WorkoutKitTests/IsolatedSessionTests.swift)).
The driver restarts the local services to change Auth's settings. Data and
keys stay.

### CAPTCHA

Auth runs with [Cloudflare's test secrets](https://developers.cloudflare.com/turnstile/troubleshooting/testing/),
which pass, fail or answer "already spent". It sends Cloudflare the test
secret, a dummy answer and the caller's address, here loopback
([source](https://github.com/supabase/auth/blob/v2.200.0/internal/security/captcha.go)).
This is the only outside address the test contacts.

- **Sending a code:** a failed, spent or missing answer sends no email. The
  phone and the browser stay signed out, keep the email and need a new
  answer. The phone never sends the same answer twice.
- **Checking a code:** Auth 2.200.0 doesn't verify the answer. It signs in
  with a correct code whatever Cloudflare would say, because
  [`/verify` has no CAPTCHA step](https://github.com/supabase/auth/blob/v2.200.0/internal/api/api.go).
  Only the clients ask for a second answer. Guessing codes is limited by
  their expiry and Auth's rate limits. The test expects this, so it fails if
  a later Auth starts to verify.
- Renewing a session needs no answer, so a problem at Cloudflare doesn't
  sign anyone out.

### A refresh token used twice

The stack uses the [hosted defaults](https://supabase.com/docs/guides/auth/sessions):
rotation on and a 10-second reuse interval. The phone renews, then is killed
before it saves the new token.

| The phone's token | Result on iPhone and web |
| --- | --- |
| One renewal behind, within 10 seconds (iPhone only) | Still signed in. |
| One renewal behind, after 10 seconds | Still signed in. Auth sees that its last answer was never used and gives it again. Supabase documents this exception. |
| Two renewals behind, after 10 seconds | The server ends that session. The app asks to sign in again and keeps the unsent changes. On iPhone, another account is refused. The owner signs in and each set goes up once. |

So one kill at a bad moment never signs anyone out. Two behind takes two
renewals that both fail to save. The account's other devices stay signed in.

### Ended sessions and blocked accounts

Access tokens last eight seconds here so that they can run out during the
test. The hosted default is an hour. PostgREST checks the token, not the
session, so it accepts it until then.

| The iPhone is | Signed out everywhere from web | Blocked on the server |
| --- | --- | --- |
| Open, online | Reads and sends until the access token runs out, then locks | The same |
| Open, offline | Training stays open, also past that time. Locks at the first sync after it | Not tested separately. It is the same code |
| Closed | Training opens, as the phone can't know yet. It locks at the first sync, which a launch with a connection starts at once | The same. A correct email code is refused until the account is unblocked |

Locked means that no workout can be read, nothing is sent, and the unsent
changes are kept. After the owner signs in again each set goes up once, and
another account reads none of them. Web behaves the same when blocked.
Signing in to a blocked account, by code or Google, says that it is blocked
and where to write. A session that ends because of a block only asks to sign
in again.
PostgREST allows 30 seconds of clock difference, then refuses the old token.

### Passwords

The apps have none, but Auth accepts one at signup from anyone with the
public key. Without the trigger in `schema.sql`, Auth 2.200.0 keeps that
password if the owner confirms the stranger's signup, and it works from then
on. If the owner asks for their own code first, Auth clears it. The test
covers both, a signup for an existing account, and the listed accounts that
may keep a password. With CAPTCHA on, Auth checks it for signup and for
signing in with a password.

App Review's demo accounts are the listed ones. The test follows
[the owner's steps](../../docs/app-store/review.md#set-up-the-demo-accounts)
with the same scripts and CAPTCHA on. The iPhone then signs in to one with its
password, syncs and signs out. An ordinary account, an unknown address and a
wrong password get the same refusal. New passwords end the old ones and the
sessions they opened.

The simulator test needs its own app host. Without one, the first Keychain
read fails with
[`errSecMissingEntitlement` (−34018)](https://developer.apple.com/forums/thread/114456).

## Scope

`pnpm exec vitest run scripts/ios-supabase` checks the desktop driver,
including cleanup and detection of a missing XCTest run. It launches
neither the Supabase CLI nor Swift. The Python runner tests cover
simulator selection and cleanup after boot or test failure.

[The other loopback test](auth-sync.md#local-web-and-iphone-sign-in-rehearsal)
uses a simulated provider. The local Supabase test runs real Auth with
email captured locally, and with CAPTCHA only in the part that tests it. It
calls the account service directly. The app's verification sheet, Google callback, external
delivery and signed-device Keychain are outside it. See
[what is still open](auth-sync.md#checks-on-the-test-phones).
