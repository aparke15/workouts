# Sign in with Apple

[Back to the iPhone guide](../README.md)

Apple's [guideline 4.8](https://developer.apple.com/app-store/review/guidelines/#login-services)
asks an app with Google sign-in to also offer a login that lets people keep
their email address private. The code is in both apps and switched off.
Nothing here has been tested against Apple, because the company's developer
account doesn't exist yet. Follow [the setup](#setup) once it does.

Signing in stays optional on iPhone. Apple is one more way to do it from the
Account screen. The app keeps working without an account.

## How it works

| | iPhone | Web |
| --- | --- | --- |
| Screen | Apple's button and sheet ([AppleSignIn.swift](../WorkoutGuy/AppleSignIn.swift)) | "Continue with Apple" on [Welcome](../../src/ui/screens/Welcome.tsx) |
| Exchange | ID token to `/auth/v1/token?grant_type=id_token` | Supabase's redirect (PKCE), as for Google |
| Replay protection | Apple gets the SHA-256 of a one-time nonce, Supabase the raw value | Supabase's own |
| Apple client ID | the App ID (bundle ID) | the Services ID |
| Shown when | the build uses the `AppStore` configuration and has its [account settings](account-settings.md) | `VITE_APPLE_SIGN_IN=true` |

**Build configurations.** A free Apple team can't sign the Sign in with Apple
entitlement. Debug and Release leave it out and hide the button, so they still
install on a phone with such a team. `AppStore` is Release plus the
entitlement and the button. The scheme's Archive action uses it. When you
change a Release setting of the app, such as the bundle ID, change `AppStore` too.
[A test](../../scripts/ios-library/apple-build.test.ts) compares them.

**Hidden addresses.** A person can give us a random
`@privaterelay.appleid.com` address that forwards to theirs. Both apps show
such a trainer as "your trainer", with the random part under the name in the
list of spaces. The web account tab says "signed in with Apple". Clients were
always shown by the name their trainer typed. Codes sent to a hidden address
arrive only after [step 6](#setup).

**Names.** The iPhone asks Apple for the address only. Web can't: Supabase always
asks for `email` and `name`. Apple sends the name, which the person can edit,
only when they first allow the app. Supabase saves it in the user's metadata as
`name` and `full_name` ([its code](https://github.com/supabase/auth/blob/master/internal/api/provider/apple.go)),
although its guide says the name isn't available there. Neither app reads it,
and deleting the account deletes it. The privacy policy has to mention it.

**A second account.** Supabase joins sign-ins that share an email address.
Someone who used email or Google before and now hides their address gets a new,
empty account. Both sign-in screens warn about this. The first screen of a
new Apple account says it's new and offers "Use my other account", which signs
out. On iPhone, programs saved before sign-in stay out of the new account until
the person chooses an account type.

**When it doesn't work.** Closing Apple's sheet returns to the sign-in screen
without an alert. A phone with no Apple Account gets a message pointing to
Settings and to email.

**Access removed in Apple's settings.** The app checks when it opens, when it
returns to the foreground and when iOS reports a change. If Apple was the only
way into the account, the iPhone closes it, ends the server session and asks
the person to sign in again. Unsent edits stay for that person. An account that
also has email or Google stays open. Only Apple's explicit "revoked" counts,
because "not found" also means a different Apple Account on the phone. The web
app has no such check, so a web session continues until it ends by itself.

## Deleting an account

Apple's [TN3194](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple)
asks an app to revoke its Apple tokens when an account is deleted.

We store no Apple token. Right before the deletion, the iPhone shows Apple's
sheet once more and gets an authorization code that works once, for five
minutes. The server function [apple-revoke](../../supabase/functions/apple-revoke/revoke.ts)
swaps it for a refresh token and revokes that at once. It checks the caller's
session with Supabase Auth, and it leaves the access alone if the code belongs
to another Apple Account. It needs Apple's private key, which is why it can't
be in the app. It changes no data and needs no table.

The deletion must never depend on this. If the person closes the sheet, or
Apple or the function refuses, delete the account anyway and point to
[Apple's steps](https://support.apple.com/102571), as TN3194 says.

On iPhone the confirmation says that Apple asks first. `AccountModel.deleteAccount`
calls `revokeAppleBeforeDeletion` in the deletion's own step of the queue, just
before the server deletes the account. Offline nothing is deleted, so Apple's
sheet doesn't appear.

If Apple's access couldn't be ended, the ending links to Apple's steps: in the
sheet, or in the notice when the server's answer comes later. That can be after a
relaunch, so the app saves one yes-or-no value for it. If the server refuses the
deletion after Apple's access ended, the app closes an Apple-only account as it
does for access removed in Settings. Signing in with Apple again reopens it.

The web app can't get a code without leaving the page in the middle of a
deletion, so its delete sheet links to Apple's steps instead. The owner chose this
for version 1.

## Setup

Do these in order. Keep the key, the secrets and the IDs of the Supabase
project out of this repository.

1. **App ID.** [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list)
   → the app's identifier, `dev.integratedsoftware.workoutguy` → turn on **Sign in with Apple** → "Enable as a primary App ID".
2. **Services ID**, for web. Identifiers → + → Services IDs. Use a different
   identifier, such as `dev.integratedsoftware.workoutguy.web`. People see its description on
   Apple's page, so call it "workout guy". Turn on Sign in with Apple →
   Configure: the primary App ID from step 1, domain `<project>.supabase.co`,
   return URL `https://<project>.supabase.co/auth/v1/callback`.
3. **Key.** Keys → + → Sign in with Apple → the same primary App ID. Apple
   lets you download the `.p8` file once. Store it in a password manager
   and note the Key ID and your Team ID.
4. **Supabase** → Authentication → Sign In / Providers → Apple:
   - **Client IDs**: the Services ID **first**, then the App ID, separated by a
     comma. Supabase uses the first one for the web redirect and accepts any of
     them from the iPhone ([its docs](https://supabase.com/docs/guides/auth/social-login/auth-apple)).
     In the other order the iPhone works and web is refused by Apple.
   - **Secret key**: a client secret made from the `.p8` file for the Services ID.
     The same docs page has a generator that runs in the browser.
     **It expires after at most six months**, and web sign-in then stops.
     Set a reminder for month five. The iPhone doesn't use it.
   - Leave **Skip nonce checks** and **Allow users without an email** off.
   - The redirect list needs nothing new. Web returns to the address Google already uses.
5. **Function.** From the repository, with the
   [Supabase CLI](https://supabase.com/docs/guides/functions/deploy). Pass the
   secrets in a file that you delete afterwards:

   ```sh
   # apple.env, outside the repository. APPLE_APP_ID is the App ID, not the Services ID:
   # APPLE_TEAM_ID=…
   # APPLE_KEY_ID=…
   # APPLE_APP_ID=dev.integratedsoftware.workoutguy
   # APPLE_PRIVATE_KEY="-----BEGIN PRIVATE KEY-----\n…\n-----END PRIVATE KEY-----"
   supabase secrets set --env-file <path>/apple.env --project-ref <project>
   supabase functions deploy apple-revoke --project-ref <project>
   ```

   There is no SQL to run.
6. **Sending address.** First send the codes [from our own domain](../../docs/sign-in-email.md).
   Then Certificates, Identifiers & Profiles → Services → Sign in with Apple for
   Email Communication → +. Register `integratedsoftware.dev`,
   `send.integratedsoftware.dev` (Resend's return address, see its domain settings)
   and `support@integratedsoftware.dev`. Apple drops mail to hidden addresses from
   anyone else, accepts only exact matches, and shows whether each passes its SPF check
   ([Apple](https://developer.apple.com/help/account/capabilities/configure-private-email-relay-service),
   [Resend](https://resend.com/guides/email/deliverability/apple-private-relay-bounces)).
   Repeat this step whenever the sending address changes.
7. **Privacy policy and support page.** The owner approves this text first. Add it
   just before the buttons are switched on, because it isn't true earlier. It
   replaces the sentence that is there now, unless it says "add".

   In `src/legal/privacy.html`:

   - **What we store**, add after the item about Google:
     > **If you sign in with Apple:** the email address you share, or the private
     > address Apple makes if you hide yours, and an ID Apple creates for you to
     > use with us. If you first sign in on the web, also the name you share on
     > Apple's page. We ask for nothing else from your Apple Account.
   - **Signing in**, the first sentence:
     > You sign in with a code sent to your email, with Apple, or with Google.
   - **Service providers**, add after the item about Google:
     > **Apple:** Sign in with Apple, and forwarding our emails to you if you hide
     > your address.
   - **Keeping and deleting your data**, "Delete your account", add before "If you
     can't sign in":
     > If you signed in with Apple, the iPhone app also asks Apple to end our
     > access. On the web, or if that doesn't work, we show you Apple's steps for it.
   - The same item, add after "email us from your account's address and we'll
     delete it":
     > If you hid your address with Apple, tell us the private address instead. You
     > can find it in your iPhone's Settings, under Sign in with Apple.

   In `src/legal/support.html`:

   - **Signing in**, the second sentence:
     > Enter your email and type the code we send you, or continue with Apple or Google.
   - **Signing in**, add at the end:
     > Already have an account? Sign in the way you did before. Hiding your email
     > from us with Apple starts a new account.
   - **Delete your account**, add after "email us from your account's address and
     we'll delete it": the same two sentences about a hidden address as above.

   People can't send a new email from a private address. Before deleting an
   account for someone who writes from another one, send a message to the private
   address and wait for the answer.
8. **Web.** Set `VITE_APPLE_SIGN_IN=true` for a preview build, test it, then set it
   for production and redeploy.
9. **iPhone.** Select the company's team for the app target and archive. The archive
   uses `AppStore`. Check with
   `codesign -d --entitlements - <archive>/Products/Applications/WorkoutGuy.app`
   that it lists `com.apple.developer.applesignin`.

If the company is based in South Korea, or if people should lose web access as
soon as they remove Apple's, also register a
[server notification endpoint](https://developer.apple.com/documentation/signinwithapple/processing-changes-for-sign-in-with-apple-accounts).
That needs another function and isn't built.

## What to test first with a real account

Use an Apple Account without personal data and a phone with no workouts to lose.
Each step can invalidate the ones after it, so keep the order.

1. iPhone, "Hide My Email". Check that Supabase shows one user with the Apple
   provider. A refusal here is usually the client ID list or the nonce.
2. Web, same Apple Account. It must reach the **same** user. If it doesn't, the
   Services ID isn't grouped with the App ID from step 1 of the setup. Then start
   on web with a new Apple Account and check which name Supabase saved.
3. Sign out and ask for an email code at the hidden address. It must arrive.
4. An account made with email first, then Apple sharing that same address: one
   user. Then the same with a hidden address: a second user, the "new account"
   notice, and a way back with nothing lost.
5. Remove the app in Settings → your name → Sign in with Apple, then return to
   the app. It must close the account. Sign in again: same user, edits kept.
6. Close the sheet, and try on a phone signed out of its Apple Account. This
   code assumes iOS reports the second as "unknown". Check the message.
7. Delete the account on iPhone. The app must disappear from the person's Apple
   list. Also try it for an account made on web, since that authorization
   belongs to the Services ID and may survive.
8. Let the web session renew (an hour), relaunch the iPhone app and repeat 5.
   The apps read "Apple only" from the user object Supabase returns with a renewal.

## Synthetic runs

Debug builds only, with `-syntheticAccount` ([more arguments](auth-sync.md#synthetic-runs-debug-only)).

| Launch argument | Effect |
| --- | --- |
| `-syntheticApple` | Shows Apple. It signs in to a new account with no type and no space |
| `-syntheticAppleCancel` | The sheet is closed |
| `-syntheticAppleMissing` | The phone has no Apple Account |
| `-syntheticAppleRevoked` | Apple's access was removed |

```sh
swift test --package-path ios/WorkoutKit --filter AppleSignInTests
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/AccountSyncTests
pnpm test scripts/apple-revoke scripts/ios-library/apple-build
pnpm e2e e2e/apple.spec.ts
```
