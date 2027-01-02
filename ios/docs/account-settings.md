# Account settings and test phones

[Back to the iPhone guide](../README.md)

Accounts and sync are on ([auth-sync.md](auth-sync.md)), but an app can only
sign in if its build got the production account settings. They live in one file
that Git ignores: **`ios/Accounts.xcconfig`**.

## Fill in the file

```sh
cp ios/Accounts.example.xcconfig ios/Accounts.xcconfig
```

| Setting | Value | Where to find it |
| --- | --- | --- |
| `WORKOUT_SYNC_HOST` | The project's host, **without `https://`** | Supabase → Project Settings → Data API. Same project as the website's `VITE_SUPABASE_URL` |
| `WORKOUT_SYNC_ANON_KEY` | The publishable key, `sb_publishable_…` | Supabase → Project Settings → API Keys. The website's `VITE_SUPABASE_ANON_KEY` |
| `WORKOUT_SYNC_TURNSTILE_SITE_KEY` | The public site key | Cloudflare → Turnstile. The website's `VITE_TURNSTILE_SITE_KEY` |
| `WORKOUT_SYNC_CAPTCHA` | `YES` | Filled in. Supabase asks for the bot check |
| `WORKOUT_SYNC_GOOGLE` | `YES` | Filled in. Shows "Continue with Google" |
| `WORKOUT_SYNC_VERIFICATION_HOST` | `workout-guy.pages.dev` | Filled in. Serves the [bot check's page](auth-sync.md#email-verification-page) |

The website serves all of these, so they aren't secret. The repository is
public though, so don't commit them or put them in an issue, a log or a
message. **Never use a secret key** (`sb_secret_…` or `service_role`): anyone
can read what's inside an app.

Every checkout and worktree needs its own copy of the file. To compare the
values with the live website, run the
[read-only check](hosted-supabase.md#existing-workout-guy-project).

## Which builds use it

| Build | With the file | Without it |
| --- | --- | --- |
| Release or `AppStore`, for a phone | Accounts work | **The build fails** and names each missing setting |
| Release or `AppStore`, for the simulator | Accounts work, **against production** | Builds with a warning. No sign-in |
| Debug, so also the tests and GitHub's runs | Ignored | No sign-in, except with the synthetic server |

- [Release.xcconfig](../Release.xcconfig) includes the file. Debug uses only
  `Version.xcconfig`, so it can't reach production even if the file is there.
- The values go through [the app's Info.plist](../WorkoutGuy-Info.plist) to
  `LiveSyncConfiguration` and `SignInVerification`.
- [account_settings.py](../scripts/account_settings.py) is the app's last build
  phase. It reads the finished Info.plist, also refuses a secret key or a
  malformed value, and never prints a value. It can't tell whether a
  well-formed value is the right one.

Check a finished app or archive:

```sh
python3 ios/scripts/account_settings.py path/to/WorkoutGuy.app
```

## Install on a test phone

> **Never use the owner's own phone for this.** It holds real workouts under
> the old bundle ID, `com.aparke15.WorkoutGuy`. Use a test phone with nothing
> real on it, and check the identifier before every install. Never delete an
> app from the owner's phone.

> **Never sign `dev.integratedsoftware.workoutguy` with a personal team.** Until
> the company's team exists, test phones use
> `dev.integratedsoftware.workoutguy.test`, as below.
> [Why](privacy-and-release.md#the-final-id-waits-for-the-companys-team).

The Mac needs `ios/Accounts.xcconfig`, and an Apple account for the team in
Xcode → Settings → Accounts. The phone needs Developer Mode and must be
unlocked, connected and trusted.

1. Find the test phone. Compare the name and model with the phone in your hand.

   ```sh
   xcrun devicectl list devices
   ```

2. Set the two parameters, and stop if the phone has the old app. The second
   command must print `OK`.

   ```sh
   DEVICE="identifier of the test phone"  TEAM="team ID"
   apps="$(mktemp)"
   xcrun devicectl device info apps --device "$DEVICE" --json-output "$apps" >/dev/null &&
     ! grep -qi 'com\.aparke15\.WorkoutGuy' "$apps" && echo OK || echo "STOP: wrong phone, or it couldn't be read"
   ```

3. Build, signed, with accounts on. This registers the test ID and this phone
   with the team. It installs nothing. Copy the whole command.

   ```sh
   out="${out:-$(mktemp -d)}"
   info="$(mktemp)"
   xcrun devicectl device info details --device "$DEVICE" --json-output "$info" >/dev/null
   udid="$(plutil -extract result.hardwareProperties.udid raw "$info")"
   xcodebuild build -project ios/WorkoutGuy.xcodeproj -scheme WorkoutGuy \
     PRODUCT_BUNDLE_IDENTIFIER=dev.integratedsoftware.workoutguy.test \
     -configuration Release -destination "platform=iOS,id=$udid" \
     -derivedDataPath "$out" -allowProvisioningUpdates \
     -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$TEAM"
   app="$out/Build/Products/Release-iphoneos/WorkoutGuy.app"
   python3 ios/scripts/account_settings.py "$app"            # The account settings are complete.
   plutil -extract CFBundleIdentifier raw "$app/Info.plist"  # dev.integratedsoftware.workoutguy.test
   git rev-parse HEAD                                        # Write it down with the results.
   ```

4. Install and open it. Only after step 2 printed `OK`.

   ```sh
   xcrun devicectl device install app --device "$DEVICE" "$app"
   xcrun devicectl device process launch --device "$DEVICE" dev.integratedsoftware.workoutguy.test
   ```

   If iOS refuses the install, or the app closes at once, stop and keep the
   message. The test ID also renames WorkoutKit's resource bundle, and no
   signed build has shown yet that a phone accepts that.

5. Repeat steps 1 to 4 for the second phone, then `rm -r "$out"`. The build has
   to run again, because the first one is only signed for the first phone.

- If `udid` stays empty, copy the identifier from Xcode → Window → Devices and
  Simulators.
- A free team's app stops opening after 7 days. Install it again over the old
  one. With a free team, trust the developer on the phone first, in Settings →
  General → VPN & Device Management.
- The test ID doesn't affect sign-in. The return address is its own setting,
  `WORKOUT_SYNC_CALLBACK_SCHEME`, and the Keychain item's name is fixed in
  [SessionVault.swift](../WorkoutKit/Sources/WorkoutSync/SessionVault.swift).
- To iOS the test app and the final app are two apps, each with its own workouts
  and its own sign-in.
- Release hides Sign in with Apple, because a free team can't sign it. To test
  Apple, use `-configuration AppStore` with the company's team and the final ID,
  after [its setup](apple-sign-in.md#setup). The app is then in
  `AppStore-iphoneos`.

Then do the [checks for the owner](auth-sync.md#checks-on-the-test-phones).
