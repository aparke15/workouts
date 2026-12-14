# Workout Guy for iPhone

This build opens a SwiftUI placeholder without a login or a network request.
The shared `WorkoutGuy` scheme links the local `WorkoutKit` package. All you
need for the simulator is full Xcode with the runtime and device below.

## Verify from the repository root

On Gaius the active developer directory is `/Applications/Xcode.app/Contents/Developer`.
The baseline is Xcode 26.3 (17C529), Swift 6.2.4, iOS Simulator SDK 26.2
and an iPhone 17 running iOS 26.3.1 (23D8133). CoreSimulator groups this
runtime under iOS 26.3.

```sh
ios/scripts/verify.sh
```

The script logs the developer directory, tool versions and available devices.
It uses `/usr/bin/python3` to select exactly one available iPhone 17 on iOS
26.3.x. If none or several match, set `SIMULATOR_UDID` to an available
iOS simulator's UDID from the log. The script uses that same device for
boot and testing. To keep the result bundle at a specific location, set
`RESULT_BUNDLE` to a new `.xcresult` path.

To run the steps manually, choose a UDID from the device list.

```sh
xcrun simctl list devices available
udid="${SIMULATOR_UDID:?Set SIMULATOR_UDID to the chosen device}"
swift test --package-path ios/WorkoutKit
xcrun simctl bootstatus "$udid" -b
result_bundle="${RESULT_BUNDLE:-$(mktemp -d)/WorkoutGuy.xcresult}"
echo "Result bundle: $result_bundle"
xcodebuild test -project ios/WorkoutGuy.xcodeproj -scheme WorkoutGuy \
    -destination "id=$udid" -resultBundlePath "$result_bundle" \
    CODE_SIGNING_ALLOWED=NO
```

The boot step waits for SpringBoard so it can accept the test runner launch
on a cold simulator. For a clean check, run the script in two fresh clones.
The package tests run on macOS and again against the simulator's SQLite.
They use synthetic values and a separate temporary directory for each database.
The UI test launches the app and checks the visible `home.title` heading.
The script prints the bundle path before Xcode starts. Retain failed bundles only
when they contain synthetic data.

## Scope

- `WorkoutDomain` takes a clock, calendar and ID source for deterministic workout starts.
- `WorkoutStore` serializes writes with an actor and uses system SQLite3. Version 1
  establishes the migration table. #118 chooses the final binding and workout schema.
- `WorkoutSync` declares a transport protocol only. No service is configured.

## Deferred to #118

- Choose SQLite pragmas and a busy timeout with the final binding.
- Bind text and blobs with `SQLITE_TRANSIENT`.
- Test process termination at transaction boundaries and run W1–W4 in airplane mode.
- Load the TypeScript fixtures from `fixtures/parity/` at the repository root
  once #117 lands. This build has no fixture dependency.

## Maintainer decisions

**iOS 18.0 is pending maintainer decision on #116.** This proposed floor
covers the SwiftUI and concurrency APIs used here while keeping iPhones
that cannot move to iOS 26 eligible. Test the oldest supported device
before confirming the floor.

For device builds, provide an Apple account with access to the signing team,
the team ID, a unique bundle ID, a development certificate with its private key
and a provisioning profile covering the test phone. Xcode can manage the
certificate and profile automatically. Pair and trust the phone, enable
Developer Mode and select the team in Xcode. Keep credentials out of Git.
Confirm the distribution method separately before beta.

Set performance budgets on #116 before beta. On the oldest supported and
a current phone, compare median and worst times for ten cold launches,
ten space switches with typical and year-long histories, and a 100-set
offline workout as described in the [iPhone plan](../docs/specs/iphone-plan.md).
