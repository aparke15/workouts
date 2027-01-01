# Build and verify on GitHub or Gaius

[Back to the iPhone guide](../README.md)

## Verify on GitHub

[ios-tests.yml](../../.github/workflows/ios-tests.yml) runs this suite on
GitHub's Macs, on iOS 18, the oldest version the app supports, iOS 26 and
iOS 27. Pushing a `release/ios-*` branch starts it. For any other branch,
push it and start the run by hand. The branch needs the workflow file, so
merge `main` into an older one first. The
[checks of a pull request](../../.github/workflows/test.yml) only cover the web
app and the shared fixtures, so link the iPhone run in the pull request.

```sh
# Everything on one iOS version: 27, 26 or 18
gh workflow run ios-tests.yml --ref my-branch -f ios=27
# Everything on all three, as for a release
gh workflow run ios-tests.yml --ref my-branch
# A few tests, with the selectors of verify.sh
gh workflow run ios-tests.yml --ref my-branch -f ios=27 -f tests="--filter 'testReplayV2|testKillBeforeCommit'"
gh workflow run ios-tests.yml --ref my-branch -f ios=26 -f tests="-only-testing:WorkoutGuyUITests/GymTrainingTests"
# Find the run and follow it
gh run list --workflow ios-tests.yml --branch my-branch
gh run watch RUN_ID --exit-status
```

The run's page lists every failed test, with its message if it ran on a
simulator. The log of the `swift` job has the messages of Swift tests. Each
simulator job with a failure also uploads its result bundle, with
screenshots, for two weeks: `gh run download RUN_ID -p 'xcresult-*'`.

A green run can name tests that ran twice. The simulator sometimes loses a
touch ([below](#lost-touches)). The run's page shows the line in the log that
proves it and how the first try failed. Its result bundle is uploaded too.

When GitHub drops a job, or a test fails that your change can't affect,
repeat only those jobs within three days: `gh run rerun RUN_ID --failed`.
The report then joins the new results with the ones that passed before.
A repeat runs the workflow of the same commit. For a newer workflow, merge
`main` into the branch and start a new run.

The account gets five Macs at once, shared by all runs of all branches. A
full run on one iOS version has three parts on three Macs, so two are left
for shorter jobs. On all versions it takes all five: each version has five
parts, and each Mac gets one part of every version, so they finish at about
the same time. That takes two and a half to three hours if no other run needs
a Mac. Shorter jobs then wait for the next free Mac.

Sometimes it is a job's turn, but GitHub has no machine for it. On December
31, 2026 such jobs started 4 to 30 minutes late, and three were dropped after
15 to 19 minutes. A dropped job is shown as cancelled and has no log. The run
is then red, but `report` lists the job under "GitHub had no Mac for these
jobs". That is not a test failure. The command above repeats it, with any
other job that failed. Jobs that only waited for their turn weren't dropped,
even after 47 minutes.

Run a few tests while working, everything on one iOS version before a
merge, and leave all versions to the release branch.

A focused run builds and tests on one Mac for each iOS version. If a Swift
test fails there, the simulator tests don't start. A full run has these jobs:

| Job | What it does |
| --- | --- |
| `plan` | Checks the inputs, [the scripts](../scripts/test_ci.py) and whether [the visual tests](../VisualTests/test_exports.py) still fit the app's code, then picks the jobs ([ci.py](../scripts/ci.py)) |
| `swift` | All Swift tests on the Mac itself |
| `build` | One build for each iOS version, which every part of that version tests |
| `iOS 27, part 1/5` … | A fifth of the UI tests on a fresh simulator. The first part also has the unit tests |
| `report` | Joins the results, lists the failures and is red unless everything passed |

`report` replaces the checks at the end of `verify.sh`. It fails if a test
that any part discovered failed, never ran or ran twice, if a job stopped
before it had results, or if there are fewer tests than the minimum counts
below. A test may be left out of the simulator only if it ran in `swift`.

| | GitHub image | Xcode | Simulator |
| --- | --- | --- | --- |
| iOS 27 | `xcode-27` | 27.3 | iPhone 17 on the newest iOS 27 there, now 27.2 |
| iOS 26 | `macos-26` | 26.6 | iPhone 17 on the newest iOS 26 there, now 26.5 |
| iOS 18 | `macos-15` | 26.3 | iPhone 16 on the newest iOS 18 there, now 18.6 |

GitHub's Xcode 27 machines have no iOS 26, and an iOS 26 downloaded onto
them [shuts down partway through a run](https://github.com/actions/runner-images/issues/15374).
So the app also has to build with Xcode 26. When GitHub drops an Xcode from an
image, the jobs stop at the first `xcodebuild`. Change its path in `ci.py`.

### iOS 18

Some taps that work on iOS 26 miss on iOS 18:

- A text field in a form has the frame of its whole row. Tap it with
  `focus()` or `focus(atEnd: true)`, not `tap()`.
- The back button has no identifier. Use `backButton`.
- The home bar takes taps on the lowest 20 points of the screen
  (`isUnderHomeBar`). Scroll first.
- An alert ignores taps for about half a second while it opens. Call
  `letAlertOpen()` first. The helpers that tap a button by its name do.

### Lost touches

Now and then the simulator loses a touch. The button lights up, but the app
never hears that the finger was lifted, so the test fails at its next step.
This failed three tests in the first five full runs, which made about 33,000
touches. A run on all three versions makes about 15,000, so most of them would
fail for this alone.

XCTest makes a new virtual finger for each touch. Sometimes its first event
arrives before the system knows that finger. The system then makes two records
of it. One gets the start of the touch, and the other gets the rest and skips
it. The simulator's log says so, here without thread and process numbers:

```text
2027-01-01 01:56:19.248563 [com.apple.BackBoard:HID] unknown senderID: 0x102C22A4000C7
2027-01-01 01:56:19.250596 [com.apple.BackBoard:HID] we already have a service for senderID:102C22A4000C7
2027-01-01 01:56:19.251483 [com.apple.BackBoard:TouchEvents] *** unknown digitizer <BKIOHIDService: 0x600002c39580; …>
2027-01-01 01:56:19.252093 [com.apple.BackBoard:TouchEvents] didn't see a previous touch down or range-in event for pathIndex:2; skipping event
```

The last line comes once for every event that was skipped. In 44,000 touches it
only appeared when one was lost. The other lines can also appear when nothing
was lost.

After a failure `verify.sh` reads that log, which takes one or two seconds for
each failed test:

- A UI test that failed while the system skipped a touch runs once more on the
  same simulator. The second result counts.
- Without that line, or if the log can't be read, the test has failed.
- If more than three tests of a run needed a repeat, the run is red. That is
  unlikely to be chance, and a real fault must not hide behind repeats. Look
  for what these tests have in common. If there is nothing, repeat one of their
  jobs: `gh run rerun --job JOB_ID`.

This only works with one simulator at a time (`SIMULATOR_WORKERS=1`), as on
GitHub. To look for the line in a result bundle, on a Mac:

```sh
xcrun xcresulttool export diagnostics --path ios18-5of5.xcresult --output-path logs
log show --archive "$(find logs -name system.logarchive | head -1)" \
  --predicate 'subsystem == "com.apple.BackBoard" AND eventMessage CONTAINS "skipping event"'
```

### GitHub's Macs

These machines have 3 cores and 7 GB of memory, so the workflow uses some
settings of `verify.sh` that Gaius doesn't need:

| Setting | Effect |
| --- | --- |
| `SIMULATOR_SLIM=1` | Starts the simulator without the iOS services the app doesn't use, such as widgets, Siri and iCloud. A normal one overloads the machine for ten minutes or longer. [slim.py](../scripts/slim.py) has the list. Shorten it when the app starts to use one of them. It also turns off iOS's two noisiest logs, which makes UI tests up to a quarter faster |
| `SIMULATOR_WORKERS=1` | One simulator at a time, not up to three |
| `SIMULATOR_IOS=27` | An iPhone 17 on the newest iOS 27, not the one Gaius has. For 18 it's an iPhone 16 |
| `--build`, `--products`, `--part`, `--report` | Build once, test one part of the suite on each machine, and write what ran for `report` |

A UI test passes on these Macs too if it waits for what it needs, not for a
fixed time. Ask `settlesOnScreen()` before a tap that follows something
moving, such as a closing sheet. Check typed text with `expectText()`,
because `typeText` can return before the app has taken in the last keys.

On iOS 27 a test that signs in sometimes takes up to half an hour longer, but
still passes. In about one of 200 sign-ins XCTest counts one animation too
many. It then waits up to two minutes for each tap until the app restarts, and
logs `App animations complete notification not received`. The app is at rest
meanwhile, so it needs no fix.

## Verify from the repository root

On Gaius the active developer directory is `/Applications/Xcode.app/Contents/Developer`.
The baseline is Xcode 27.3 (27C47), iOS Simulator SDK 27.3
and an iPhone 17 running iOS 26.3.1 (23D8133). CoreSimulator groups this
runtime under iOS 26.3.

```sh
ios/scripts/verify.sh
```

The full run before a merge belongs on GitHub. Gaius does one run at a time,
so use it for quick rebuilds while editing Swift, the visual tests, and iOS
26.3 or 27.3.

The default runs every test once, about 45 minutes on Gaius. It builds into
empty scratch directories, runs SwiftPM with four workers, and creates and
deletes a fresh simulator. Add `--passes 2` to repeat everything on a second
fresh simulator from the same build. Use it for changes to shared test
helpers, the runner or the Xcode version. Look for one flaky test by
repeating that test alone.
The UI target distributes classes across up to three workers. Training
journeys share helpers and have four classes so long tests can overlap.

`SIMULATOR_UDID` selects the build device and the device type and runtime
for the disposable test devices. The selected device is never erased.
By default select the only available iPhone 17 on iOS 26.3.x.
To test on iOS 27.3, set `SIMULATOR_UDID` to the iPhone 17 on iOS 27.3
from `xcrun simctl list devices available`. The [visual tests](offline-training.md)
use an iPhone 14 on iOS 27.3 and keep the older references separate.
`RESULT_BUNDLE=/tmp/review.xcresult` puts the Xcode result there, and a
second pass at `/tmp/review-2.xcresult`. Use fresh paths. Swift xUnit XML and Xcode
discovery JSON remain in the printed verification directory.

Runs queue on the Mac in the order they started, focused ones too, so agents
don't slow each other down or poll for a quiet moment. A waiting run prints
which one is ahead and needs no attention, so start it in the background.
Runs that were killed lose their place. It then checks for 15 GB of free
disk. `VERIFY_NO_QUEUE=1` skips both. Other `xcodebuild` commands, including
the visual tests, don't queue.

Now and then a new simulator hangs in its first boot. After 10 minutes the
script deletes it and tries once more with a new one. If that one hangs too,
or `simctl` stops answering, the run fails and leaves the queue. Then restart
the simulator service with
`killall -9 com.apple.CoreSimulator.CoreSimulatorService`. That stops every
simulator on the Mac, so check first that nobody else is using one.

Focused review runs once. Supply either selector or combine them to run
both platforms. Repeat selectors to include more tests. Each Swift filter must match
a discovered Module.Class/method name. Use regex syntax supported by
both Python and SwiftPM.

```sh
ios/scripts/verify.sh --filter 'testReplayV2|testKillBeforeCommit'
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/GymTrainingTests/testGymFloorKilogramExerciseOverride
```

Each full pass checks the current Swift and Xcode discoveries against the
actual results. The original 390 host tests, 386 simulator units and 68 UI
journeys are minimum counts. Of those original units, 32 pure cases run on
the host alone. The full inventory grows as tests are added.
See [verify.py](../scripts/verify.py) for the selection. Keep rule, JSON,
clock and formatting tests on the host. Keep bundle loading, simulator
Keychain and SQLite integration on iOS too, including tests that reach
SQLite through helpers. Three process-kill tests and a temporary Keychain
test require macOS. The runner fails on missing results or duplicate IDs.
When moving tests, compare identities and review exclusions and minimum
counts. New methods run on the simulator by default.

For changes outside `ios/` and `fixtures/`, skip the iPhone tests when the
desktop checks also confirm that generated parity and replication inputs are
unchanged. Run them if either input changes.

### Comparing iOS versions

A run on all versions on GitHub tests one commit on iOS 18, 26 and 27. Each
version has its own Xcode there, so when a test fails on only one of them, the
cause can be iOS or Xcode. To tell them apart, repeat that test on Gaius, where
one Xcode has both iOS 26.3 and 27.3:

```sh
xcrun simctl list devices available
# Set IOS26 and IOS27 to the corresponding iPhone 17 UDIDs from that list.
SIMULATOR_UDID="${IOS26:?choose the iOS 26.3 device}" ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/GymTrainingTests
SIMULATOR_UDID="${IOS27:?choose the iOS 27.3 device}" ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/GymTrainingTests
```

Write down the first step that fails, and whether it fails again on a fresh
simulator.

For changes to backup and import, the [recovery rehearsal](../../docs/specs/iphone-cutover.md)
uses temporary stores to check the web and Swift exports in both directions.
It runs separately from the simulator journeys.

### Network guard

The guarded UI tests check the visible `home.title` heading and launch with
`-checkOfflineLaunch`. In Debug this installs a URLProtocol before the first
scene and fails on HTTP(S) loads routed through it. The test checks that the
guard is active on launch and relaunch. It stays installed throughout training.
The simulator stays online.
Custom networking stacks, background sessions and physical airplane mode
are outside this check.
The script prints the bundle path before Xcode starts. Retain failed bundles only
when they contain synthetic data.
