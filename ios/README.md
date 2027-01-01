# Workout Guy for iPhone

Build a program and log workouts in SwiftUI, online or offline. Without an
account, workouts are stored on this iPhone, in Application Support. Signing in
is optional and adds sync and coaching. Builds for a phone need the
[account settings](docs/account-settings.md). Debug builds and the tests never
use them and sign in only to a synthetic server.

## Run the app

Open [WorkoutGuy.xcodeproj](WorkoutGuy.xcodeproj) in full Xcode, select the
shared WorkoutGuy scheme and choose an iPhone simulator. The app links the
local [WorkoutKit package](WorkoutKit/Package.swift). A simulator needs no
personal signing team.

Run a few tests while editing, then everything on one iOS version before
merging. GitHub's Macs do both:

```sh
gh workflow run ios-tests.yml --ref my-branch -f ios=26 -f tests="--filter 'testReplayV2|testKillBeforeCommit'"
gh workflow run ios-tests.yml --ref my-branch -f ios=26
```

On a Mac, `ios/scripts/verify.sh` runs the same tests with the same selectors.

See [verification](docs/verification.md) for running the tests on GitHub or
Gaius, runtime selection, fresh simulators, two-pass checks, result bundles
and test isolation.
Use [synthetic fixtures](../fixtures/parity/README.md) for every rehearsal.

## Find a feature

| Area | Guides |
| --- | --- |
| Workout | [Navigation](docs/navigation.md), [logging controls](docs/controls.md), [offline training and recovery](docs/training.md), [equipment and timers](docs/equipment-and-timers.md) |
| Programs | [Week navigation and editing](docs/program-editing.md), [lineup, drafts, set types and results](docs/programs.md), [workout corrections](docs/workout-corrections.md) |
| Progress | [Using the app](docs/feature-guide.md), [weekly trends](docs/weekly-progress.md), [exercise history](docs/exercise-history.md), [muscle maps](docs/muscle-map.md), [body measurements](docs/body-measurements.md) |
| Library | [Guides](docs/guides.md), [demo player](docs/demo-player.md) |
| Account | [Files and settings](docs/files-settings.md), [phone backups and program files](docs/phone-backups.md), [themes](docs/themes.md), [trainer and client](docs/trainer-client.md), [accounts and sync](docs/auth-sync.md), [Sign in with Apple](docs/apple-sign-in.md) |
| Release | [Privacy manifest, version and bundle ID](docs/privacy-and-release.md), [device setup](docs/device-setup.md), [account settings and test phones](docs/account-settings.md) |
| App Store | [Screenshots](AppStore/README.md), [listing and review](../docs/app-store/README.md) |
| Design | [Theme coverage](docs/ui-polish.md), [visual comparisons](docs/offline-training.md) |

## Architecture

- `WorkoutDomain` contains Foundation-only workout rules, validation, import and backup planning.
  Callers supply the time, calendar and ID source.
- `WorkoutStore` owns the SQLite database. Training commands return snapshots only after SQLite commits.
- `WorkoutSync` holds accounts, replication and coaching. Release builds use Supabase, Debug builds a synthetic server.

[SQLite and domain parity](docs/store-and-parity.md) explains local writes.
Read [replication and first load](docs/replication.md) and
[account recovery and goal review](docs/account-recovery.md) for the sync
protocol. [The isolated Supabase test](docs/isolated-supabase.md) exercises
both clients against a disposable local database. [Authentication](docs/auth-sync.md#the-live-gate)
lists what has been checked and what is left.

## Before wider testing

Review [device setup and maintainer decisions](docs/device-setup.md), the
[recovery rehearsal](../docs/specs/iphone-cutover.md), the
[coverage checklist](../docs/specs/iphone-personal-coverage.md) and the
[migration plan](../docs/specs/iphone-plan.md). Keep production data and
signing credentials out of this repository.
