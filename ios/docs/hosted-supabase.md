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
export WorkoutSyncCallbackScheme=dev.integratedsoftware.workoutguy
pnpm ios:supabase:hosted --existing-read-only --with-management < "$TOKEN_FILE"
```

For a separately authorized sign-in check, use a fresh simulator with
an empty store and Keychain, a clean browser profile and dedicated test
identities. Verify the exact trusted host and callback first. Have the
tester complete any challenge and enter codes directly in the app.
Record delivery and sign-in outcomes without retaining credentials.
Except for the owner's listed settings, do not change the service
configuration, apply SQL migrations, seed
workouts, disturb existing accounts or run the failure scenarios below
against this project.

### Current settings

As of 2026-12-28 the public and Management API checks passed against
production: services healthy, schema and RPC routes present, email and
Google enabled, codes in both email templates, and the
[verification page](https://github.com/aparke15/workouts/pull/254) served
with the Turnstile script and frame allowed.

The redirect list contains `com.aparke15.workoutguy://auth-callback`, an
address the app no longer uses. The app now declares
`dev.integratedsoftware.workoutguy` in Debug and Release, so the callback
check above fails until the new address is allowed. Follow the
[steps before live sync](auth-sync.md#before-live-sync-is-turned-on),
which also list what has been tried by hand and what is still open.

Set `WorkoutSyncVerificationHost` to `workout-guy.pages.dev` when testing
the release host. Keep the matching public site key in the build settings.
The page stays inactive when opened outside the iPhone verification sheet.

## Optional separate project

No check before release requires a separate hosted project. The
[local Supabase test](isolated-supabase.md) covers the failure scenarios, and
the [checks left for the owner](auth-sync.md#before-live-sync-is-turned-on)
use the existing project with a test account. The free plan's two projects
are both in use. If a project becomes available, it can repeat the local
scenarios against the hosted service:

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

## Verify behavior on a separate project

Only if one exists, as described [above](#optional-separate-project).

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
