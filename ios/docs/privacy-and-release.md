# Privacy manifest, version and bundle ID

[Back to the iPhone guide](../README.md)

## Policy and support

The policy and support pages are web pages, built from
[privacy.html](../../src/legal/privacy.html) and
[support.html](../../src/legal/support.html). [SupportView.swift](../WorkoutGuy/SupportView.swift)
links to them from the Account tab, the sign-in sheet and the account gate,
so the policy is readable before signing in. Offline, or with no mail app,
the app shows the address and offers to copy it. The card on the Account tab
also credits RepDB for the exercise data. Its license asks for that link, in
those words.

## Privacy manifest

[PrivacyInfo.xcprivacy](../WorkoutGuy/PrivacyInfo.xcprivacy) covers the app
and WorkoutKit, which is linked into it. There are no third-party SDKs.
When the app stores or sends something new, update the manifest, the privacy
policy and the [App Privacy answers](../../docs/app-store/answers.md) together.

| Required reason API | Where | Reason |
| --- | --- | --- |
| UserDefaults | `AccountModel.installation()`, an ID for this install | CA92.1, read only by the app |
| System boot time | `ExerciseDemoPlayer`, time between frames | 35F9.1, elapsed time in the app |
| File metadata, `stat()` | `SyncGate.shared`, tells database files apart | C617.1, files in the app container |

Every collected type is linked to the account, used for app functionality
only and never for tracking. The manifest describes the app with accounts
and sync on, which is how it ships.

Workout notes and trainer replies are declared as both Emails or Text
Messages and Other User Content. Apple's [privacy details](https://developer.apple.com/app-store/app-privacy-details/)
count private messages between users inside an app as text messages.

## Version and build number

[Version.xcconfig](../Version.xcconfig) sets both for every target. App
Store Connect refuses a build number it has already seen for a version, so
**raise `CURRENT_PROJECT_VERSION` by one in that file and commit it before
each upload**. Change `MARKETING_VERSION` for a new release. Don't set
either in Xcode's target settings, which would override the file.

## Bundle ID, and the phone with the old one

The app is `dev.integratedsoftware.workoutguy`. Builds before version 1.0.0
were `com.aparke15.WorkoutGuy`. iOS treats the two as different apps, each
with its own workouts, settings and Keychain items. A normal build installs
next to an old one and starts empty.

### The final ID waits for the company's team

**Never sign `dev.integratedsoftware.workoutguy` with a personal team.** Signing
with `-allowProvisioningUpdates`, or pressing Run in Xcode, registers the ID for
that team. An ID belongs to one team only, and a personal team has no page to
release it, so Apple could refuse it to the company. See Apple's forums:
[855896](https://developer.apple.com/forums/thread/855896),
[843925](https://developer.apple.com/forums/thread/843925),
[836097](https://developer.apple.com/forums/thread/836097).

Until the company's team exists, test phones use
`dev.integratedsoftware.workoutguy.test`, set only
[on the command line](account-settings.md#install-on-a-test-phone).
Simulator and unsigned builds register nothing and can use the final ID.

**Never delete the old app until the restored data has been checked in the
new one.** Deleting an app deletes its workouts.

### Update the old app in place

Use this to re-sign or update a phone that has the old app. Export a backup
first (**Account → Backups → Export to Files**). Like every build for a phone,
this one needs the [account settings](account-settings.md), and it can sign in.
Don't sign in on a phone with real workouts during a test: signing in moves them
into that account. Then build with the old ID
on the command line, signed by the same team that signed the installed app:

```sh
xcodebuild build -project ios/WorkoutGuy.xcodeproj -scheme WorkoutGuy \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$TMPDIR/old-id" -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=<team ID> PRODUCT_BUNDLE_IDENTIFIER=com.aparke15.WorkoutGuy
app="$TMPDIR/old-id/Build/Products/Release-iphoneos/WorkoutGuy.app"
plutil -extract CFBundleIdentifier raw "$app/Info.plist"   # com.aparke15.WorkoutGuy
xcrun devicectl device install app --device <device ID> "$app"
```

Check the printed ID before installing. Install over the old app without
deleting it. If iOS refuses the install, stop: don't delete the app to get
past the error. Keep the old ID out of the project file.

The override also renames WorkoutKit's nested resource bundle. On a
simulator the update kept every record and the app found its resources.
A simulator doesn't check signing. The
[test phones](account-settings.md#install-on-a-test-phone) use the same override
with their own ID, so wait until the app opens there and shows exercise guides
and demos before you do this on a phone with real workouts.

### Move to the new app

1. In the old app, finish or discard any workout in progress. Choose
   **Account → Backups → Export to Files** and save the file outside the app,
   such as in iCloud Drive.
2. Install the new app. Both apps are now on the phone.
3. In the new app, before logging or changing anything, choose
   **Account → Backups → Restore from Files** and pick that file. Choose
   **Include account records**, which brings body weight, saved timers and
   settings. Turn on **This is my backup** and tap **Restore records**.
   This works signed in or not:
   - **Signed out**, the records stay on this iPhone. Signing in later moves
     them into the account.
   - **Signed in**, they go into the account and sync. Open your own
     programs first. The file can't be restored into a trainer's or a
     client's space.
4. Compare the two apps: programs, the current week, recent workouts and
   their notes, body weight, timers and settings.
5. Log only in the new app from then on. Delete the old app only after
   step 4, and keep the backup file.

Details of a restore are in [phone backups](phone-backups.md).

## Export compliance

`ITSAppUsesNonExemptEncryption` is `NO`. The app uses only Apple's own
encryption: HTTPS, the Keychain, file protection and SHA-256 for sign-in.
Review this before adding any other encryption.

## Check a build

```sh
app=path/to/WorkoutGuy.app
plutil -p "$app/PrivacyInfo.xcprivacy"
plutil -p "$app/Info.plist" | grep -E 'CFBundleShortVersionString|CFBundleVersion|NonExempt'
```

After archiving, Xcode's Organizer can also generate a privacy report.
