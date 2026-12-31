# Privacy, support and version

[Back to the iPhone guide](../README.md)

## Policy and support

The policy and support pages are web pages, built from
[privacy.html](../../src/legal/privacy.html) and
[support.html](../../src/legal/support.html). [SupportView.swift](../WorkoutGuy/SupportView.swift)
links to them from the Account tab, the sign-in sheet and the account gate,
so the policy is readable before signing in. Offline, or with no mail app,
the app shows the address and offers to copy it.

When the app stores or sends something new, update the policy, the manifest
below and the App Privacy answers in App Store Connect together.

## Privacy manifest

[PrivacyInfo.xcprivacy](../WorkoutGuy/PrivacyInfo.xcprivacy) covers the app
and WorkoutKit, which is linked into it. There are no third-party SDKs.

| Required reason API | Where | Reason |
| --- | --- | --- |
| UserDefaults | `AccountModel.installation()`, an ID for this install | CA92.1, read only by the app |
| System boot time | `ExerciseDemoPlayer`, time between frames | 35F9.1, elapsed time in the app |
| File metadata, `stat()` | `SyncGate.shared`, tells database files apart | C617.1, files in the app container |

Every collected type is linked to the account, used for app functionality
only and never for tracking. The manifest describes the app with accounts
and sync on, even though `LiveSync.isEnabled` is still `false`.

## Version and build number

[Version.xcconfig](../Version.xcconfig) sets both for every target. App
Store Connect refuses a build number it has already seen for a version, so
**raise `CURRENT_PROJECT_VERSION` by one in that file and commit it before
each upload**. Change `MARKETING_VERSION` for a new release. Don't set
either in Xcode's target settings, which would override the file.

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
