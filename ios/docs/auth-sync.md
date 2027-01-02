# Accounts and sync on iPhone (#120)

Signing in is optional. Without an account, workouts are stored on this
iPhone, and training, backups and program files all work. Signing in adds sync
and coaching.

`LiveSync.isEnabled` is `true`, and Release and `AppStore` builds sign in to the
service in their [account settings](account-settings.md), which aren't in the
repository. A build without them uses `AccountEnvironment.unconfigured` and
offers no sign-in. That is every Debug build, unless it runs the synthetic
provider and record server with `-syntheticAccount`.

## Layers

| Layer | File | Visibility |
| --- | --- | --- |
| Session, grant, replication (S1–S5) | `SessionCoordinator`, `SyncLifecycle`, `Replicator` | `package` |
| App seam | [AccountService.swift](../WorkoutKit/Sources/WorkoutSync/AccountService.swift), [AccountTypes.swift](../WorkoutKit/Sources/WorkoutSync/AccountTypes.swift) | `public` |
| Supabase adapter | [LiveSync.swift](../WorkoutKit/Sources/WorkoutSync/LiveSync.swift) | `package` struct, `public` switch |
| Synthetic provider (Debug only) | [SyntheticAccount.swift](../WorkoutKit/Sources/WorkoutSync/SyntheticAccount.swift) | `#if DEBUG` |
| App shell | `AccountModel`, `TrainingStore`, `AccountSignInView`, `AccountGateView`, `AccountSyncCard` | app target |

WorkoutSync keeps the access token, refresh token and PKCE verifier.
The sign-in UI passes an email code, a password, a CAPTCHA response, a
Google callback URL or Apple's ID token to the pending action. These values never appear in an
`AccountSnapshot`, a `ScopeToken` or a user-facing error.

## The seam for feature views

`AccountSnapshot.context` describes the current validated grant. It is nil
whenever no grant is open.

```swift
let context = account.snapshot.context      // AccountContext?
context?.account                            // account ID (no email, no token)
context?.role                               // .personal, .trainer, .client, or nil before membership
context?.spaces                             // [AccountSpace] from the latest membership reply, with names for labels
context?.shownSpace         // the shown AccountSpace. `title` is web's spaceLabel in sentence case
context?.space                              // shown space ID, nil for the account namespace
context?.generation                         // ShownSpace generation
context?.canEditPrograms                    // false for clients (web useCanEdit)
account.snapshot.trainingScope              // ScopeToken? set only when training may open
```

A `ScopeToken` names one grant: an internal epoch, plus the account and
the exact `ShownSpace` (owner, ID and generation). Any sign-in, sign-out,
refresh that changes the grant, space switch, revocation or relaunch
issues a new epoch. Every earlier token is then stale.

**Reads and edits** in the shown space go through the token. If the grant
changed while the work was waiting, the reply is withheld and the call
throws `AccountError.scopeChanged`.

```swift
guard let scope = account.snapshot.trainingScope else { return }
let review = try await service.perform(in: scope) { tx in try tx.trainingSnapshot() }
```

TrainingModel does this through `TrainingStore`. That class maps every
`AccountError` to `StoreError.wrongSpace`, so existing call sites keep their
handling. Errors thrown by the command body, such as `ProgramScheduleError`,
`DurationCorrection` or `GoalConflict`, keep their type.

**Scoped server work** (coaching, #122) is an operation name plus a JSON
body. The adapter maps each name to an existing server call and refuses
names it doesn't know. Until #122 adds verified mappings, the default
throws `unavailable`. Item 7 owns these names and their mappings. This
seam never builds a URL from feature input.

```swift
let reply = try await account.scoped(ScopedRequest(operation: "trainer.checkIns", body: body), in: scope)
```

**Session transitions** are requested under the scope the view read:

```swift
account.switchSpace(to: space, from: scope)  // S4 switch. nil opens the account's own programs
account.sync()                               // one sync
```

A switch reaches `AccountService.request(_:from:online:)`, which refuses an
older scope.

**Invalidation.** Keep the `ScopeToken` you read with and compare it with
`account.snapshot.context?.scope` before showing a result. A view that
caches rows must drop them when the scope changes:

```swift
.task(id: account.snapshot.context?.scope) { rows = []; await load() }
```

`AccountService.isCurrent(_:)` gives the same answer inside async work.
Leave and delete-space are not transitions here. They stay gated until a
server contract supports exact replay of the original operation (S4).
[Deleting the account](#deleting-the-account) is one.

## What the app does

- **Launch**: an anonymous store stays on the local path. For an account,
  `AccountService.start` opens the last shown space from the phone without
  a request, as web does ([ADR 0013](../../docs/adr/0013-the-iphone-opens-a-signed-in-space-offline.md)).
  It needs a readable Keychain session for the same sign-in and owner, a
  finished first load, and a membership the server confirmed on this phone.
  Otherwise `AccountGateView` stays up until a connection settles it.
  There is no limit on time offline.
- **Offline** training saves under that account and space. The first sync
  renews the session, then reads membership, then sends. The `ScopeToken`
  doesn't change, so a workout on screen stays open. A notice above every
  training screen says that changes are saved and will sync. It also shows
  when a server can't be reached through a working network. A request is
  given up after 30 seconds, and a login page's answer never ends the session.
- **Sign-in** follows web Welcome with Google or a 6–10 digit email code.
  Sending the code and checking it each take a fresh CAPTCHA response
  when one is required. The app insists on both, but Supabase Auth 2.200.0
  only verifies the first ([what the local run showed](isolated-supabase.md#captcha)). Missing verification settings disable email
  sign-in. Google uses `WebAuthenticationSession` with
  an ephemeral browser session and S256 PKCE. A callback is accepted only
  for the pending attempt and only once. Fragment tokens are rejected.
  Sign in with Apple shows only in builds that can sign its entitlement. See
  [Sign in with Apple](apple-sign-in.md).
- **A password** works only for the accounts that were given one, which are
  App Review's ([why and how](../../docs/app-store/review.md#how-the-reviewer-signs-in)).
  **Use a password** swaps the code button for a password field. Each try
  takes a fresh CAPTCHA response, which Auth does verify here. A wrong
  password, an ordinary account and an unknown address get the same answer.
  After it the path is the same as for a code. The password is only in the
  field, which empties when the sheet closes or the mode changes. There is no
  sign-up, reset or way to set one. The web app has none of this.
- **Data already on the phone moves into the account** (#204, web
  `spaceLifecycle.settle`). The sign-in sheet says so first. An active
  workout refuses sign-in before any request, because training closes until
  the account is checked.
  - Programs, history and deleted programs go only to the account's own
    space, made if it has none. They never go to a trainer or a client, so
    someone with local programs opens their own space first.
  - The move commits together with the switch into that space. Until then
    every row is still anonymous, so a failure, a killed app or a sign-out
    leaves it as it was and the next sync tries again.
  - The first load is staged (ADR 0006): the account's rows merge before
    anything is pushed, and moved programs stay usable meanwhile. For the
    same record, the later edit wins, as on the server, except that a goal
    set by hand [goes by its own time](replication.md#goals-set-by-hand).
    For goals from before they had one, the baselines of a restored backup
    move too, so an older restored goal can't replace a newer one from
    another phone. Restores from before those baselines existed have no
    such protection.
  - Timers and body weight join the account in whichever space opens first.
    An account that already has settings keeps them. Otherwise the phone's
    settings become the account's.
  - A deleted program alone doesn't choose the space. If a client's space
    opens, it stays on the phone.
- **First load** keeps the empty destination hidden until SQLite confirms
  the download has settled. `AccountSnapshot.spaceLocked` says so, and
  keeps `trainingScope` and `ownerJournalScope` unavailable. `activity`
  separately says how the last attempt ended. When one stops partway, the
  screen says that loading stopped and whether it was the connection or the
  server, and offers Try again and Sign out. Both screens show the space
  switcher, as web's `SpaceLoading` does. Switching away cuts off the
  running download instead of waiting for it. While the app is open and
  online it tries again after 15 seconds, as web does (`LOADING_RETRY_MS`). That attempt and Try again both show
  progress and resume at the saved cursor. A later error in an already
  loaded space leaves training open. Programs brought over from this phone
  stay usable while the other programs are staged.
- **Onboarding** matches web `spaceLifecycle`. A client space opens
  first, then the personal space. Otherwise the account picks a type once
  ("For myself" or "I'm a trainer"). An individual then gets
  `create_space('my programs', true)`. A trainer opens it from the
  onboarding screen. The trainer's screens are in [trainer-client.md](trainer-client.md).
- **Switching spaces** (#122) matches web's SpaceChip and SpacesSheet. The
  Workout tab names the shown space, and the Account card has the same
  Switch button. The list groups "Yours", "Clients" and "Your trainer". A
  switch first sends what is waiting, then removes the old space's rows and
  loads the new space. It is refused, and the shown space stays, when the
  phone is offline, a change couldn't be sent, the server refused a change,
  a workout is in progress, or the space is no longer the account's.
  Afterwards the Workout tab opens, as web opens Today.
- **Losing a space** (removed by the trainer, or deleted) removes its rows,
  including unsent ones, at the next sync. The app names the lost space, says
  that unsynced changes went with it, and opens the next one in onboarding
  order at once.
  Known limit: the message is not saved. If the app is killed after the
  rows are removed and before it shows, the next launch opens the next
  space without saying why.
- **Sync triggers** match web `runner.ts`: launch, foreground, reconnect
  (NWPathMonitor), every five minutes while active, and two seconds after
  any committed edit, including set corrections, skips, timers, units and
  themes. The first foreground sync starts once the app is active and
  account startup has joined the queue, in either order. A cold launch
  must pick up a peer edit and offer any pending goal review without a
  tap or another foreground transition.
  All service calls run on one queue, so sign-in, sync,
  switch and sign-out never interleave. A snapshot is applied only if its
  revision is newer. Training leaves the old scope in the same main-actor
  turn, before any row of the next scope is read.
- **Status** uses web SyncBadge wording: synced, saving…, syncing,
  offline, sync error, not all synced, plus "review goals" while restored
  goals wait for a choice. It also counts what is waiting, for the shown
  space and account rows only, and says when the last sync finished.
  - The time is `backup_times.synced_at`, one for the account as on web. It
    shows again after a relaunch, once the sign-in is checked, and goes at
    sign-out.
  - The header repeats the status without the count. It sits beside the
    space on the first page and beside the title on the others. At the
    accessibility text sizes it has its own line, which stays there while
    someone is signed in, so the page doesn't move when a sync starts or ends.
- **Restored goals** (#109, #111). When a restored backup and the account
  have different goals for a trained week, the first load pauses. Account
  records still sync, but no program or workout is sent. Training stays
  open. `AccountSnapshot.goalReview` holds the comparison, and "Review goals"
  on the Account tab opens it.
  - The person picks this iPhone's or the account's goals for each exercise
    and week. `AccountService.resolveGoals` passes the choices into the same
    transaction that settles the first load, then the run pushes as usual.
    The [S4 rules](account-recovery.md#s4-restored-goals-109-111-120) are unchanged:
    a choice covers goals only, and logged sets are kept.
  - Closing the review or the app decides nothing. The next sync compares
    again. Choices are never saved between openings.
  - If either side changed meanwhile, the choices are refused, the review
    refreshes and starts empty. Being offline or needing a token renewal
    doesn't refuse them.
  - `resolveGoals` throws only when nothing was saved. If the connection
    drops after the load settled, the review is gone and the push waits.
  - A blocked review has no choices. It says what differs, that nothing was
    replaced, and that signing out deletes unsent changes. Different Sides
    can be matched in the exercise's settings here or on another device,
    then "Check again" compares once more. For a difference nobody can
    match, such as two versions of one logged set, the owner can
    [keep both copies](account-recovery.md#keeping-both-copies).
- **Refused edits.** A permission error (42501, HTTP 403) never ends the
  session. The phone checks its membership again, marks only the row the
  server won't take as refused and sends the rest. A client isn't offered
  new programs, copies or "Start next program".
  - The Account tab lists the newest 20 refused changes with what each one
    is and why, as web Sync does (`RefusedChange`). A permission refusal has
    its own wording.
    Account records (settings, timers, weigh-ins) are in the list.
  - Refused rows stay on the phone and aren't resent until they change.
    Editing or deleting one sends it again.
  - Only the shown space's refused rows block a switch. Account records
    belong to the account and stay on the phone.
  - A trainer in a client's space can't write a workout note, and
    **Discard workout** leaves the client's notes. The server refuses any
    trainer version of one, its deletion too, so it could never be cleared.
  - Importing a program file there leaves its workout notes and their
    replies out, for the same reason.
  - Two cases can't be fixed by editing. A deleted program or day whose
    notes are over the server's 100 KB can't be opened to shorten them. A
    client's own new program or day can't be sent or deleted, but the app
    doesn't offer a client either one. The way out is to sign out and back
    in. The app warns that the changes will be removed from this iPhone, and
    the next sign-in downloads the server's version.
- **Programs by role** match web `useCanEdit` and `push_records`. In a
  personal space, or a client's space opened by their trainer, everything
  works. A client logs, skips, swaps for today, adds sets, sets goals,
  chooses the current program, sees results and repeats a cycle. Editing,
  copying, deleting, restoring, days, sides, supersets, last-set types and
  permanent replacements are hidden from clients. The store refuses them too
  (`ProgramPermissionError`), using the role from the membership list that
  opened the grant.
- **Undo** works the same signed in, also for "Swap for today" and "Discard
  workout", and after the change was sent. The rows the change wrote go back
  as newer edits. A goal keeps its original choice and time (ADR 0012).
  `SwapRecovery` also puts back the links that let a swap be given back
  later. If a sync brought any change to that program, Undo writes nothing
  and says so. Undo after deleting a program lasts its full five seconds
  through a sync, unless that program changed meanwhile.
- **Expiry** stops requests, not training. An app that was already open
  keeps reading and saving locally, online or offline, until it closes. The
  next sync or account request renews the access token under the same
  `ScopeToken`, so nothing on screen closes, and every sync checks
  membership before moving a record. Each trigger renews at most once. If
  the server refuses the renewal, the account locks. A relaunch counts the
  stored token as expired, so it renews before its first request. Refresh tokens are single use, so a renewed token is kept
  even if the space changes or the Keychain refuses the write meanwhile.
  Revocation locks the store and keeps unsent edits for the same owner.
  The server's records don't ask Auth, so a phone that is open when its
  session ends keeps syncing until its access token runs out, an hour at most
  with the hosted default. After a relaunch the first sync locks it.
  Another account cannot take them over (`otherAccount`).
- **Sign-out** syncs first. Unsent or refused edits, or an active
  workout, need an explicit "Sign out and discard". If the server step
  can't finish, the phone stays closed ("Finishing sign-out") and retries
  on reconnect.
- **Removal without a session** is for an owner who can't get back in: the
  server account was deleted, or the Keychain item is gone. "Remove account
  data" appears when the phone says to sign in again, can't read the saved
  sign-in, or is finishing a sign-out. It counts what would be lost and
  asks first. It works offline. The decision is saved as `clearing` before
  anything is removed, so a killed app finishes it at the next launch. The
  server sign-out is tried once when credentials remain. It isn't offered
  for a failed connection alone.
- **Deleting the account** is covered [below](#deleting-the-account).
- **On-device cleanup** includes this database's internal upgrade copies
  on sign-out and account removal. It keeps the current anonymous rows and
  exported files. If cleanup fails, the durable decision stays in place
  and the next launch retries local cleanup.
  See [upgrade file handling](store-and-parity.md).
- **Files** work in the shown space through `AccountService.perform`, like
  other edits (ADR 0010). `AccountService.backup` reads every space the
  account can see. See [signed-in files](phone-backups.md#signed-in-files-119).

## Deleting the account

"Delete account" is at the bottom of the Account tab, and on the first
screens of a new account. The sheet
([AccountDeletionView](../WorkoutGuy/AccountDeletionView.swift)) lists what
goes and what stays, names the client spaces, counts edits that never
synced, and asks for the word "delete", like web. Opening it reads the
server, so it needs a connection. "Save a backup" there is the same
[whole-account backup](phone-backups.md#signed-in-files-119) as on the
Backups screen, and the account can't be deleted while it's being made.

Sign in with Apple ends its access in `AccountModel.deleteAccount`,
just before the service call. It needs Apple's sheet for a new code, so it
can't live in the transport, and the account is deleted even if it fails.

`AccountService.deleteAccount` then works in this order:

1. Get a fresh token. If that fails, nothing has been deleted or recorded.
2. Record the deletion in `lifecycle_pending`. From here no workout can be
   read or logged, also after a relaunch.
3. Call `delete_account()`. It's safe to send again.
4. Record `clearing`, remove the Keychain session, clear every signed-in
   row and return to the signed-out app. A killed app resumes here offline,
   the same way as sign-out.

| What happened | What the phone does |
| --- | --- |
| The reply was lost, or the app was closed | "Deleting your account". On each sync it asks `account_deleted(id)`, which needs no session. If the account is gone it finishes. If not, it sends the deletion again. |
| The session ended first | "Sign in to finish deleting". The same account signing in finishes it. |
| The server refused | The account opens again with nothing deleted. |
| Deleted from another device | "This account was deleted". Workouts are closed. "Remove account data" lists what never synced, then clears the phone. |

Only an exact PostgREST error counts as a refusal. Anything else counts as
no answer. A deleted account's access token keeps working on PostgREST until
it expires, so `delete_account()` and `push_records` don't rely on it:
without a membership it can read and write nothing.

For a Debug run, add `-syntheticLostDeletion`, `-syntheticRefuseDeletion` or
`-syntheticDeletedElsewhere` to `-checkOfflineLaunch -syntheticAccount`.

## Shared exercise library

After a sync, `AccountService.refreshLibrary` sends waiting suggestions
(`library_submit`), then reads the list (`library_list`) when something was
sent or the saved copy is an hour old, like web `refreshLibrary`. It runs in
its own task, and a failure never fails the sync.

- Both calls go through the [seam for feature views](#the-seam-for-feature-views),
  so a reply for an account that is no longer open is discarded.
- Migration 14 adds `shared_library`: one row per account with the list, the
  queue and when the list was read. A suggestion is only sent for the
  account whose row it is in. A signed-out store has no row.
- A refusal that will never pass (`22023` invalid, `54000` over a limit)
  drops the suggestion, as on web. Anything else keeps it for the next sync.
  A lost reply is safe to repeat: the server keeps one suggestion per name
  and author.
- Signing out sends the queue once if the last sync got through, then
  deletes the row. Removing a closed account's data deletes it too.
- Reviewing stays on the web, for accounts in `library_admins`.

## The live gate

`LiveSync.isEnabled` is on. `false` turns accounts off in every build. It is a
reviewed one-line change, never a launch argument.

A build also needs `WorkoutSyncURL` (HTTPS), `WorkoutSyncAnonKey`,
`WorkoutSyncCaptcha` and `WorkoutSyncGoogle` in its Info.plist, and for the bot
check `WorkoutSyncVerificationHost` and `WorkoutSyncTurnstileSiteKey`. They come
from [one file outside Git](account-settings.md), and a build for a phone fails
without them. The `AppStore` configuration sets `WorkoutSyncApple` to `YES`.
`WorkoutSyncCaptcha` must be a Boolean, or `YES` or `NO`, which is how a build
setting arrives. Anything else leaves accounts unavailable.

For every configuration, [the app plist](../WorkoutGuy-Info.plist)
uses `WORKOUT_SYNC_CALLBACK_SCHEME` for `WorkoutSyncCallbackScheme` and
the registered URL type. Supabase must allow the exact return address
`dev.integratedsoftware.workoutguy://auth-callback`. Keep the Google provider's
HTTPS redirect to Supabase and the existing web destination unchanged.
The app supplies the native return address as `redirect_to` when starting
the Google PKCE flow. Only the pending authentication session can finish
the exchange. A custom test scheme requires the same change in its
isolated project's allowed redirects.

The adapter uses only calls the web client already makes, and
`grant_type=password`. GoTrue: `/auth/v1/otp`, `/auth/v1/verify`,
`/auth/v1/token?grant_type=pkce|refresh_token|password`,
`/auth/v1/logout?scope=global` and `/auth/v1/authorize?provider=google`.
Sign in with Apple adds `/auth/v1/token?grant_type=id_token` and the server
function `/functions/v1/apple-revoke`, which web doesn't call.
PostgREST: `my_spaces`, `push_records`, `push_account_records`,
`my_account_type`, `set_account_type`, `create_space`, and GET on
`records` and `account_records`. Account deletion adds `delete_account`
and `account_deleted`. A space call always takes its space from
the pinned binding, never from the payload. Revisions must be exact
integer tokens. Leaving and deleting use `depart_space`, for the pinned
space and the reviewed membership only. Coaching adds the calls
listed in [trainer-client.md](trainer-client.md#through-the-signed-in-session).
Those name a client's or trainer's space in the payload, and the server
decides whether the account may use it.

### Before the App Store

Since 2027-01-01 the production database has all of `supabase/schema.sql`:
account deletion, the password rule, goal times, and leaving and deleting a
space (the `departures` table, an id for each stay in
`space_members.membership`, and `depart_space`).

When the file changes again, run it again. That is safe. Afterwards
`supabase/checks/goal-times.sql` must still pass, and all three values here
must be `true`:

```sql
select public.account_deleted(gen_random_uuid()) as account_deleted,
  to_regprocedure('public.depart_space(uuid, text, uuid, uuid)') is not null as depart_space,
  not exists (select 1 from public.space_members where membership is null) as stays;
```

Features still to build:

None. Offline opening, leaving and deleting a space, keeping both copies and
Sign in with Apple are built. [Sign in with Apple](apple-sign-in.md#setup)
still needs its setup at Apple and in Supabase.

Proven locally, by [the local Supabase test](isolated-supabase.md) on macOS
unless noted. No hosted test project is needed for these:

- Wrong, expired and used email codes. A refused, spent or missing CAPTCHA
  answer sends no email and signs nobody in.
- A phone killed before it saved a renewed session, a session the server
  ended, a blocked account and a lost sign-out reply. Unsent workouts stay
  closed, go up once after the same owner signs in, and never reach another
  account. [What an open phone can still do](isolated-supabase.md#ended-sessions-and-blocked-accounts)
  is listed there.
- Two accounts on one phone, a client removed while the phone is offline,
  and web, iPhone and server ending up the same.

#### Checks on the test phones

Left for the owner, by hand, on two test phones with a
[signed Release build](account-settings.md#install-on-a-test-phone). They use
the production project and change only the test accounts' data. **Never sign in
with a personal account.**

You need:

- **Phone 1** for the trainer: an email address that has no account yet and
  whose mail you can read. With many providers `name+trainer@…` works.
- **Phone 2** for the client: a Google account made for testing.
- **A computer** to read the test mail and open the website in a private window.

| # | Phone | Do this | This should happen |
| --- | --- | --- | --- |
| 1 | Both | Open the app. Workout → **New Program** → **Browse program templates**, pick one and use it. In the program, tap **How to** on two exercises, then **Play demo** | The app opens. Templates are listed. The guide shows written steps, and the demo moves |
| 2 | 1 | Account → **Sign in**. Type the trainer's email, tap **Email me a code**, then cancel the check | The email address is still there, and no mail arrives |
| 3 | 1, computer | Tap **Email me a code** again and finish the check. Read the mail, type the code and tap **Sign in** | The mail arrives, not in spam. A second check opens and the code stays. Then you're signed in |
| 4 | 1 | Choose **I’m a trainer**, then **Open my programs** | The program from step 1 is there |
| 5 | 2 | Account → **Sign in** → **Continue with Google**, and close Google's page | "Google sign-in was cancelled." Still signed out |
| 6 | 2 | **Continue with Google** again, with the test account. Choose **For myself** | The app comes back by itself, signed in. Your programs open, with the program from step 1 |
| 7 | Both | Force-quit and open. Then restart the phone and open. Then Airplane Mode, force-quit and open. Airplane Mode off | Signed in every time, with the workouts |
| 8 | 1 | Account → **Trainers and clients** → **Open**. Add a client called Test One, and read the invite code | A 16-character code |
| 9 | 2 | Account → **Trainers and clients** → **Open** → **Join a trainer**. Type the code and tap **Join** | The trainer's space opens |
| 10 | 1, then 2 | Phone 1: **Assign a program** to Test One. Phone 2: Account → **Sync now**, then log a set and sync again | Phone 2 gets the program. Phone 1 shows the set in the overview |
| 11 | 1, then 2 | Phone 1, in **Trainers and clients**: under **Spaces** open Test One's, tap **Delete Test One’s space** and confirm. Phone 2: open the app | Phone 1: the space was deleted. Phone 2: "Space no longer available", and its own program is still there |
| 12 | Both | Repeat 8 and 9 with a client called Test Two | Phone 2 shows the trainer's space |
| 13 | 2 | **Leave the trainer**, with [a lost answer](#lose-the-answer) | "Leaving isn’t confirmed yet". With the connection back: "You left your trainer" |
| 14 | 1 | Open Test Two's space and **delete it**, with [a lost answer](#lose-the-answer) | "Deleting isn’t confirmed yet". With the connection back: "Space deleted" |
| 15 | Computer | Sign in to [the website](https://workout-guy.pages.dev) in the private window with the trainer's email | The same program. No Test One or Test Two |
| 16 | Both | **Sign out**, force-quit and open. Airplane Mode on, force-quit and open. Airplane Mode off | Signed out every time |
| 17 | 1 | Ask for a code and leave the sign-in sheet open until the code has expired: one hour, unless Supabase's email settings say otherwise. Then type it | It's refused. Still signed out |

If step 1 shows no templates, no written steps or no demo, stop. The test ID
renames the bundle with the templates and guides, and
[the old app's update](privacy-and-release.md#update-the-old-app-in-place)
does the same.

##### Lose the answer

Turning the connection off before the tap proves nothing, because the app first
asks the server whether the space is still the same. So delay the answers and
cut the connection after the request has arrived. Nobody has tried these times
on a phone yet.

1. In iOS: Settings → Developer → **Network Link Conditioner** → **Add a
   profile**. Set **In Delay** to 5000 ms and leave the rest as it is. Choose it,
   but leave **Enable** off.
2. In the app, tap **Sync now** and wait until nothing is waiting. Open the space
   in **Trainers and clients**, tap **Leave …** or **Delete …**, and leave the
   question open.
3. Switch to Settings, turn **Enable** on and go back to the question. Wait a
   minute, because coming back starts a sync, and it is slow now.
4. Confirm it, count to seven, and turn on Airplane Mode from Control Center.
5. After checking the message, turn **Enable** and Airplane Mode off and open the
   app again.

If the app says it couldn't do that and the space is still there, you were too
early: repeat with a longer count. If it is still syncing, wait and repeat. If it says at once that it worked, you were
too late: make a new client and use a shorter count.

The hosted project's own settings can differ from the local ones. The
[read-only check](hosted-supabase.md#read-only-server-checks) reports whether
rotation is on and the reuse interval, without a sign-in.

Settings to change, in this order:

1. Repeat the Google sign-in check with a build that uses the new return
   address, `dev.integratedsoftware.workoutguy://auth-callback`.
2. Once that works, remove the old `com.aparke15.workoutguy://auth-callback`
   from the production Supabase project's redirect list.

Done:

- **New return address, 2027-01-01.** The production project's redirect list
  allows `dev.integratedsoftware.workoutguy://auth-callback`. Cancelled
  Google sign-ins, sent without the app, returned to the new address and
  still to the old one.
- **Manual check, 2026-12-30.** Signing in with an emailed code and with
  both Google sign-in options worked. Google used the old return address,
  `com.aparke15.workoutguy://auth-callback`. This check didn't cover
  expired or reused codes, or a revoked session.
- The [local Supabase runs](isolated-supabase.md#recorded-results) cover
  the points under "Proven locally" above.

## Email verification page

`WORKOUT_SYNC_VERIFICATION_HOST` in the [account settings](account-settings.md)
is the lowercase hostname of the trusted web build, without a scheme, port or
path. `WORKOUT_SYNC_TURNSTILE_SITE_KEY` is the public site key used for
that host. The matching secret stays with the
[Supabase CAPTCHA provider](https://supabase.com/docs/guides/auth/auth-captcha).
For the [existing deployment check](hosted-supabase.md#existing-workout-guy-project),
keep the installed app and personal accounts out of the test. Use an
isolated service for fault injection, revocation and account changes.

The [sheet](../WorkoutGuy/VerificationSheet.swift) opens a new nonpersistent
WebKit view only when the person asks to send or submit an email code.
It loads the web build's [dedicated page](../../public/iphone-verification/index.html)
at `https://<host>/iphone-verification/` and passes the public key and
appearance. This uses [Cloudflare's mobile integration](https://developers.cloudflare.com/turnstile/get-started/mobile-implementation/).
The page has no app bundle or service worker and receives no account,
email, code or workout fields. The existing web sign-in form still uses
its own [Turnstile component](../../src/ui/components/Turnstile.tsx).

Only the configured top-level page can send a result to the pending
action. Its answer goes directly to the matching request. The session
rejects a second use. [Widget errors, expiry and timeouts](https://developers.cloudflare.com/turnstile/get-started/client-side-rendering/widget-configurations/)
offer another check.
Cancelling keeps the email or code in its field.

Run the local browser test with
`pnpm exec playwright test e2e/iphone-verification.spec.ts`. On Gaius run
`ios/scripts/verify.sh --filter testLiveSyncVerification -only-testing:WorkoutGuyUITests/AccountSyncTests/testEmailVerificationCancelRetryAndFreshCheckForEachStep`.
The browser test substitutes a script for Cloudflare. The simulator loads
an in-memory HTML fixture in WebKit. Both use synthetic answers. Neither
proves the real widget or its domain registration. The local Supabase test
covers the server's side with Cloudflare's test keys. The [open checks](#checks-on-the-test-phones) list what is left.

## Local web and iPhone sign-in rehearsal

Run these from the repository root. The first command works on desktop.
The second uses SwiftPM on macOS to add the iPhone account and SQLite code.

```sh
pnpm exec vitest run scripts/ios-library/sign-in.test.ts
WORKOUT_NATIVE_SIGN_IN=1 pnpm exec vitest run scripts/ios-library/sign-in.test.ts
```

The [test](../../scripts/ios-library/sign-in.test.ts) starts the browser
test server on a private loopback port with a fresh copy of the SQL schema.
Web signs in with a synthetic email code and uploads a program and a private
preference. The desktop check restores both into a fresh IndexedDB.
The [Swift peer](../WorkoutKit/Tests/WorkoutKitTests/MixedClientSignInTests.swift)
uses the app's HTTP adapter. The local server requires a fresh synthetic
verification for each email request. It rejects a response already used by
web, a wrong email code and an attempt by web to reuse the response sent
with that wrong code. The phone can finish the same sign-in with a fresh
response, make two offline edits, reopen SQLite and reconnect. Web checks
both edits against the server, including an older competing rename. In both
runs the last successful code cannot be used again after sign-out, and
a different account must see neither record.

The macOS command also tests a separate synthetic Google account. The
stand-in verifies the PKCE challenge from the app, the session accepts
the callback once, and the owner chooses an individual account, creates a
personal space and signs out. The test reads the redirect from the local
HTTP response. It never opens a browser or contacts Google.

This Swift test uses an in-memory vault and compiles only for the opt-in
macOS run. No email is delivered. The separate local Supabase run below
adds the real Auth server, captured mail and membership revocation.

## Repeating the checks on an isolated service

Start with [the local Supabase test](isolated-supabase.md) on an Apple
silicon Mac. It exercises the browser and native account code on the
same disposable PostgreSQL database with real Auth and PostgREST. It
keeps email inside Mailpit. The host run uses an in-memory vault and
the simulator run uses the disposable simulator's Keychain.

The local test covers this table except cancelling the check or Google's
browser, which UI tests cover with synthetic answers, and the five
[checks left for the owner](#checks-on-the-test-phones). A hosted test
project is optional. If one becomes available, run the
[read-only preflight](hosted-supabase.md) before any sign-in or test email.
Use a project with the repository's [schema](../../supabase/schema.sql),
a fresh browser profile and a separately identified test app with an empty
store and Keychain. Check that the project, web build, verification host,
email inboxes and Google redirect all belong to the test environment
before sending anything. Make a Release build with a copy of the
[account settings](account-settings.md) that names the test project.

| Exercise | What to compare |
| --- | --- |
| Email | Cancel the check, retry, send a code, then submit a wrong, expired and valid code in separate attempts. Check that each step needs its own verification and that a used code cannot sign in again. |
| Google | Cancel the browser, then complete sign-in. Verify the intended app receives the callback once. No stale callback may replace an active account. |
| First load | Seed enough training data for several pages. Interrupt a later page. A fresh phone must keep a partial program hidden until retry settles. Repeat with existing local programs and check that they remain usable. |
| Offline edits | Change a program name and countdown on the phone, close it offline, and change the name on web. Check both edit orders with distinct times. Compare the final records by space, kind and ID on web, iPhone and the server, including pending and refused counts. |
| Account changes | End the session remotely with unsent edits, then reopen offline. Another identity must see none of those edits. Return as the owner and check that each edit syncs once to its own destination. |
| Sign-out and revocation | Check token rotation, a lost sign-out reply, interrupted local cleanup and removal of a client while offline. Confirm that private data and access to a revoked space stay closed and that a subsequent account receives no old rows. |

For each run record the app and web commits, device and runtime, fixture
revision, event order, cursors, counts and any differences using synthetic
labels. Keep tokens, callback URLs, emails, workout notes and measurements
out of logs. Use the [S1–S5 contract](../../docs/specs/iphone-transfer-sync.md#replication-acceptance-cases)
for the remaining cases, including refused writes and conflicting goals.

## Synthetic runs (Debug only)

| Launch argument | Effect |
| --- | --- |
| `-syntheticAccount` | Synthetic provider and record server. State lives in the scoped test folder |
| `-syntheticCaptcha` | Requires a CAPTCHA response for each step |
| `-syntheticVerificationPage` | With `-syntheticCaptcha`, test the WebKit sheet offline instead of generating an answer automatically |
| `-syntheticNoGoogle` | Hides Google |
| `-syntheticApple…` | Four arguments, listed in [Sign in with Apple](apple-sign-in.md#synthetic-runs) |
| `-syntheticGoogleCancel` | The simulated browser returns `error=access_denied` |
| `-syntheticServerOffline` | The server refuses every request as offline (persists for the folder) |
| `-syntheticLoadFails` | Every download of a space fails with a server error until someone taps Try again |
| `-syntheticLoadFailsOnce` | Only the first one fails, so the app has to retry by itself |
| `-syntheticServerOnline` | Ends `-syntheticServerOffline` for the folder |
| `-syntheticServerStalled` | The first session renewal is never answered |
| `-syntheticRemoved` | The trainer removes `client@example.invalid` from their space |
| `-syntheticClientLoadStalls` | Downloads of the client's space (`space-coach`) are never answered |
| `-syntheticClientLoadFails` | Downloads of the client's space fail with a server error |
| `-syntheticRevoke` | Revokes every session at launch |
| `-syntheticPeerRename` | Renames Program A to Winter training on the synthetic server at launch. The first foreground sync must bring the new name to the phone. |
| `-syntheticLibrary` | Two approved exercises in the synthetic shared library, one with a how-to |
| `-syntheticShortSession` | Access tokens last eight seconds |
| `-syntheticRefuseSettings` | The server refuses `accountSettings` pushes |
| `-lateReply <edit>` | In the offline synthetic fixture, open account B after the store reply for A but before the screen handles it. Choose `setting`, `timer`, `skip`, `correction`, `body`, or `theme` with `-failFirstTheme`. |
| `-holdRecoveryNotice` | The program Undo notice stays ten minutes, not five seconds. Needs `WORKOUT_TEST_ID` |
| `-syntheticRestoredGoals` | Gives `restored@example.invalid` another version of the `-localGoalFile` backup. `-changedCounting` or `-competingLog` makes its review blocked |
| `-staleGoalReview` | Another device renames that program just before the first goal choices are confirmed |

Identities are `name@example.invalid` and the code is `000000`. Seeded
accounts:

| Email | Space | Program |
| --- | --- | --- |
| `a@example.invalid` | personal | Program A |
| `b@example.invalid` | personal | Program B |
| `client@example.invalid` | client | Coach plan |
| `coach@example.invalid` | personal, and trainer of the client's space | Own plan, Coach plan |
| `both@example.invalid` | personal, client of `pat@`, and trainer of Lee (not joined) | Both plan, Pat plan, Lee plan |
| `pat@example.invalid` | personal, and trainer of `both@` | Pat’s own plan, Pat plan |
| Continue with Google (synthetic) | personal | Program G |
| Continue with Apple (synthetic) | none, a new account with a hidden address | none |

Any other name is a new account with no type and no space. Combine these
arguments with `WORKOUT_TEST_ID` and `-checkOfflineLaunch`, as in
[AccountSyncTests](../WorkoutGuyUITests/AccountSyncTests.swift).

For the cold-launch check, sign in as `a@example.invalid`, open Workout
and confirm that Program A appears. Relaunch with the same test folder and
`-syntheticPeerRename`. Wait for Winter training without tapping Sync or
leaving the app. `testColdLaunchPullsPeerEditWithoutAnotherForegroundOrTap`
checks the result of the first sync without assuming which becomes ready
first, the scene or the store. `testRestoredGoalsCancelRelaunchRefreshAndFinishSync`
also checks that a cancelled review returns on its own after relaunch.

## Visual fixtures for Gaius (not promoted)

Capture these later on Gaius. Add no reference PNGs until they are
reviewed. Use an iPhone 17 on iOS 26.3.x, light and dark, at the default
text size and at `UICTContentSizeCategoryAccessibilityM`. Use a fresh
`WORKOUT_TEST_ID` per state with
`-checkOfflineLaunch -syntheticAccount -AppleLanguages (en) -AppleLocale en_US`.

| State | Steps | Identifier to wait for |
| --- | --- | --- |
| Signed out card | Account tab | `account.syncCard` |
| Sign-in sheet | `account.signIn` | `signIn.sheet` |
| Local programs notice | Create a program, then `account.signIn` | `signIn.moves` |
| Code sent | Enter `a@example.invalid`, `signIn.send` | `signIn.sent` |
| Password | `signIn.usePassword`, then `coach@example.invalid` with `synthetic-password` | `signIn.password` |
| Blocked account | Sign in as `blocked@example.invalid` | The alert |
| CAPTCHA build | Add `-syntheticCaptcha` | `signIn.send` |
| Choose account type | Sign in as `new@example.invalid` | `onboarding.heading` |
| Ready, synced | Sign in as `a@example.invalid`, Account tab | `account.syncStatus` |
| Header shortcut | Sign in as `a@example.invalid`, Workout tab | `account.openSync` |
| Client role | Sign in as `client@example.invalid`, Account tab | `account.space` |
| Switcher | Sign in as `both@example.invalid`, Workout tab, `workout.space` | `spaces.row.space-both` |
| First load stopped | Sign in with `-syntheticLoadFails` | `gate.loadingStopped` |
| Offline relaunch | Sign in, wait for Program A, relaunch with `-syntheticServerOffline` | `account.offlineNotice` |
| Expired session at offline launch | Sign in with `-syntheticShortSession`, wait for Program A, advance the fixture clock one minute, relaunch with `-syntheticServerOffline` | `account.offlineNotice`. Training is open. |
| Sign in again | Sign in, relaunch with `-syntheticRevoke` | `gate.signInAgain` |
| Goal review | Restore with `-testBackupFiles -localGoalFile`, relaunch with `-syntheticRestoredGoals`, sign in as `restored@example.invalid`, `account.reviewGoals` | `account.goals.confirm` |
| Blocked goal review | As above with `-changedCounting` | `account.goals.blocked` |
| Sign-out confirm | Ready, `account.signOut` | `account.confirmSignOut` |

The synthetic server's clock is `TrainingModel.now`. Pin it with the
existing debug clock to get a deterministic "last synced" state.

## Verification

Desktop, from the repository root, with no credentials or network:

```sh
nvm use
pnpm install --frozen-lockfile
pnpm exec vitest run --dir ios ios/scripts/account-sync.test.ts
ACCOUNT_CASES=write pnpm exec vitest run --dir ios ios/scripts/account-sync.test.ts   # regenerate the transcript
```

[account-sync.test.ts](../scripts/account-sync.test.ts) runs the adapter's
PostgREST calls as synthetic users against `supabase/schema.sql` in PGlite.
It records [supabase-contract.json](../WorkoutKit/Tests/WorkoutKitTests/AccountCases/supabase-contract.json):
the account type set once, the personal space made once, accepted pushes,
older and refused rows, pulls, non-member 403, RLS isolation of another
identity, account records, a client's refused program, and membership
after `remove_client`.

Native, on Gaius:

```sh
swift test --package-path ios/WorkoutKit --filter 'testAccount|testContract|testLiveSync|testGoogleCallback|testSession|testSwitchSpaces'
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/AccountSyncTests -only-testing:WorkoutGuyUITests/SpaceSwitchingTests
ios/scripts/verify.sh
```
