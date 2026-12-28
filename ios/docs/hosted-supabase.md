# Hosted Supabase verification

Leave `LiveSync.isEnabled` off. Keep personal accounts and the installed
app out of these checks. The [local integration](isolated-supabase.md)
always stays on loopback.

## Existing Workout Guy project

Use this path for a deployment check. Supply the web build's public
`VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` (publishable key),
`VITE_TURNSTILE_SITE_KEY` and `VITE_GOOGLE_CLIENT_ID` as environment
variables. The command never loads a local environment file.

```sh
pnpm ios:supabase:hosted --existing-read-only
```

The [public check](../../scripts/ios-supabase/deployment.ts) reads the
deployed Workout Guy entry point and its sync and sign-in scripts as
text. A change to the Vite chunk names may require updating the check.
The Supabase URL and publishable key must match before it reads
`/auth/v1/settings`. It checks email and Google availability, the web
client settings and the three iPhone verification files. It checks the
page's script and frame permissions for Turnstile and rejects a missing
file, an app shell returned with HTTP 200 and an outdated script.
It never loads a challenge or starts a session.

To check server settings too, supply the [read token](#read-only-server-checks)
for this project. Pass the test target's configured scheme in
`WorkoutSyncCallbackScheme`. Without it, the callback stays
unconfirmed. The checker never guesses it from the project or bundle name.

```sh
export WorkoutSyncCallbackScheme=com.aparke15.workoutguy
pnpm ios:supabase:hosted --existing-read-only --with-management < "$TOKEN_FILE"
```

For a separately authorized sign-in check, use a fresh simulator with
an empty store and Keychain, a clean browser profile and dedicated test
identities. Verify the exact trusted host and callback first. Have the
tester complete any challenge and enter codes directly in the app.
Record delivery and sign-in outcomes without retaining credentials.
Do not change the service configuration, apply SQL migrations, seed
workouts, disturb existing accounts or run the failure scenarios below
against this project.

### Read-only results on 2026-12-28

The deployed app matched the expected Supabase URL, publishable key,
Google client ID and public Turnstile key. Auth settings returned
HTTP 200 with both providers enabled, signup open and email confirmation
required. With `main` at `1479d28`, the production site returned HTTP 404 for
`/iphone-verification/` and both supporting files. The public command
correctly exited with code 2.

The `ios/120-sign-in-recovery` preview served all three files from
`eea3b4d` with matching contents and the expected Turnstile script and
frame permissions. Its public client settings matched production.

On Gaius, fresh iPhone 17 simulators running iOS 26.3.1 and 27.3 both
read the public Auth settings over HTTPS and reached the ready state
in the nonpersistent `VerificationSheet` using the preview. On iOS 26
the test invoked the native Cancel handler programmatically. On iOS 27
the widget responded before cancellation and the test discarded the
response immediately. No sign-in requests were sent or accounts opened.
Both simulators and their temporary builds were removed.

A project-scoped Management API check at `8004a7c` confirmed healthy
Auth, PostgreSQL and PostgREST services. All six catalog checks passed
and the API exposed both record reads and all 15 expected RPC routes.
The configured email templates included codes for both signup and
returning users. Their length fits both clients. The Google web client,
web destination, Turnstile provider and refresh rotation checks passed.

No iPhone callback scheme was supplied to the command. A separate
read-only check of the redirect list confirmed it contained no native
`<scheme>://auth-callback` entry. The read-only checks changed no
settings or app records.

For the subsequent hands-on check, a disposable iOS 27.3 simulator
launched a temporary Debug email tester based on `8004a7c`. It uses
the verified preview page for both email steps and attempts to close
only the test session after a successful exchange. The tester is outside
the shipped app. The tester reported a successful email sign-in. The
outcome marker confirmed that the test session closed. The disposable
simulator and scratch build were removed.

### Native callback registration on 2026-12-28

The existing project's redirect list now includes
`com.aparke15.workoutguy://auth-callback`. The update changed only the
redirect list. A fresh read confirmed one exact entry and all existing
redirects, the web Site URL and the previous provider settings intact.
The iPhone target declares the same scheme in Debug and Release. This
registration does not enable sync or prove a live Google exchange.

Gaius checked `31a7892` with Xcode 27.3. The Debug and unsigned Release
plists each contained the single registered scheme and kept the generated
app keys. Neither build included live service configuration. All 19
focused Swift tests passed on macOS. On each of iOS 26.3.1 and 27.3,
19 unit and five UI checks passed. Opening the cancellation callback
returned to Workout Guy without signing anyone in. The synthetic
browser and Swift rehearsal passed. A real Google login remains untested.

### Production page on 2026-12-28

[PR #254](https://github.com/aparke15/workouts/pull/254) shipped the
verification page in `cf4f520`. After rollout, the public command exited
with code 0. The three production resources returned HTTP 200 and matched
the reviewed files byte for byte. The deployed headers allowed the
Turnstile script and frame. The service worker kept the page and its
assets out of the offline install. The iOS 27.3 simulator reached the
ready state in the nonpersistent verification sheet on the production
host without sending an email. The web revision's Swift parity replay
covered 20 fixtures and 439 steps with no exceptions.

Set `WorkoutSyncVerificationHost` to `workout-guy.pages.dev` when testing
the release host. Keep the matching public site key in the build settings.
The page stays inactive when opened outside the iPhone verification sheet.

## Disposable project for isolated exercises

1. Verify the organization and its [Free plan capacity](https://supabase.com/docs/guides/platform/billing-on-supabase)
   before creating a project. Stop if there is a charge. Do not pause,
   overwrite or copy an existing project to make room.
2. Use a fresh project named `workout-guy-verify-<unique-suffix>`.
   Confirm the exact name and project reference from its creation receipt.
   Apply [the schema](../../supabase/schema.sql) only to that new project.
   No existing account or training data is needed.
3. Use the same unique name as the test app's `WorkoutSyncCallbackScheme`
   and add the exact `<scheme>://auth-callback` redirect to
   [Auth's allowed URLs](https://supabase.com/docs/guides/auth/redirect-urls).
   The web test origin and verification page must belong to a test build
   configured for the same project. The app clients use a
   [publishable key](https://supabase.com/docs/guides/api/api-keys).

## Read-only server checks

The [desktop check](../../scripts/ios-supabase/hosted.ts) requires a
[short-lived access token](https://supabase.com/docs/guides/platform/personal-access-tokens)
scoped to that one project. Grant `project_admin_read`, `database_read` and
`auth_config_read`. Do not put this token in an app, a Vite variable, a
command argument or a committed file. Supply the token through a private
pipe or protected temporary file on stdin. For a disposable project on
macOS run

```sh
pnpm ios:supabase:hosted "$TEST_REF" "$TEST_PROJECT_NAME" "$TEST_WEB_ORIGIN" < "$TOKEN_FILE"
```

The web origin is optional. Omit the argument until a separate test build
exists. The check compares the origin as text and never opens it.

Only `api.supabase.com` receives the management token. The check refuses
redirects and matches the exact project reference. For a disposable
project it also requires the exact name. It checks
[service health](https://supabase.com/docs/reference/api/v1-get-services-health)
for Auth, PostgreSQL and PostgREST. It then checks three things.

- The [read-only SQL endpoint](https://supabase.com/docs/reference/api/v1-read-only-query)
  runs a [catalog query](../../scripts/ios-supabase/hosted.sql). It checks
  nine tables, row-level security, read policies, role grants and the
  functions needed for the sign-in and sync scenarios. It reads no
  account or workout rows and calls no app functions.
- The [PostgREST specification](https://supabase.com/docs/reference/api/v1-get-database-openapi)
  must include both record reads and the 15 RPC routes used by these
  scenarios. A missing method is reported even if the SQL function exists.
- The [Auth configuration](https://supabase.com/docs/reference/api/v1-get-auth-service-config)
  is reduced to flags and numeric limits. The report covers signup, the
  email code in both templates, provider configuration, the exact callback,
  the web destination and refresh rotation. Never retain the raw response.

Exit code 1 means the check could not finish. Exit code 2 means it ran
and at least one prerequisite is missing. Exit code 0 covers only the
configuration checked here. The command never creates a project, applies
a migration, changes settings, sends email or starts a user session.

## Verify behavior on the disposable project

- Use approved disposable inboxes. Check the reported resend and expiry
  times first. Supabase's [built-in email service](https://supabase.com/docs/guides/auth/auth-smtp)
  is restricted to team addresses and has a low hourly limit. The local
  Mailpit addresses and one-second resend interval are specific to the
  local test. Confirm delivery and code format with the provider used by
  the test project.
- Follow [the web and iPhone scenarios](auth-sync.md#repeating-the-checks-on-an-isolated-service)
  with synthetic data. Record the revisions, platform versions, outcomes,
  cursors and counts. Check the real Turnstile sheet, Google callback and
  signed-device storage separately. Do not record email addresses,
  verification codes, tokens, redirect URLs or workout content.
- Record any missing prerequisites as open. Revoke temporary access and
  retire the disposable resources when testing ends. The
  [live gate](auth-sync.md#the-live-gate) requires a separate review.
