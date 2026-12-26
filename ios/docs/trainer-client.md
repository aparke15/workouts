# Trainers and clients · #122

Native coaching: invitations, the clients overview, switching spaces,
assigning programs, note replies, weekly check-ins, sharing, leaving and
deleting. The rules, the store commands, the coordinator and the screens
are done. In Release the screens stay behind a gate until #120 supplies
an authorized session. DEBUG builds run every journey against an offline
synthetic server.

## Try it (DEBUG, offline)

Set `WORKOUT_TEST_ID` to a fresh UUID and launch a Debug build with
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
- Sync: `WorkoutSync/Coaching/`. `CoachingContract` defines the interface
  #120 implements. `TrainerReader` is a port of `trainerView.ts`.
  `CoachingCoordinator` runs the journeys. The synthetic server and
  authority are `#if DEBUG`.
- App: `WorkoutGuy/Coaching/` holds `CoachingModel`, `CoachingEntryView`,
  `ClientsOverviewView`, `CoachingSpacesView`, `AssignProgramView`,
  `ClientSharingView`, `CheckInSheet`, `NoteReplyView` and
  `CoachingDebugHost` (DEBUG).
- Tests: `WorkoutKitTests/Coaching/CoachingRuleTests.swift` (rules),
  `CoachingJourneyTests.swift` (two identities over real SQLite stores),
  `WorkoutGuyUITests/CoachingTests.swift`, and
  `scripts/coaching/coaching.test.ts`. The last one is the web pair: it
  runs the same fixtures through `src/domain` and checks that the Swift
  expectations match.

## The contract for #120

`CoachingCoordinator(authority:calendar:ids:now:)` depends only on
`CoachingAuthority`. That interface carries no credentials:

```swift
public protocol CoachingAuthority: Sendable {
    func grant() async throws -> CoachingGrant            // CoachingError.locked when signed out or undecided
    func transport(for grant: CoachingGrant) async throws -> any CoachingTransport
    func command<T: Sendable>(_ grant: CoachingGrant,
                              _ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T
    func show(_ space: String, from grant: CoachingGrant) async throws     // SyncLifecycle.switchTo
    func depart(_ action: CoachingDeparture, from grant: CoachingGrant) async throws // SyncLifecycle.depart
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

The production adapter must live in `WorkoutSync`, because
`SessionCoordinator` is `package`. Add it as a new file,
`SessionCoordinator+Coaching.swift`, owned by #120:

- `grant()`: read `status()`. Require `.signedIn`, a verified membership
  for the bound space and the account type from `my_account_type`. Mint a
  `CoachingGrantToken` per binding. Base `valid` on the binding, as
  `SyncBinding.valid()` does.
- `command`: `SessionCoordinator.command`. It must refuse a grant whose
  token is not the current one.
- `show`: `SessionCoordinator.switchTo`.
- `depart`: **missing today.** Add
  `SessionCoordinator.depart(_ action: Departure)`, which calls
  `lifecycle(authorized()).depart(_:)` and then rebinds, as
  `SyntheticCoachingAuthority.depart` does.
- `sync`: `SessionCoordinator.sync(stamp:)`.
- `transport(for:)` returns a `CoachingTransport` over the
  `AuthorizedTransport` RPCs used by `src/sync/supabase.ts`. Those are
  `my_spaces`, `set_account_type`, `create_space`, `join_space`,
  `new_invite_code`, `remove_client`, `shared_body_entries`,
  `shared_check_ins`, `my_body_shares`/`my_check_in_shares`,
  `set_body_share`, `set_check_in_share` and `push_records`. It also
  reads `records` by space and kind. Map the provider's errors to
  `CoachingError` (`CoachingError.from` handles `SessionError`,
  `ReplicationError` and `LifecycleError`). Never pass provider text
  through.

## Switching spaces when signed in

This works without the coaching screens, through `AccountService` and the
real `SyncLifecycle`. `AccountSpacesView` lists the account's spaces, and
`AccountModel.switchSpace` changes the shown one. See
[What the app does](auth-sync.md#what-the-app-does). `SpaceSwitchingTests`
(package and UI) cover every direction for one person, and a client with
their trainer.

## Remaining account integration (#120)

The offline host runs independently of any signed-in session. Follow the
[live sync gates](auth-sync.md#the-live-gate) before enabling an account
adapter. Leave and delete still require a safe server replay contract.

1. Entry point, in `AccountView` (or the signed-in account section from
   #120). Add a row that pushes the composable screen:

   ```swift
   NavigationLink("Trainers and clients") {
       CoachingEntryView().environment(coaching) // coaching: CoachingModel
   }
   .accessibilityIdentifier("account.coaching")
   ```

   `coaching` is `CoachingModel.production()`, which shows the gate,
   until #120 can build
   `CoachingModel(coordinator: CoachingCoordinator(authority: SessionCoachingAuthority(…), calendar: .current, ids: …, now: …))`.
   Make one model per signed-in account. Replace it at account change and
   sign-out. The model also drops another account's state by itself.
2. Where the workout shows an exercise note for a
   client space, present
   `NoteReplyView(exercise:exerciseName:week:)` in the same environment.
3. When #120 switches space, departs, signs out or receives
   an authorization-loss callback outside these screens, call
   `await coordinator.invalidate()`, then `model.refresh()`.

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
  confirmation shown before a switch cannot act after it. Unsent edits
  block a departure until they are sent, or until a second confirmation
  drops them. The real `SyncLifecycle` removes the space's rows from the
  phone.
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

- The live adapter (`SessionCoachingAuthority`, the RPC transport) and
  `SessionCoordinator.depart`. These are #120's. Production stays gated.
- Deleting the whole account from coaching (`Departure.deleteAccount`) is
  left to #120's account screen.
- The "stalled" flag: `clients.ts` takes a phase 21 detector, but
  `trainerView.ts` never passes one. Here the case and its text exist
  (`flags(_:now:lastWeek:stalled:)`), and the overview does not raise it,
  matching web.
- Library behavior by role. The web differs in two places, and both rules
  are here and tested: `CoachingPolicy.showsTagFilter(in:)` (no tag
  filter in a client's space) and `CoachingCopy.deleteProgram(_:in:)`.
  Wiring them into `ProgramLineupView` and the program sheet is part of
  the shell hookup, so those existing files are left alone.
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
```

Gaius (Xcode):

```sh
ios/scripts/verify.sh --filter 'CoachingRuleTests|CoachingJourneyTests'
ios/scripts/verify.sh -only-testing:WorkoutGuyUITests/CoachingTests
```
