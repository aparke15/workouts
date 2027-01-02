import Foundation
import WorkoutDomain
import WorkoutStore

/// Everything a build needs to reach an identity provider and the record
/// service. Credentials and adapters stay inside WorkoutSync. Release builds
/// get `unconfigured` until the live gate in LiveSync.swift opens.
public struct AccountEnvironment: Sendable {
    struct Google: Sendable {
        let callbackScheme: String
        let authorize: @Sendable (_ challenge: String) -> URL?
    }

    let remote: (any SessionTransport)?
    let vault: (any SessionVault)?
    let captchaRequired: Bool
    let google: Google?
    let apple: Bool
    let now: @Sendable () -> Int64

    package init(remote: (any SessionTransport)?, vault: (any SessionVault)?, captchaRequired: Bool,
                 google: (callbackScheme: String, authorize: @Sendable (String) -> URL?)?,
                 apple: Bool = false, now: @escaping @Sendable () -> Int64) {
        self.remote = remote
        self.vault = vault
        self.captchaRequired = captchaRequired
        self.google = google.map { Google(callbackScheme: $0.callbackScheme, authorize: $0.authorize) }
        self.apple = apple
        self.now = now
    }

    /// Local training only. Account data already on the device stays closed.
    public static let unconfigured = AccountEnvironment(remote: nil, vault: nil, captchaRequired: false,
                                                        google: nil, now: { 0 })

    public var isConfigured: Bool { remote != nil }
}

/// The app-facing session boundary for one WorkoutStore. Serializes sign-in,
/// validation, sync, switch and sign-out, issues ScopeTokens and refuses any
/// work naming an older token. Snapshots carry a revision; apply only newer ones.
///
/// Not a second auth boundary: every read and write still goes through the
/// SessionCoordinator binding, which the store checks at dispatch, reply and
/// commit (S4, S5).
public actor AccountService {
    private let store: WorkoutStore
    private let environment: AccountEnvironment
    private let stamp: @Sendable () -> TrainingWrite
    private var coordinator: SessionCoordinator?
    private var epoch: UInt64 = 1
    private var revision: UInt64 = 0
    private var phase: AccountSnapshot.Phase = .unavailable
    private var context: AccountContext?
    private var activity: AccountSnapshot.Activity = .idle
    // Network failures and retries cannot release a first-load lock. Only
    // the store for this grant knows when training may open.
    private var spaceLocked = false
    private var pending = 0, refused = 0, refusedInSpace = 0
    private var refusals: [RefusedChange] = []
    private var lastSyncedAt: Int64?
    private var goalReview: GoalConflict?
    /// Why the last goal choices were not saved.
    private var goalRefusal: GoalReviewError?
    private var attempt: SignInAttempt?
    private var identity: SignInIdentity?
    private var localTraining = LocalTraining.empty
    private var syncing = false
    private var accountDeleted = false
    /// The latest leave or delete, for the screens. The store decides
    /// whether one is still waiting.
    private var departure: SpaceDeparture?
    /// Coaching's view of the open grant. Replaced whenever a grant ends.
    private var life = CoachingLife()
    /// A chosen account type never changes, so it is asked for once.
    private var chosenType: (account: String, type: AccountType)?
    /// The grant whose shared library is being refreshed (LibrarySync), and
    /// whether to go round again when that finishes.
    var libraryRun: ScopeToken?
    var libraryAgain = false
    var openScope: ScopeToken? { phase == .ready ? context?.scope : nil }
    func time() -> Int64 { environment.now() }

    public init(store: WorkoutStore, environment: AccountEnvironment,
                stamp: @escaping @Sendable () -> TrainingWrite) {
        self.store = store
        self.environment = environment
        self.stamp = stamp
    }

    // MARK: state

    private func publish() -> AccountSnapshot {
        revision &+= 1
        return AccountSnapshot(
            revision: revision, phase: phase, context: context, activity: activity,
            spaceLocked: spaceLocked, pending: pending, refused: refused, refusedInSpace: refusedInSpace, refusals: refusals,
            lastSyncedAt: lastSyncedAt,
            goalReview: goalReview, attempt: attempt,
            localTraining: phase == .signedOut ? localTraining : .empty, captchaRequired: environment.captchaRequired,
            googleAvailable: environment.google != nil, appleAvailable: environment.apple,
            identity: phase == .ready ? identity : nil,
            accountDeleted: phase == .signedOut && accountDeleted, departure: departure)
    }

    public func snapshot() -> AccountSnapshot { publish() }

    /// True only for the token this service issued most recently.
    public func isCurrent(_ scope: ScopeToken) -> Bool { current(scope) != nil }

    private func current(_ scope: ScopeToken) -> SessionCoordinator? {
        guard phase == .ready, let coordinator, context?.scope == scope else { return nil }
        return coordinator
    }

    /// Every grant change. Nothing issued before survives, including the
    /// counts, so a badge can never describe the previous account.
    private func invalidate() {
        epoch &+= 1
        life.end()
        life = CoachingLife()
        libraryRun = nil
        libraryAgain = false
        context = nil
        identity = nil
        spaceLocked = false
        pending = 0
        refused = 0
        refusedInSpace = 0
        refusals = []
        lastSyncedAt = nil
        goalReview = nil
        activity = .idle
    }

    private func claim() async throws -> SessionCoordinator {
        if let coordinator { return coordinator }
        guard let remote = environment.remote, let vault = environment.vault else { throw AccountError.notConfigured }
        invalidate()
        let next = try await SessionCoordinator(store: store, remote: remote, vault: vault,
                                                captchaRequired: environment.captchaRequired, now: environment.now)
        coordinator = next
        return next
    }

    private func signedOut(deleted: Bool = false) async {
        invalidate()
        phase = .signedOut
        accountDeleted = deleted
        attempt = nil
        departure = nil
        await readLocalTraining()
    }

    private func record(_ answer: (departure: PendingDeparture, accepted: Bool)?) {
        guard let answer, let action = CoachingDeparture(answer.departure.action) else { return }
        departure = SpaceDeparture(id: answer.departure.request, action: action,
                                   answer: answer.accepted ? .accepted : .refused)
    }

    /// Close the account, and say so if a departure is what it waits for.
    private func closed(_ error: Error) async -> AccountSnapshot {
        await close(error, coordinator)
        if let saved = try? await store.waitingDeparture(), let action = CoachingDeparture(saved.action) {
            departure = SpaceDeparture(id: saved.request, action: action, answer: .waiting)
        } else if departure?.answer == .waiting {
            departure = nil
        }
        return publish()
    }

    private func readLocalTraining() async {
        localTraining = (try? await store.localTraining()) ?? .empty
    }

    /// Close the account and say why. A confirmed deletion stays one until
    /// the server answers. A refused session may mean another device
    /// deleted the account.
    private func close(_ error: Error, _ session: SessionCoordinator?) async {
        let deleting = await session?.deletionPending() ?? false
        lock(error)
        if deleting {
            // Once the server has answered, only this iPhone's cleanup is left.
            let answered = (try? await session?.status()) == .pendingSignOut
            let ended = phase == .locked(.signInAgain) || phase == .locked(.storage)
            phase = .deleting(ended && !answered ? .signIn : .waiting)
        } else if phase == .locked(.signInAgain), await session?.accountGone() == true, phase == .locked(.signInAgain) {
            phase = .locked(.deleted)
        }
    }

    private func lock(_ error: Error) {
        invalidate()
        attempt = nil
        switch error as? SessionError {
        case .offline?: phase = .locked(.offline)
        case .unauthorized?, .locked?: phase = .locked(.signInAgain)
        case .storage?: phase = .locked(.storage)
        case .pendingSignOut?: phase = .signingOut
        default: phase = .locked(.unavailable)
        }
    }

    // MARK: launch and recovery

    /// Opens the account's last space from this iPhone before any request, so
    /// a slow or missing connection never holds up training. The sync that
    /// follows confirms the session and membership, then sends. An anonymous
    /// installation stays on the unmanaged local path until sign-in starts.
    public func start(online: Bool) async -> AccountSnapshot {
        let shown: ShownSpace
        do { shown = try await store.shownSpace() } catch {
            phase = .locked(.storage)
            return publish()
        }
        guard environment.isConfigured else {
            phase = shown.owner == .anonymous ? .unavailable : .locked(.unavailable)
            return publish()
        }
        if shown.owner == .anonymous {
            await signedOut()
            return publish()
        }
        return await reopen(online: online, savedFirst: true)
    }

    /// A fresh coordinator for the current durable scope. Recovery of a
    /// pending departure or removal changes the scope, so validate again.
    /// `savedFirst` opens from this device, if it can, without asking.
    private func reopen(online: Bool, savedFirst: Bool = false) async -> AccountSnapshot {
        // The old grant ends here. Let a renewal it started store its token
        // first, or the next coordinator would send one already used.
        let previous = coordinator
        coordinator = nil
        attempt = nil
        invalidate()
        await previous?.settle()
        var deleting = false
        for _ in 0..<3 {
            do {
                let next = try await claim()
                if await next.deletionPending() { deleting = true }
                switch try await next.status() {
                case .signedOut:
                    await signedOut(deleted: deleting)
                    return publish()
                case .pendingSignOut: phase = .signingOut
                case .locked, .ready: phase = deleting ? .deleting(.waiting) : .locked(.checking)
                }
                if savedFirst, try await openSaved(next, activity: online ? .syncing : .offline) { return publish() }
                try await next.resume(online: online)
                if try await next.status() == .signedOut {
                    await signedOut(deleted: deleting)
                    return publish()
                }
                try await establish(next)
                return publish()
            } catch {
                let session = error as? SessionError
                record(await coordinator?.takeDecision())
                if session == .scopeChanged || error as? LifecycleError == .denied {
                    coordinator = nil
                    continue
                }
                return await closed(error)
            }
        }
        return await closed(SessionError.unavailable)
    }

    private func openSaved(_ session: SessionCoordinator, activity: AccountSnapshot.Activity) async throws -> Bool {
        guard try await session.openSaved() else { return false }
        try await establish(session)
        self.activity = activity
        return true
    }

    private func establish(_ session: SessionCoordinator) async throws {
        let backlog = try await session.command { try $0.syncBacklog() }
        let role = await session.role, remembered = await session.remembered, spaces = await session.memberships
        let signsIn = await session.identity
        guard case .account(let account) = backlog.shown.owner else { throw SessionError.scopeChanged }
        invalidate()
        identity = signsIn
        phase = .ready
        context = AccountContext(scope: ScopeToken(epoch: epoch, account: account, shown: backlog.shown),
                                 role: role.map(AccountRole.init), spaces: spaces.map { AccountSpace($0) },
                                 accountType: nil, accountTypeKnown: false,
                                 remembered: remembered.map { AccountSpace($0) })
        apply(backlog)
    }

    /// A renewal can say more about how the person signs in than the session
    /// saved on this iPhone did.
    private func readIdentity(_ session: SessionCoordinator) async {
        let now = await session.identity
        if phase == .ready, coordinator === session { identity = now }
    }

    private func apply(_ backlog: SyncBacklog) {
        pending = backlog.pending
        refused = backlog.refused
        refusedInSpace = backlog.refusedInSpace
        refusals = backlog.refusals
        // A sync of this grant is newer than what was read at launch.
        if lastSyncedAt == nil { lastSyncedAt = backlog.lastSyncedAt }
        spaceLocked = backlog.availability == .locked
        if backlog.availability == .ready { goalReview = nil }
    }

    // MARK: sign-in

    /// Call when the sign-in sheet opens. Training may have changed since.
    public func reviewSignIn() async -> AccountSnapshot {
        if phase == .signedOut { await readLocalTraining() }
        return publish()
    }

    private func signInAllowed() async throws -> SessionCoordinator {
        guard environment.isConfigured else { throw AccountError.notConfigured }
        switch phase {
        case .signedOut:
            await readLocalTraining()
            do { try await store.checkFirstSignIn() } catch { throw AccountError.from(error) }
        case .locked, .deleting: break
        case .ready: throw AccountError.busy
        case .signingOut: throw AccountError.pendingSignOut
        case .unavailable: throw AccountError.notConfigured
        }
        return try await claim()
    }

    private func signInFailure(_ error: Error) -> Error {
        let mapped = AccountError.from(error, signingIn: phase != .signedOut)
        return mapped is AccountError || mapped is CancellationError ? mapped : AccountError.unavailable
    }

    public func sendCode(to email: String, captcha: String?) async throws -> AccountSnapshot {
        let session = try await signInAllowed()
        do {
            let id = try await session.sendCode(to: email, captcha: captcha)
            attempt = SignInAttempt(id: id, kind: .email)
            return publish()
        } catch { throw signInFailure(error) }
    }

    /// An invalid code keeps the attempt for another try, as on web.
    public func verify(_ id: UUID, code: String, captcha: String?) async throws -> AccountSnapshot {
        guard let session = coordinator, attempt?.id == id, attempt?.kind == .email else {
            throw AccountError.staleAttempt
        }
        do { try await session.verify(id, code: code, captcha: captcha) }
        catch {
            if let settled = await settledDeletion() { return settled }
            if let finished = try await afterDeparture(session) { return finished }
            let mapped = signInFailure(error)
            let retryable = [AccountError.invalidCode, .captchaRequired, .offline, .refused]
            if attempt?.id == id, !retryable.contains(where: { $0 == mapped as? AccountError }) { attempt = nil }
            throw mapped
        }
        if attempt?.id == id { attempt = nil }
        do { try await establish(session) } catch { lock(error) }
        return publish()
    }

    /// For the few accounts that were given a password. From the reply on,
    /// the same path as a code: it replaces an attempt still waiting.
    public func signIn(email: String, password: String, captcha: String?) async throws -> AccountSnapshot {
        let session = try await signInAllowed()
        attempt = nil
        do { try await session.signIn(email: email, password: password, captcha: captcha) }
        catch {
            if let settled = await settledDeletion() { return settled }
            if let finished = try await afterDeparture(session) { return finished }
            throw signInFailure(error)
        }
        do { try await establish(session) } catch { lock(error) }
        return publish()
    }

    public func beginGoogle() async throws -> GoogleRequest {
        guard let google = environment.google else { throw AccountError.notConfigured }
        let session = try await signInAllowed()
        let challenge: GoogleChallenge
        do { challenge = try await session.beginGoogle() } catch { throw signInFailure(error) }
        guard let url = google.authorize(challenge.challenge) else {
            await session.cancel(challenge.state)
            throw AccountError.unavailable
        }
        attempt = SignInAttempt(id: challenge.state, kind: .google)
        return GoogleRequest(attempt: challenge.state, url: url, callbackScheme: google.callbackScheme)
    }

    /// Pass nil when the browser sheet closed without a callback. Any
    /// callback consumes the attempt before exchange, so a replay or a
    /// callback for an older attempt never reaches the provider.
    public func finishGoogle(_ id: UUID, callback: URL?) async throws -> AccountSnapshot {
        guard let session = coordinator, let google = environment.google else { throw AccountError.staleAttempt }
        let parsed = callback.flatMap { GoogleCallback.parse($0, scheme: google.callbackScheme) }
        var code: String?
        if case .code(let value)? = parsed { code = value }
        if attempt?.id == id { attempt = nil }
        do { try await session.finishGoogle(state: id, code: code) }
        catch is CancellationError {
            if callback == nil || parsed == .cancelled { throw AccountError.cancelled }
            throw parsed == .blocked ? AccountError.blocked : AccountError.unavailable
        } catch {
            if let settled = await settledDeletion() { return settled }
            if let finished = try await afterDeparture(session) { return finished }
            throw signInFailure(error)
        }
        do { try await establish(session) } catch { lock(error) }
        return publish()
    }

    public func beginApple() async throws -> AppleRequest {
        guard environment.apple else { throw AccountError.notConfigured }
        let session = try await signInAllowed()
        let challenge: AppleChallenge
        do { challenge = try await session.beginApple() } catch { throw signInFailure(error) }
        attempt = SignInAttempt(id: challenge.state, kind: .apple)
        return AppleRequest(attempt: challenge.state, nonce: challenge.nonce)
    }

    /// Pass nil when Apple's sheet closed without an ID token. The attempt is
    /// used up either way.
    public func finishApple(_ id: UUID, token: String?) async throws -> AccountSnapshot {
        guard let session = coordinator, environment.apple else { throw AccountError.staleAttempt }
        if attempt?.id == id { attempt = nil }
        do { try await session.finishApple(state: id, token: token) }
        catch is CancellationError { throw AccountError.cancelled }
        catch {
            if let settled = await settledDeletion() { return settled }
            if let finished = try await afterDeparture(session) { return finished }
            throw signInFailure(error)
        }
        do { try await establish(session) } catch { lock(error) }
        return publish()
    }

    /// Apple says this person removed the app's access. An account with
    /// another way in keeps working. Otherwise it closes until they sign in
    /// again. Their unsent edits stay on the iPhone.
    public func appleAccessRemoved(user: String) async -> AccountSnapshot {
        guard phase == .ready, let session = coordinator, let identity, identity.appleOnly,
              identity.appleUser == user else { return publish() }
        do { try await session.appleAccessRemoved() } catch { return publish() }
        return await closed(SessionError.unauthorized)
    }

    /// The step before deleting an account that has an Apple identity. `code`
    /// comes from Apple's sheet moments earlier. Nil: the person closed it.
    /// Never throws, because a deletion must go ahead without it (TN3194).
    public func revokeApple(code: String?, from scope: ScopeToken) async -> AppleRevocation {
        guard let session = current(scope), let code, !code.isEmpty else { return .byHand }
        return (try? await session.revokeApple(code: code)) == true ? .revoked : .byHand
    }

    /// Signing in again as the owner of a deletion still waiting for its
    /// answer sends it first. Show where that ended: signed out, or the
    /// account open again after a refusal. Nil when this sign-in had none,
    /// or it is still waiting.
    private func settledDeletion() async -> AccountSnapshot? {
        guard case .deleting = phase, let session = coordinator, await !session.deletionPending() else { return nil }
        if (try? await session.status()) == .signedOut {
            await signedOut(deleted: true)
            return publish()
        }
        return await reopen(online: true)
    }

    /// The person signed in while a leave or delete still waited, and the
    /// server has now answered it. The space changed, so the same sign-in goes
    /// on under a new coordinator instead of failing.
    private func afterDeparture(_ session: SessionCoordinator) async throws -> AccountSnapshot? {
        guard let credentials = await session.takeInterrupted() else { return nil }
        record(await session.takeDecision())
        attempt = nil
        coordinator = nil
        do {
            let next = try await claim()
            try await next.continueSignIn(credentials)
            try await establish(next)
        } catch {
            lock(SessionError.unauthorized)
            throw AccountError.from(error) as? AccountError == .offline ? AccountError.offline : AccountError.expired
        }
        return publish()
    }

    public func cancelSignIn() async -> AccountSnapshot {
        if let attempt { await coordinator?.cancel(attempt.id) }
        attempt = nil
        return publish()
    }

    // MARK: sync

    /// Launch, foreground, reconnect, periodic and after-edit triggers all
    /// come here. A locked session retries validation when online; a pending
    /// sign-out retries the server step; a ready one runs one sync.
    public func sync(online: Bool) async -> AccountSnapshot {
        await sync(online: online, refreshed: false)
    }

    /// `refreshed`: this trigger already renewed the session, so a server
    /// that still calls it expired must not cause another renewal.
    private func sync(online: Bool, refreshed: Bool, resolution: GoalResolution? = nil) async -> AccountSnapshot {
        var refreshed = refreshed
        guard environment.isConfigured else { return publish() }
        switch phase {
        case .locked(.signInAgain) where online:
            // Only the server's word that the account is gone changes this.
            if attempt == nil, await coordinator?.accountGone() == true, phase == .locked(.signInAgain) {
                phase = .locked(.deleted)
            }
            return publish()
        case .deleting where online:
            // Reopening would end a sign-in that is waiting for its code.
            guard attempt == nil else { return publish() }
            return await reopen(online: true)
        case .locked(let reason) where online && reason != .storage && reason != .deleted:
            let reopened = await reopen(online: true)
            guard reopened.phase == .ready else { return reopened }
            refreshed = true
        case .signingOut where online:
            return await reopen(online: true)
        case .ready: break
        default: return publish()
        }
        guard let session = coordinator, let scope = context?.scope else { return publish() }
        guard online else {
            activity = .offline
            if let backlog = try? await session.command({ try $0.syncBacklog() }), context?.scope == scope {
                apply(backlog)
            }
            return publish()
        }
        guard !syncing else { return publish() }
        syncing = true
        activity = .syncing
        let list: [Membership]
        let renewals = await session.renewals
        do {
            list = try await session.syncReporting(resolution: resolution, stamp: stamp)
        } catch {
            if await session.renewals != renewals { refreshed = true }
            syncing = false
            await readIdentity(session)
            guard context?.scope == scope else { return publish() }
            return await syncFailed(error, session: session, scope: scope, refreshed: refreshed,
                                    resolution: resolution)
        }
        syncing = false
        await readIdentity(session)
        guard context?.scope == scope else { return publish() }
        let syncedAt = environment.now()
        lastSyncedAt = syncedAt
        // For the backup reminder and the next launch. If it can't be saved, the sync still counts.
        try? await store.noteSync(at: syncedAt, owner: scope.shown.owner)
        guard context?.scope == scope else { return publish() }
        goalReview = nil
        apply(list, to: scope)
        do {
            let backlog = try await session.command { try $0.syncBacklog() }
            guard context?.scope == scope else { return publish() }
            apply(backlog)
            activity = .idle
        } catch {
            guard context?.scope == scope else { return publish() }
            activity = .failed(.unavailable)
        }
        // A deleted account's token still works until it expires, and finds
        // nothing. Don't leave it open that long.
        if list.isEmpty, await session.closeIfGone(), context?.scope == scope {
            return await syncFailed(SessionError.unauthorized, session: session, scope: scope, refreshed: true)
        }
        if !scope.hasSpace { return await onboard(session, scope: scope, list: list) }
        return publish()
    }

    /// The shown space is gone, or something else changed the scope. Open
    /// what is left. With no space shown, the next one opens at once, as web
    /// settle does. Only once per trigger.
    private func settle(refreshed: Bool) async -> AccountSnapshot {
        let reopened = await reopen(online: true)
        guard !refreshed, phase == .ready, context?.scope.hasSpace == false else { return reopened }
        return await sync(online: true, refreshed: true)
    }

    /// Save the person's choices from `AccountSnapshot.goalReview` and finish
    /// the first load. The writer rebuilds the comparison and refuses the
    /// choices if anything changed since. Throws only when nothing was saved.
    /// The next snapshot then has the current review.
    public func resolveGoals(_ resolution: GoalResolution, from scope: ScopeToken,
                             online: Bool) async throws -> AccountSnapshot {
        guard current(scope) != nil else { throw AccountError.scopeChanged }
        guard online else { throw AccountError.offline }
        guard !syncing else { throw AccountError.busy }
        goalRefusal = nil
        let result = await sync(online: true, refreshed: false, resolution: resolution)
        guard result.phase == .ready else { return result }
        guard result.context?.scope == scope else { throw AccountError.scopeChanged }
        // The choices are saved once the first load settles, even if the
        // connection drops before the push that follows.
        guard result.goalReview != nil else { return result }
        if let goalRefusal { throw goalRefusal }
        switch result.activity {
        case .failed(.goalReview): throw GoalReviewError.changed
        case .failed(.activeWorkout): throw AccountError.activeWorkout
        case .offline: throw AccountError.offline
        default: throw AccountError.unavailable
        }
    }

    /// Runs sync only when something is waiting to go up.
    public func syncIfPending(online: Bool) async -> AccountSnapshot {
        guard phase == .ready, let session = coordinator, let scope = context?.scope else { return publish() }
        guard let backlog = try? await session.command({ try $0.syncBacklog() }), context?.scope == scope else {
            return publish()
        }
        apply(backlog)
        return backlog.pending > 0 ? await sync(online: online) : publish()
    }

    private func apply(_ list: [Membership], to scope: ScopeToken) {
        guard let previous = context, previous.scope == scope else { return }
        let role = list.first { $0.id.utf8.elementsEqual(scope.shown.id.utf8) }?.role
        context = AccountContext(scope: scope, role: role.map(AccountRole.init),
                                 spaces: list.map { AccountSpace($0) },
                                 accountType: previous.accountType, accountTypeKnown: previous.accountTypeKnown)
    }

    private func syncFailed(_ error: Error, session: SessionCoordinator, scope: ScopeToken,
                            refreshed: Bool, resolution: GoalResolution? = nil) async -> AccountSnapshot {
        if let review = error as? GoalConflict {
            goalReview = review
            activity = .failed(.goalReview)
        } else if let refusal = error as? GoalReviewError {
            // Nothing was saved. Compare again without the refused choices.
            goalRefusal = refusal
            return await sync(online: true, refreshed: refreshed)
        } else if let failure = error as? SessionError {
            switch failure {
            case .unauthorized:
                await close(failure, session)
                return publish()
            case .expired:
                // Renew once, then finish the run. If the server still calls
                // the session expired, wait for the next trigger. Training
                // stays open throughout.
                guard !refreshed else {
                    activity = .failed(.unavailable)
                    break
                }
                do { try await session.renew() } catch {
                    guard context?.scope == scope else { return publish() }
                    return await syncFailed(error, session: session, scope: scope, refreshed: true,
                                            resolution: resolution)
                }
                guard context?.scope == scope, !syncing else { return publish() }
                return await sync(online: true, refreshed: true, resolution: resolution)
            case .scopeChanged:
                return await settle(refreshed: refreshed)
            case .offline: activity = .offline
            case .busy: break
            default: activity = .failed(.unavailable)
            }
        } else if let failure = error as? LifecycleError {
            switch failure {
            case .denied: return await settle(refreshed: refreshed)
            case .activeWorkout: activity = .failed(.activeWorkout)
            default: activity = .failed(.unavailable)
            }
        } else if let failure = error as? ReplicationError {
            switch failure {
            case .invalidated: return await settle(refreshed: refreshed)
            case .busy: break
            case .activeWorkoutConflict: activity = .failed(.activeWorkout)
            default: activity = .failed(.unavailable)
            }
        } else {
            activity = .failed(.unavailable)
        }
        if let backlog = try? await session.command({ try $0.syncBacklog() }), context?.scope == scope {
            apply(backlog)
        }
        return publish()
    }

    /// Web settles a first space as client, then personal, then none (spaceLifecycle.ts).
    /// Programs saved before sign-in go to the account's own space instead,
    /// made now if it has none. Nothing moves unless that switch commits, so
    /// a failure or a killed app tries again at the next sync.
    /// The account namespace never keeps training rows of its own.
    private func onboard(_ session: SessionCoordinator, scope: ScopeToken, list: [Membership]) async -> AccountSnapshot {
        // Apple may have just made a second, empty account for someone who has
        // one already. Their choice of account type confirms it. Until then
        // nothing moves in (AccountSnapshot.newAppleAccount).
        if identity?.appleOnly == true, list.isEmpty {
            await readAccountType(session, scope: scope)
            guard context?.scope == scope, context?.accountType != nil else { return publish() }
        }
        do {
            if try await session.command({ try $0.hasLocalPrograms() }) {
                return try await enterPersonalSpace(from: scope)
            }
        } catch {
            if context?.scope == scope {
                activity = AccountError.from(error) as? AccountError == .offline ? .offline : .failed(.unavailable)
            }
            return publish()
        }
        if let pick = list.first(where: { $0.role == .client }) ?? list.first(where: { $0.role == .personal }) {
            return (try? await switchSpace(pick.id, session: session, scope: scope)) ?? publish()
        }
        await readAccountType(session, scope: scope)
        return publish()
    }

    private func readAccountType(_ session: SessionCoordinator, scope: ScopeToken) async {
        guard context?.accountTypeKnown != true, let previous = context else { return }
        if case .accountType(let type)? = try? await session.account(.accountType), context == previous {
            context = AccountContext(scope: scope, role: previous.role, spaces: previous.spaces,
                                     accountType: type, accountTypeKnown: true)
        }
    }

    // MARK: transitions

    /// `load: false` returns a switch as soon as the new space is shown, still
    /// locked. The caller then syncs, so it can offer another switch meanwhile.
    public func request(_ transition: SessionTransition, from scope: ScopeToken, online: Bool,
                        load: Bool = true) async throws -> AccountSnapshot {
        guard let session = current(scope) else { throw AccountError.scopeChanged }
        switch transition {
        case .refresh: return await sync(online: online)
        case .switchSpace(let id):
            guard online else { throw AccountError.offline }
            if scope.shown.id.utf8.elementsEqual(id.utf8) { return publish() }
            return try await leaving(scope) { try await self.switchSpace(id, session: session, scope: scope, load: load) }
        }
    }

    /// Web switchSpace: send what is waiting before the shown space goes.
    /// Whatever can't go up stays, and the switch refuses. If membership
    /// changed meanwhile, show what the account has now, then report it.
    private func leaving(_ scope: ScopeToken, sending: Bool = true,
                         _ change: () async throws -> AccountSnapshot) async throws -> AccountSnapshot {
        if sending {
            let sent = await syncIfPending(online: true)
            guard sent.phase == .ready else { return sent }
            guard current(scope) != nil else { throw AccountError.scopeChanged }
        }
        do { return try await change() }
        catch let error as AccountError where error == .denied || error == .scopeChanged || error == .departureChanged {
            _ = await sync(online: true)
            throw error
        }
    }

    /// S4 switch then a new coordinator for the new generation. Unsent or
    /// refused space edits and an active workout refuse the switch.
    private func switchSpace(_ id: String, session: SessionCoordinator, scope: ScopeToken,
                             load: Bool = true) async throws -> AccountSnapshot {
        if scope.shown.id.utf8.elementsEqual(id.utf8) { return publish() }
        guard !syncing else { throw AccountError.busy }
        syncing = true
        do { _ = try await session.switchTo(id) }
        catch {
            syncing = false
            if error as? SessionError == .unauthorized {
                lock(SessionError.unauthorized)
                return publish()
            }
            throw AccountError.from(error)
        }
        syncing = false
        // The old grant ends here, before any read of the new space.
        let reopened = await reopen(online: true)
        guard load, reopened.phase == .ready else { return reopened }
        return await sync(online: true, refreshed: true)
    }

    /// Leave the trainer shown here, or delete the client's space shown here,
    /// after the person confirmed it. `membership` is the stay they reviewed.
    ///
    /// Throws only when nothing was sent. Otherwise `departure` in the result
    /// says how it went. The request is on disk before it goes out, so a lost
    /// reply is asked for again under the same operation: once at once, then
    /// at every launch, sign-in and sync until the server answers.
    public func depart(_ action: CoachingDeparture, membership: UUID, from scope: ScopeToken,
                       online: Bool) async throws -> AccountSnapshot {
        guard let session = current(scope) else { throw AccountError.scopeChanged }
        guard online else { throw AccountError.offline }
        departure = nil
        // A deleted space takes its unsent edits with it, so only leaving sends them.
        return try await leaving(scope, sending: action == .leave) {
            try await self.depart(action, membership, session)
        }
    }

    private func depart(_ action: CoachingDeparture, _ membership: UUID,
                        _ session: SessionCoordinator) async throws -> AccountSnapshot {
        guard !syncing else { throw AccountError.busy }
        syncing = true
        var failure: Error?
        do { _ = try await session.depart(action.departure, membership: membership) } catch { failure = error }
        syncing = false
        let answer = await session.takeDecision()
        record(answer)
        if let failure, answer == nil, try await store.waitingDeparture() == nil {
            if failure as? SessionError == .unauthorized {
                lock(SessionError.unauthorized)
                return publish()
            }
            throw AccountError.from(failure)
        }
        // The old grant ends here. With no answer yet, this asks again.
        let reopened = await reopen(online: true)
        guard reopened.phase == .ready else { return reopened }
        return await sync(online: true, refreshed: true)
    }

    public func chooseAccountType(_ type: AccountType, from scope: ScopeToken) async throws -> AccountSnapshot {
        guard let session = current(scope), let previous = context else { throw AccountError.scopeChanged }
        let reply: AccountReply
        do { reply = try await session.account(.chooseAccountType(type)) } catch { throw AccountError.from(error) }
        guard context == previous, case .accountType(let stored) = reply else { throw AccountError.scopeChanged }
        context = AccountContext(scope: scope, role: previous.role, spaces: previous.spaces,
                                 accountType: stored, accountTypeKnown: true)
        return publish()
    }

    /// The account's own space, made at most once by the server.
    /// `load` as in `request`.
    public func openPersonalSpace(from scope: ScopeToken, online: Bool, load: Bool = true) async throws -> AccountSnapshot {
        guard current(scope) != nil else { throw AccountError.scopeChanged }
        guard online else { throw AccountError.offline }
        guard scope.hasSpace else { return try await enterPersonalSpace(from: scope, load: load) }
        return try await leaving(scope) { try await self.enterPersonalSpace(from: scope, load: load) }
    }

    private func enterPersonalSpace(from scope: ScopeToken, load: Bool = true) async throws -> AccountSnapshot {
        guard let session = current(scope), let previous = context else { throw AccountError.scopeChanged }
        if let personal = previous.spaces.first(where: { $0.role == .personal }) {
            return try await switchSpace(personal.id, session: session, scope: scope, load: load)
        }
        let reply: AccountReply
        do { reply = try await session.account(.createPersonalSpace) } catch { throw AccountError.from(error) }
        guard context == previous, case .space(let made) = reply, made.role == .personal else {
            throw AccountError.scopeChanged
        }
        return try await switchSpace(made.id, session: session, scope: scope, load: load)
    }

    /// Pushes first when online. Unsent or refused edits and an active
    /// workout refuse unless the caller confirmed discarding them.
    public func signOut(discardUnsent: Bool, online: Bool) async throws -> AccountSnapshot {
        guard phase == .ready, coordinator != nil else { throw AccountError.locked }
        if online && !discardUnsent {
            _ = await sync(online: true)
            if activity == .idle { await sendWaitingSuggestions() }
        }
        guard phase == .ready, let session = coordinator, !syncing else { throw AccountError.busy }
        syncing = true
        defer { syncing = false }
        do {
            try await session.signOut(discardUnsent: discardUnsent)
        } catch {
            let status = try? await session.status()
            if status == .pendingSignOut {
                invalidate()
                phase = .signingOut
                return publish()
            }
            if status == .signedOut {
                await signedOut()
                return publish()
            }
            throw AccountError.from(error)
        }
        await signedOut()
        return publish()
    }

    // MARK: deleting the account

    /// Read just before asking the person to confirm. Needs a connection.
    public func reviewDeletion(from scope: ScopeToken, online: Bool) async throws -> AccountDeletionReview {
        guard let session = current(scope) else { throw AccountError.scopeChanged }
        guard online else { throw AccountError.offline }
        guard !syncing else { throw AccountError.busy }
        syncing = true
        defer { syncing = false }
        do {
            let review = try await session.deletionReview()
            await readIdentity(session)
            guard current(scope) != nil else { throw AccountError.scopeChanged }
            return AccountDeletionReview(
                account: scope.account, clients: review.spaces.filter { $0.role == .trainer }.map { AccountSpace($0) },
                losses: AccountLosses(changes: review.changes, activeWorkout: review.activeWorkout))
        } catch { throw AccountError.from(error) }
    }

    /// Call only after the person confirmed `reviewDeletion`. Returns signed
    /// out with `accountDeleted`, or `deleting` when the answer didn't
    /// arrive: training stays closed and every online trigger asks again.
    /// Throws when nothing was deleted and the account is still open.
    public func deleteAccount(from scope: ScopeToken, online: Bool) async throws -> AccountSnapshot {
        guard let session = current(scope) else { throw AccountError.scopeChanged }
        guard online else { throw AccountError.offline }
        guard !syncing else { throw AccountError.busy }
        syncing = true
        do { try await session.deleteAccount() }
        catch {
            syncing = false
            if await session.deletionPending() { return await reopen(online: true) }
            if error as? LifecycleError == .denied {
                _ = await reopen(online: true)
                throw AccountError.deletionRefused
            }
            if (try? await session.status()) != .ready { _ = await reopen(online: true) }
            throw AccountError.from(error)
        }
        syncing = false
        await signedOut(deleted: true)
        return publish()
    }

    // MARK: removal without a session

    private func removable() async throws -> SessionCoordinator {
        switch phase {
        case .locked(.signInAgain), .locked(.storage), .locked(.deleted), .signingOut, .deleting: break
        default: throw AccountError.locked
        }
        do { return try await claim() } catch { throw AccountError.from(error) }
    }

    /// Counts only. Nothing from the closed account is shown.
    public func accountLosses() async throws -> AccountLosses {
        let session = try await removable()
        do {
            let losses = try await session.losses()
            return AccountLosses(changes: losses.changes, activeWorkout: losses.activeWorkout)
        } catch { throw AccountError.from(error) }
    }

    /// Call only after the person confirmed `accountLosses`. Works offline.
    /// If cleanup fails, the account stays closed as a sign-out that
    /// finishes on relaunch, on the next online trigger, or by asking again.
    public func removeAccountData(online: Bool) async throws -> AccountSnapshot {
        let session = try await removable()
        attempt = nil
        do { try await session.abandon(online: online) } catch {
            guard case .pendingSignOut? = try? await session.status() else { throw AccountError.from(error) }
            invalidate()
            phase = .signingOut
            throw AccountError.removalUnfinished
        }
        await signedOut()
        return publish()
    }

    // MARK: feature seam

    /// Reads and edits for the shown space under the exact grant. A reply
    /// that completes after the grant changed is withheld from the caller.
    public func perform<T: Sendable>(in scope: ScopeToken,
                                     _ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T {
        guard let session = current(scope) else { throw AccountError.scopeChanged }
        let result: T
        do { result = try await session.command(body) } catch { throw AccountError.from(error) }
        guard current(scope) != nil else { throw AccountError.scopeChanged }
        return result
    }

    /// One backup file with every space this account can see, read from the
    /// server, with this phone's unsent changes on top (web makeBackup).
    /// Without the server, only what this phone has: check `source`.
    /// Cancel the task to stop. Nothing is written anywhere.
    public func backup(in scope: ScopeToken, online: Bool, at: Int64,
                       progress: @escaping @Sendable (AccountBackup.Progress) -> Void = { _ in }) async throws -> AccountBackup {
        guard let session = current(scope), let opened = context else { throw AccountError.scopeChanged }
        // Refuses a loading space or a workout in progress before any request.
        let unsent = try await perform(in: scope) { try $0.unsentRecords() }
        let shown = opened.shownSpace
        var reason = AccountBackup.Reason.offline
        if online {
            do {
                let reader = BackupPages(shown: scope.shown.id, spaces: { try await session.backupSpaces() },
                                         page: { try await session.backupPage($0) },
                                         unsent: { try await session.command { try $0.unsentRecords() } },
                                         phone: {
                                             guard let info = shown?.backupInfo else { throw SessionError.scopeChanged }
                                             let file = try RecordValue(json: await session.command { try $0.phoneBackup(as: info, at: at) })
                                             return .init(info: info, records: file["spaces"].elements?.first?["records"] ?? [:])
                                         },
                                         progress: progress)
                let made = try await reader.read(unsent, at: at)
                guard current(scope) != nil else { throw AccountError.scopeChanged }
                return made
            } catch {
                try Task.checkCancellation()
                // Switching or signing out closes the session this was reading with.
                guard current(scope) != nil else { throw AccountError.scopeChanged }
                let failure = AccountError.from(error)
                if failure as? AccountError == .signInAgain {
                    // A switch or sync in progress settles the account itself.
                    if syncing { throw AccountError.scopeChanged }
                    lock(SessionError.unauthorized)
                }
                switch failure as? AccountError {
                case .offline?: break
                case .unavailable?, .expired?, .refused?, .denied?: reason = .unavailable
                default: throw failure
                }
            }
        }
        let data = try await perform(in: scope) { try $0.phoneBackup(as: shown?.backupInfo, at: at) }
        return try AccountBackup(data, at: at, source: .phone(reason, space: shown?.title))
    }

    /// Feature calls (coaching, #122) under the exact grant. See ScopedRequest.
    public func scoped(_ request: ScopedRequest, in scope: ScopeToken) async throws -> Data {
        guard let session = current(scope) else { throw AccountError.scopeChanged }
        let reply: Data
        do {
            // An expired token was refused before the request ran. The second
            // try renews it first.
            do { reply = try await session.scoped(request) }
            catch SessionError.expired { reply = try await session.scoped(request) }
        } catch {
            if error as? SessionError == .unauthorized, context?.scope == scope { lock(SessionError.unauthorized) }
            throw AccountError.from(error)
        }
        guard current(scope) != nil else { throw AccountError.scopeChanged }
        return reply
    }

    /// The open grant as coaching sees it (SessionCoachingAuthority). It ends
    /// with this scope and never becomes valid again. An account type that
    /// couldn't be read is unknown, which is not the same as not chosen.
    func coachingGrant() async throws -> (grant: CoachingGrant, scope: ScopeToken) {
        guard phase == .ready, let session = coordinator, let opened = context, opened.scope.hasSpace
        else { throw CoachingError.locked }
        let scope = opened.scope
        var type = opened.accountType, known = opened.accountTypeKnown
        if !known, let chosenType, chosenType.account == scope.account {
            type = chosenType.type
            known = true
        }
        if !known {
            do {
                if case .accountType(let stored) = try await session.account(.accountType) {
                    type = stored
                    known = true
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if error as? SessionError == .unauthorized, context?.scope == scope { lock(SessionError.unauthorized) }
            }
        }
        guard phase == .ready, let context, context.scope == scope else { throw CoachingError.stale }
        if let type { chosenType = (scope.account, type) }
        let shown = context.shownSpace.map(\.coaching)
        let spaces = context.spaces.isEmpty ? [shown].compactMap { $0 } : context.spaces.map(\.coaching)
        let grant = CoachingGrant(account: scope.account, accountType: type, accountTypeKnown: known, space: shown,
                                  shown: scope.shown.id, generation: scope.shown.generation, memberships: spaces,
                                  listed: !context.spaces.isEmpty,
                                  token: life.token, valid: { [life] in life.valid })
        return (grant, scope)
    }
}
