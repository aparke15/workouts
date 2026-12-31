What App Review expects for privacy and support (guidelines 1.5 and 5.1.1), plus the release settings that need no developer account.

**Merging puts the new policy and support page in production. Wait for the owner's OK on the policy text first.**

Preview: [privacy policy](https://feat-privacy-and-support.workout-guy.pages.dev/privacy), [support](https://feat-privacy-and-support.workout-guy.pages.dev/support).

## What changed

- **Policy**: rewritten for the web app and the iPhone app, made by Integrated Software, LLC.
- **Support page**: new `/support.html` with contact, export and account deletion steps, and rules for suggested exercises. The web sign-in page and account tab link to it.
- **Contact**: support@integratedsoftware.dev is written in the pages. `VITE_CONTACT_EMAIL` is gone, so the old value in the hosting settings no longer does anything.
- **iPhone links**: policy, support, email and version in a new card on the Account tab (`SupportView.swift`). Policy and support are also on the sign-in sheet and the account gate. Offline, or with no mail app, the app shows the address and offers to copy it.
- **Privacy manifest**: `PrivacyInfo.xcprivacy`.
- **Version**: 1.0.0 (1), set only in `ios/Version.xcconfig`. To raise the build number, edit that file (`ios/docs/privacy-and-release.md`).
- **Export compliance**: `ITSAppUsesNonExemptEncryption` is `NO`. The app uses only Apple's HTTPS, Keychain, file protection and SHA-256.
- **Bundle ID**: `dev.integratedsoftware.workoutguy`, with matching IDs for the UI tests and the Keychain service. `ios/docs/privacy-and-release.md` covers updating a phone that has `com.aparke15.WorkoutGuy` and moving it to the new app.

The signing team, entitlements and `LiveSync.isEnabled` are unchanged.

## Data, policy and manifest

For the App Privacy answers. Every row is linked to the user, used for App Functionality only, and not used for tracking. It describes version 1 with accounts and sync on.

| Data | Where the policy says it | Manifest type (`NSPrivacyCollectedDataType…`) | App Store Connect |
| --- | --- | --- | --- |
| Email address | What we store: your account | `EmailAddress` | Contact Info, Email Address |
| Name from Google; the name a trainer gives a client's space | What we store: Google; trainer and client links | `Name` | Contact Info, Name |
| Account ID, Google account ID | What we store: your account; Google | `UserID` | Identifiers, User ID |
| Body weight, body fat, weekly check-ins | What we store: body weight; check-ins | `Health` | Health & Fitness, Health |
| Programs, exercises, goals, workouts, logged sets and times | What we store: your training | `Fitness` | Health & Fitness, Fitness |
| Workout notes and trainer replies | What we store: your training | `EmailsOrTextMessages` and `OtherUserContent` | User Content, Emails or Text Messages; User Content, Other User Content |
| Check-in text | What we store: check-ins | `OtherUserContent` | User Content, Other User Content |
| Account type, settings, saved timers, trainer links, invite codes, sharing choices, Google picture link, IP address and device details in provider logs | What we store: account, settings, links, technical data | `OtherDataTypes` | Other Data |

Not declared, and why:

- **Suggested library exercises**: only the web app can send them.
- **Support emails**: written and sent in the person's own mail app.
- **YouTube demo search**: opens in the browser or the YouTube app. The app doesn't record it.
- **Photos**: only a link to the Google picture is stored, never an image.
- **Install ID, rest alerts, saved files**: we never receive them.

| Required reason API | Where | Reason |
| --- | --- | --- |
| UserDefaults | `AccountModel.installation()` | CA92.1 |
| System boot time | `ExerciseDemoPlayer` | 35F9.1 |
| File metadata, `stat()` | `SyncGate.shared` | C617.1 |

These were checked against Apple's current list and the symbols in the Release binary, and no others were found. `fileSizeKey`, used on a picked backup file, isn't on Apple's list.

## Sentences that later changes must update

- **Leaving a trainer**: the policy says to use the web app, because the iPhone can't do it while signed in.
- **Sign in with Apple**: add its data under "What we store", "Signing in" and "Service providers".
- **Suggesting an exercise for the shared library**: the policy says "(web app)". The iPhone will need its own row in the manifest if it can send them.
- **Report a problem button**: extend "To report one, email …" on the support page.
- **Restoring while signed in on iPhone**: still off. The support page doesn't mention it. `ios/docs/privacy-and-release.md` says to restore before signing in.

## Tests

Run on `c335850`, which includes `main` up to #283:

- `pnpm typecheck`: passed.
- `e2e/google.spec.ts`, `e2e/backup.spec.ts`, `e2e/large-text.spec.ts`: 14 of 14 passed. The first covers the policy and support links, signed out and signed in.
- `scripts/app-store`, `scripts/ios-library/sign-in.test.ts`, `src/ui/format.test.ts`: 18 of 18 passed.
- Unsigned Release build for a device: succeeded. The built app has the manifest with all 8 data types and 3 API reasons, 1.0.0 (1), `ITSAppUsesNonExemptEncryption` false, the new bundle ID and iOS 18.0 as the minimum.

Run before that merge, and not repeated since:

- `SupportLinkTests` (3 new iPhone journeys): passed, outside the queue in a scratch copy of the same iPhone source.
- In the simulator without test hooks: the policy link opened the live page in Safari, and the email link was refused because there is no mail app.
- Bundle ID on a simulator: logged a set in a build of `main`, then installed this branch with `PRODUCT_BUNDLE_IDENTIFIER=com.aparke15.WorkoutGuy` over it. The records were identical (same checksum) and the workout reopened. The new ID installed as a separate, empty app. A guide test passed under the override. No physical phone was used.
- The full iPhone suite hasn't run on this branch yet.

## Screenshots

[Evidence branch](https://github.com/aparke15/workouts/tree/ios/privacy-support-evidence): account card, no mail app, offline, sign-in, first sign-in, large text and the web pages.

🤖 Generated with [Claude Code](https://claude.com/claude-code)
