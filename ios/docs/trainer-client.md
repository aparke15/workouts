# Trainers and clients · #122

Native coaching: invitations, the clients overview, switching spaces,
assigning programs, note replies, weekly check-ins, sharing, leaving and
deleting. The screens run over the signed-in account session, and have only
been tested against synthetic servers. Release builds have no provider until
[the live gate](auth-sync.md#the-live-gate) opens, so they show an
explanation instead. Leaving a trainer and deleting a client's space need
`depart_space` on the server (see
[Leaving and deleting](#leaving-and-deleting-when-signed-in)).

## Try it (DEBUG, offline)

**Signed in.** Launch with `-checkOfflineLaunch -syntheticAccount` and a
fresh `WORKOUT_TEST_ID`. Sign in as `both@example.invalid` (code 000000),
then open Account, "Trainers and clients". `pat@` is their trainer. The
other identities are listed in `SyntheticAccountServer`. Add
`-syntheticDeparture request|reply|connection|refusal` to disturb the next
leave or delete, `-syntheticServerOffline` or `-syntheticServerOnline` for a
relaunch, and `-syntheticOldServer` for a server without `depart_space`.

**Fixed scenarios.** Set `WORKOUT_TEST_ID` to a fresh UUID and launch a Debug build with
`-checkOfflineLaunch -coachingScenario <name>`. The test route requires
both the isolated test ID and the offline network guard. It uses the app
theme and replaces the training root before its account tasks can start.
Each launch gets a new temporary store. The synthetic server runs in
memory and does not use the network, Keychain or a real account. **Act
as** switches to another identity on the same server, so you can follow a
change from one person to the other.

| Scenario | Who | Shows |
| --- | --- | --- |
| `trainer` | Avery, own programs | Overview of Casey, Jordan (invited), Riley, Sam. Assign. Add client. Invite codes |
| `trainerInClient` | Avery in Sam's space | Sam's shoulder note (week 5) with the reply box. Delete Sam's space |
| `client` | Sam in Avery's space | This week's check-in, sharing toggles, Avery's reply, Leave |
| `dualRole` | Casey | Avery's client in `space-casey`, and Morgan's trainer |
| `offline` | Avery, offline | Cards without training, refused actions, cached spaces |

The fixtures live in `CoachingFixtures` ([SyntheticCoaching.swift](../WorkoutKit/Sources/WorkoutSync/Coaching/SyntheticCoaching.swift)).
They are pinned to Wed 2026-12-16 15:00 UTC in America/New_York. All names
and addresses are made up (`*.test`).

## Files

- Domain (Foundation only): `WorkoutDomain/Coaching/`. `CoachingSpace` and
  `InviteCode` port spaceLabel and the invite rules. `CoachingCalendar`
  has the Sunday weeks. `ClientSummary` ports `src/domain/clients.ts`.
  `CheckIns` covers check-in reads and writes. `ProgramAssignment` ports
  copyProgram and assignTransition. `CoachingPolicy` holds the role rules,
  `NoteReplies` and the confirmation copy.
- Store: `WorkoutStore/Coaching/CoachingCommands.swift` adds check-ins,
  note replies, the assignment source and the unsent count. Every command
  needs an account owner and the grant's shown space.
- Sync: `WorkoutSync/Coaching/`. `CoachingContract` defines
  `CoachingAuthority` and `CoachingTransport`. `SessionCoachingAuthority`
  and `SessionCoachingTransport` implement them over `AccountService`, and
  `SupabaseCoaching` maps each call to the web's RPC. `TrainerReader` is a
  port of `trainerView.ts`. `CoachingCoordinator` runs the journeys.
  `SyntheticAccountCoaching` (the signed-in synthetic server) and
  `SyntheticCoaching` (the offline host) are `#if DEBUG`.
- App: `WorkoutGuy/Coaching/` holds `CoachingModel`, `CoachingEntryView`,
  `ClientsOverviewView`, `CoachingSpacesView`, `AssignProgramView`,
  `ClientSharingView`, `CheckInSheet`, `NoteReplyView`,
  `CoachingAccountCard` (the Account card and the root modifier),
  `WorkoutNoteReply` and `CoachingDebugHost` (DEBUG).
- Tests: `WorkoutKitTests/Coaching/CoachingRuleTests.swift` (rules),
  `CoachingJourneyTests.swift` (two identities over real SQLite stores),
  `SessionCoachingTests.swift` (the same through signed-in accounts),
  `SupabaseContractTests.swift` (replies recorded from `schema.sql`),
  `WorkoutGuyUITests/CoachingTests.swift`, and
  `scripts/coaching/coaching.test.ts`. The last one is the web pair: it
  runs the same fixtures through `src/domain` and checks that the Swift
  expectations match.

## The contract

`CoachingCoordinator(authority:calendar:ids:now:)` depends only on
`CoachingAuthority`. That interface carries no credentials:

```swift
public protocol CoachingAuthority: Sendable {
    func grant() async throws -> CoachingGrant            // CoachingError.locked when signed out or undecided
    func transport(for grant: CoachingGrant) async throws -> any CoachingTransport
    func command<T: Sendable>(_ grant: CoachingGrant,
                              _ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T
    func show(_ space: String, from grant: CoachingGrant) async throws     // SyncLifecycle.switchTo
    func depart(_ action: CoachingDeparture, membership: UUID,
                from grant: CoachingGrant) async throws   // SyncLifecycle.depart
    func sync(_ grant: CoachingGrant) async throws
}
```

A `CoachingGrant` holds the validated account, the account type, the shown
space with this account's role and the shown space ID. It also holds the
generation, the last verified memberships and a token that is compared by
identity. Its `valid` closure must turn false at sign-out, expiry, an
authorization-loss callback or an account change. It must never turn
true again. The coordinator checks cancellation, its epoch, the
transition flag, `isValid` and the token after every suspension. A stale
reply throws `CoachingError.stale`. No card, share or result from an
older grant reaches the screen.

### Through the signed-in session

`SessionCoachingAuthority` holds no credentials. It resolves each grant to
the exact `ScopeToken` it was made for, and `AccountService` refuses any
other.

- `grant()` is `AccountService.coachingGrant()`. The grant's `valid` ends
  with the scope: at a switch, a lock, sign-out, removal or a new session.
  An account type that can't be read is `accountTypeKnown == false`, so
  nobody is asked to choose again while offline.
- `command` is `AccountService.perform`, and `sync` and `show` are
  `request(.refresh)` and `request(.switchSpace)`. The app passes its own
  queue, so a coaching switch never overlaps another one and training
  leaves the old space first.
- `transport(for:)` sends a named `ScopedRequest` for each call.
  `SessionCoordinator.scoped` checks the binding before and after it. An
  expired access token is renewed once.
- `depart` is `AccountService.depart`. It returns only once the server has
  accepted. See [below](#leaving-and-deleting-when-signed-in).

| Operation | Call |
| --- | --- |
| `coaching.spaces` | `my_spaces` |
| `coaching.createClient` | `create_space` (never personal) |
| `coaching.join` | `join_space` |
| `coaching.newInviteCode`, `coaching.removeClient` | `new_invite_code`, `remove_client` |
| `coaching.records` | GET `records` by space and kind, 1,000 at a time |
| `coaching.push` | `push_records` into a client's space |
| `coaching.sharedBodyEntries`, `coaching.sharedCheckIns` | `shared_body_entries`, `shared_check_ins` |
| `coaching.bodyShares`, `coaching.checkInShares` | `my_body_shares`, `my_check_in_shares` |
| `coaching.setBodyShare`, `coaching.setCheckInShare` | `set_body_share`, `set_check_in_share` |

`join_space` refuses an expired and a used code with the same SQLSTATE, so
the adapter reads its message to choose between two of our own. If the
server rewords it, the person sees a plain refusal. No provider text goes
any further.

## Switching spaces when signed in

This works without the coaching screens, through `AccountService` and the
real `SyncLifecycle`. `AccountSpacesView` lists the account's spaces, and
`AccountModel.switchSpace` changes the shown one. See
[What the app does](auth-sync.md#what-the-app-does). `SpaceSwitchingTests`
(package and UI) cover every direction for one person, and a client with
their trainer.

## In the app

- The last card on the Account tab, "Trainers and clients"
  (`account.coaching`), opens `CoachingEntryView`. The app root pushes it,
  because a switch rebuilds the Account tab underneath.
- `CoachingSession` follows the session from outside the `NavigationStack`,
  so it keeps working while the coaching screen is open. A new scope drops everything the
  screen held, and an ended session closes it. There is one `CoachingModel`.
- The overview sorts by needs attention (the default), quietest or name.
  Quietest puts the longest time since a finished workout first, as on web.
  A client who hasn't joined yet has no training to sort by.
- A card says "doesn’t share check-ins" when the client has sharing off,
  and "Hasn’t joined yet" while the invite is open.
- Tapping a card opens the client's space on their Workout tab. It uses the
  same switch as `AccountSpacesView`, so unsent changes go up first, or the
  switch is refused with the reason. Cards can't be tapped until all of them
  have loaded, because the order can still change until then. Each card is
  one button, `client.open.<space id>`. Its invite buttons stay separate.
- `WorkoutNoteReply` shows the reply under the active exercise in a
  client's or trainer's space, and nothing in a personal one.
- Adding, joining or removing asks the account to sync, so the space
  switcher has the new list.
- A trainer can filter and edit tags in their personal library. When
  viewing a client, Programs hides the tag filter, row tags, spoken tag
  values and the tag editor. The confirmation for deleting a trained
  program names the client overview as well as Calendar and Progress.
  The five-second Undo and 30-day recovery rules stay the same.
  [SpaceSwitchingTests](../WorkoutGuyUITests/SpaceSwitchingTests.swift)
  uses `librarycoach@example.invalid` to check both spaces and cancel
  the deletion. This fixture includes a tagged older program in each
  space so an empty list cannot pass the filter check.

## Leaving and deleting when signed in

`leave_space` and `delete_space` answer nothing that ties a reply to one
request, so a phone that lost the reply couldn't tell what happened. Both
apps now call `depart_space(operation, action, space, membership)` instead:

1. **The operation.** The phone saves a random ID in `lifecycle_pending`
   before it sends anything. Sending it again returns the first answer and
   does nothing more.
2. **The answer** is `accepted` or not, for that exact operation. An
   accepted one is kept in the `departures` table until the person deletes
   their account, so a phone that was off for a year still gets it. A
   refusal isn't stored, because asking again gives the same answer: the
   membership it names can't come back.
3. **The membership.** `my_spaces` gives each stay in a space its own ID.
   Joining again makes a new one. The operation names the account (from the
   session), the space and the stay the person reviewed. A later stay,
   another space or somebody else's operation is never touched.
   The phone also compares the reviewed stay with a fresh list first.
4. **Unsent changes.** Leaving sends this phone's edits first and refuses
   while one can still go up, as on web (#218), or while a workout is in
   progress. An edit the server *refused* can never go up. It doesn't block
   leaving, but the confirmation says it will be lost. Deleting waits for
   nothing, because it deletes the space for both people. The other
   person's unsent edits in that space are dropped when their device next
   syncs. Check-ins and weigh-ins belong to the account and stay.

A second phone that asks to end the same stay is told yes. The old
invite code stops working, so the client can't return without a new one.

**A lost reply.** The space closes when the request goes out, and no edit
can be added after that. `AccountService` asks again once at once, then at
each launch, sign-in and sync. Until then `AccountSnapshot.departure` is
`waiting` and `AccountGateView` shows "Leaving isn't confirmed yet". The
app root says how it ended if the coaching screen is no longer there. A
refusal reopens the space with everything in it.

**An older server.** Without the `membership` column in `my_spaces` the
iPhone sends nothing and points to the web. The web falls back to
`leave_space` and `delete_space`.

## Behavior and limits

- **Privacy.** A trainer reads client content only through
  `TrainerReader`: summaries, shared check-ins and shared weigh-ins. Those
  results stay in memory and are never written to SQLite, logs or
  exports. The tests query both `records` and `staged` through a separate
  read-only connection for client text and IDs. They also check the phone
  backup export where the store allows one. The synthetic server logs only
  operation names. `CoachingError.message` never contains provider text,
  addresses or record text.
- **Roles.** These follow `supabase/schema.sql`. A client writes training
  and notes. A trainer writes programs and replies in a client's space,
  and anything except replies in their own space. The server model
  refuses role violations even when the coordinator is bypassed.
  Check-ins and body entries belong to the client's account and stay with
  the client after they leave.
- **Sharing.** As on web, a toggle applies at once and a notice says
  what changed ("stopped sharing your body weight with …"). The toggle
  then shows the server's answer. A revoked share is gone from the
  trainer's next read. Removing a client or
  deleting a space ends that client's shares.
- **Leaving and deleting.** Both use the web's exact confirmation text.
  A review is tied to its grant token, epoch, generation and space, so a
  confirmation shown before a switch cannot act after it. The real
  `SyncLifecycle` removes the space's rows from the phone.
- **Reporting.** "Report a problem" sits beside leaving and deleting, and
  under a note or reply the other person wrote. It opens an email to
  support with a fixed subject, and puts nothing from the app in it.
- **Removal from elsewhere.** When the shown space is missing from a
  fresh list, `lostShown` is set. The next sync clears the space through
  `.lostAccess`.
- **Assigning.** Copies go straight to each client's space, four clients
  at a time, in batches of 400 with the program record last. The grant is
  checked before each batch, so a session that ended mid-assign sends
  nothing more. Each failure is reported per client, and copies that landed
  are reported even if the grant changed meanwhile. Nothing on the
  trainer's phone changes. A copy without a confirmed answer keeps its IDs
  in memory, so a retry finds it or sends the same one again. That memory
  ends with the app, a changed source program or another account.
- **Offline.** Cached spaces still show. Trainer reads return cards
  without summaries. Assigns and share changes fail with a clear message.
  Check-ins and replies save locally and sync when the connection returns.

### Deliberate differences from web

- Only a trainer account showing a space where they are the trainer can
  assign. On the web, the source is whatever program is open. Showing a
  client's space and assigning their program to someone else is refused
  here.
- Saving a check-in with no change writes nothing.

### Not implemented yet

- Any run against a hosted service: two real identities and a web peer.
- Deleting the whole account isn't part of coaching. It's on the
  [Account tab](auth-sync.md#deleting-the-account).
- The "stalled" flag: `clients.ts` takes a phase 21 detector, but
  `trainerView.ts` never passes one. Here the case and its text exist
  (`flags(_:now:lastWeek:stalled:)`), and the overview does not raise it,
  matching web.
- Two-tab web runs and a real peer. The paired check is the vitest above,
  run on the same fixture records. Live two-device runs need a disposable
  test project.

## Visual capture (Gaius, later)

Launch the offline scenario as above with
`-AppleLanguages (en) -AppleLocale en_US`, `TZ=America/New_York` and a
fresh `WORKOUT_TEST_ID`. Capture these at the default size and at
Accessibility L in both Midnight and Paper. Use the existing Debug
appearance pin (`NAVIGATION_MODE`) for system dark and light captures.
Leave it unset for checks against a saved theme.

1. `trainer`, the top of the overview, ordered by needs attention.
2. `trainer`, scrolled to Jordan's invite code.
3. `trainer`, Assign with Sam and Riley chosen, mode Queue after current.
4. `trainerInClient`, Sam's note with the reply box.
5. `client`, the check-in sheet with sleep 5 chosen.
6. `client`, sharing, after turning body weight off (the notice).
7. `client`, the Leave? confirmation.
8. `offline`, overview cards without training.

These are new captures. Do not promote any of them to references
without review, and leave the existing PNGs alone.

## Verify

Desktop (any OS, Node from `.nvmrc`):

```sh
pnpm install --frozen-lockfile
pnpm exec vitest run scripts/coaching
pnpm exec vitest run --dir ios ios/scripts/account-sync.test.ts
```

Gaius (Xcode):

```sh
ios/scripts/verify.sh --filter 'CoachingRuleTests|CoachingJourneyTests|SessionCoachingTests|testContract'
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/CoachingTests
```
