import CryptoKit
import Foundation
import os
import WorkoutStore

private struct StoredSession: Codable {
    let id: UUID
    let credentials: SessionCredentials
}

package struct GoogleChallenge: Sendable {
    package let state: UUID
    package let challenge: String
}

/// One coordinator per store. Reopen after a scope transition. A new claim
/// invalidates the previous coordinator even on another SQLite connection.
package actor SessionCoordinator {
    package enum Phase: Sendable { case signedOut, locked, ready, pendingSignOut }
    private enum Attempt {
        case email(String)
        case google(String)
        case apple(String)
        case exchanging
    }

    private let store: WorkoutStore
    private let lease: AccountLease
    private let remote: any SessionTransport
    private let vault: any SessionVault
    private let now: @Sendable () -> Int64
    private let captchaRequired: Bool
    private var usedChallenges = Set<SHA256.Digest>()
    private var attempt: (id: UUID, kind: Attempt)?
    private var installing: SessionPermit?
    private var busy = false
    private var phase: Phase
    private var active: AuthorizedTransport?
    private var renewal: Task<Void, Error>?
    /// Renewed credentials the vault has not accepted yet. The server has
    /// retired the ones still stored, so only these can continue the session.
    private var unsaved: SessionCredentials?
    /// The last answer to a departure, whoever asked: a person, a relaunch or a sign-in.
    private let decision = OSAllocatedUnfairLock<(departure: PendingDeparture, accepted: Bool)?>(initialState: nil)
    /// A sign-in that first had to finish a departure. The scope changed, so
    /// only another coordinator can complete it. See `continueSignIn`.
    private var interrupted: SessionCredentials?
    /// Access tokens renewed for the open grant.
    package private(set) var renewals = 0
    /// The role read when the open grant was validated. Nil without a space.
    package private(set) var role: SpaceRole?
    /// How the person behind the open grant signs in.
    package private(set) var identity: SignInIdentity?
    /// The list that validated the open grant. Empty when `openSaved` opened
    /// it, or for a first sign-in, until a sync reads one.
    package private(set) var memberships: [Membership] = []
    /// The shown space as last saved, when `openSaved` opened this grant.
    package private(set) var remembered: Membership?

    package init(store: WorkoutStore, remote: any SessionTransport, vault: any SessionVault,
                 captchaRequired: Bool, now: @escaping @Sendable () -> Int64) async throws {
        self.store = store
        self.remote = remote
        self.vault = vault
        self.now = now
        self.captchaRequired = captchaRequired
        let (lease, saved) = try await store.claimAccount()
        self.lease = lease
        switch saved?.phase {
        case nil: phase = .signedOut
        case .active, .denied: phase = .locked
        case .signOut, .clearing: phase = .pendingSignOut
        }
    }

    package func status() async throws -> Phase {
        _ = try await store.checkAccount(lease)
        if let active, !active.permit.valid() { return .locked }
        return phase
    }

    private func begin() throws {
        try Task.checkCancellation()
        guard !busy else { throw SessionError.busy }
        guard phase != .pendingSignOut else { throw SessionError.pendingSignOut }
        guard phase != .ready else { throw SessionError.busy }
        busy = true
    }

    private func takeCaptcha(_ value: String?) throws -> String? {
        guard captchaRequired else { return nil }
        guard let token = value?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty,
              usedChallenges.insert(SHA256.hash(data: Data(token.utf8))).inserted
        else { throw SessionError.captchaRequired }
        return token
    }

    private static func checked(_ address: String) throws -> String {
        let email = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
        else { throw SessionError.invalidEmail }
        return email
    }

    package func sendCode(to address: String, captcha: String? = nil) async throws -> UUID {
        try begin()
        defer { busy = false }
        let email = try Self.checked(address)
        let id = UUID()
        attempt = (id, .exchanging)
        _ = try await store.checkAccount(lease)
        try check(id)
        let token = try takeCaptcha(captcha)
        do { try await remote.sendCode(email: email, captcha: token) }
        catch { throw sanitized(error) }
        _ = try await store.checkAccount(lease)
        try check(id)
        attempt = (id, .email(email))
        return id
    }

    package func verify(_ id: UUID, code: String, captcha: String? = nil) async throws {
        guard attempt?.id == id, case .email(let email) = attempt?.kind else { throw SessionError.staleAttempt }
        try begin()
        defer { busy = false }
        let digits = code.filter { !$0.isWhitespace }
        guard (6...10).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) })
        else { throw SessionError.invalidCode }
        _ = try await store.checkAccount(lease)
        try check(id)
        let token = try takeCaptcha(captcha)
        let credentials: SessionCredentials
        do { credentials = try await remote.verify(email: email, code: digits, captcha: token) }
        catch { throw sanitized(error) }
        try check(id)
        attempt = (id, .exchanging)
        defer { attempt = nil }
        try await install(credentials, id: UUID(), attemptID: id)
    }

    /// Nothing waits between two tries, so the password is never kept here.
    package func signIn(email address: String, password: String, captcha: String? = nil) async throws {
        try begin()
        defer { busy = false }
        let email = try Self.checked(address)
        guard !password.isEmpty else { throw SessionError.invalidPassword }
        let id = UUID()
        attempt = (id, .exchanging)
        defer { attempt = nil }
        _ = try await store.checkAccount(lease)
        try check(id)
        let token = try takeCaptcha(captcha)
        let credentials: SessionCredentials
        do { credentials = try await remote.signIn(email: email, password: password, captcha: token) }
        catch { throw sanitized(error) }
        try check(id)
        try await install(credentials, id: UUID(), attemptID: id)
    }

    package func beginGoogle() async throws -> GoogleChallenge {
        try begin()
        defer { busy = false }
        _ = try await store.checkAccount(lease)
        let id = UUID()
        let verifier = UUID().uuidString + UUID().uuidString
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        attempt = (id, .google(verifier))
        return GoogleChallenge(state: id, challenge: challenge)
    }

    package func cancel(_ id: UUID) {
        if attempt?.id == id {
            installing?.cancelLogin()
            attempt = nil
        }
    }

    package func finishGoogle(state id: UUID, code: String?) async throws {
        guard attempt?.id == id, case .google(let verifier) = attempt?.kind else { throw SessionError.staleAttempt }
        // Consume before the first suspension, including cancellation and
        // provider failure. A repeated callback never reaches the adapter.
        attempt = (id, .exchanging)
        defer { attempt = nil }
        try begin()
        defer { busy = false }
        guard let code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CancellationError() }
        _ = try await store.checkAccount(lease)
        try check(id)
        let credentials: SessionCredentials
        do { credentials = try await remote.exchangeGoogle(code: code, verifier: verifier) }
        catch { throw sanitized(error) }
        try check(id)
        try await install(credentials, id: UUID(), attemptID: id)
    }

    package func beginApple() async throws -> AppleChallenge {
        try begin()
        defer { busy = false }
        _ = try await store.checkAccount(lease)
        let id = UUID()
        let nonce = UUID().uuidString + UUID().uuidString
        attempt = (id, .apple(nonce))
        return AppleChallenge(state: id, nonce: AppleChallenge.hash(nonce))
    }

    /// Nil token: Apple's sheet closed without one. Either way the attempt is
    /// used up before the first suspension, as for Google.
    package func finishApple(state id: UUID, token: String?) async throws {
        guard attempt?.id == id, case .apple(let nonce) = attempt?.kind else { throw SessionError.staleAttempt }
        attempt = (id, .exchanging)
        defer { attempt = nil }
        try begin()
        defer { busy = false }
        guard let token, !token.isEmpty else { throw CancellationError() }
        _ = try await store.checkAccount(lease)
        try check(id)
        let credentials: SessionCredentials
        do { credentials = try await remote.exchangeApple(token: token, nonce: nonce) }
        catch { throw sanitized(error) }
        try check(id)
        try await install(credentials, id: UUID(), attemptID: id)
    }

    /// Part of deleting the account. A refusal never ends the session: the
    /// deletion that follows still needs it.
    package func revokeApple(code: String) async throws -> Bool {
        let session = try await authorized()
        do { return try await remote.revokeApple(code: code, access: session.access) }
        catch { throw sanitized(error) }
    }

    /// The person removed this app's access in their Apple settings. Close the
    /// account here first, then end its session on the server if possible.
    /// Unsent edits stay for the same owner, as after any refused session.
    package func appleAccessRemoved() async throws {
        await settle()
        let session = try opened()
        let previous = try await store.checkAccount(lease).flatMap { saved in
            try? (unsaved ?? credentials(for: saved), saved.id)
        }
        try await deny(session.binding)
        if let previous { try? await remote.signOut(previous.0, instance: previous.1) }
    }

    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        guard attempt?.id == id else { throw SessionError.staleAttempt }
    }

    private func credentials(for saved: AccountSession) throws -> SessionCredentials {
        let stored: StoredSession
        do {
            guard let data = try vault.load() else { throw SessionError.storage }
            stored = try JSONDecoder().decode(StoredSession.self, from: data)
        } catch { throw SessionError.storage }
        guard saved.id == stored.id, .account(stored.credentials.account) == saved.space.owner,
              !stored.credentials.refresh.isEmpty, !stored.credentials.access.isEmpty
        else { throw SessionError.storage }
        return stored.credentials
    }

    /// Show the account's last space from this device, without a request, as
    /// web does. False leaves the account closed: see openSavedAccount. The
    /// stored session must be readable and belong to the shown owner. The
    /// access token counts as expired, so the first request renews the
    /// session, and every sync reads membership before it sends a record.
    package func openSaved() async throws -> Bool {
        guard !busy else { throw SessionError.busy }
        guard phase == .locked, let saved = try await store.checkAccount(lease), saved.phase == .active
        else { return false }
        let session = try credentials(for: saved)
        busy = true
        defer { busy = false }
        let permit = SessionPermit(reopened: now)
        guard let opened = try await store.openSavedAccount(lease, instance: saved.id, valid: permit.valid)
        else { return false }
        let space = Membership(opened.binding.space.id, opened.membership)
        active = AuthorizedTransport(remote: remote, binding: opened.binding, access: "", permit: permit)
        role = space.role
        memberships = []
        remembered = space
        identity = session.identity
        phase = .ready
        return true
    }

    /// Ask the server first. Used when nothing can open from this device
    /// (`openSaved`), so rows and marks stay in place and closed offline.
    package func resume(online: Bool) async throws {
        guard !busy else { throw SessionError.busy }
        if phase == .pendingSignOut {
            if !online {
                guard try await store.checkAccount(lease)?.phase == .clearing else { throw SessionError.pendingSignOut }
            }
            return try await retrySignOut()
        }
        if let active, active.permit.valid() {
            _ = try await store.checkAccount(lease)
            if online, !active.permit.fresh() { try await renew() }
            return
        }
        busy = true
        defer { busy = false }
        attempt = nil
        if let active {
            self.active = nil
            phase = .locked
            try await store.suspendAccount(lease, active.binding)
        }
        guard let saved = try await store.checkAccount(lease) else { return }
        // A confirmed deletion whose reply was lost. The account can't sign
        // in any more, so ask about it before trying its session.
        if online, await deletionPending(), await accountGone() {
            try await store.confirmDeletion(lease)
            return try await finishDeletion()
        }
        guard saved.phase == .active else { throw SessionError.locked }
        // An unreadable session needs a sign-in, not a connection.
        let previous = try credentials(for: saved)
        guard online else { throw SessionError.offline }
        try Task.checkCancellation()
        let fresh: SessionCredentials
        do { fresh = try await remote.resume(previous).keeping(previous) }
        catch {
            if error as? SessionError == .unauthorized { try await deny(nil) }
            throw sanitized(error)
        }
        guard saved.space.owner == .account(fresh.account) else {
            try await deny(nil)
            throw SessionError.unauthorized
        }
        try await install(fresh, id: saved.id)
    }

    private func install(_ credentials: SessionCredentials, id: UUID, attemptID: UUID? = nil) async throws {
        try Task.checkCancellation()
        guard !credentials.account.isEmpty, !credentials.access.isEmpty, !credentials.refresh.isEmpty else {
            throw SessionError.unauthorized
        }
        let permit = SessionPermit(credentials.expiresAt, now)
        guard permit.fresh() else { throw SessionError.expired }
        let data = try JSONEncoder().encode(StoredSession(id: id, credentials: credentials))
        installing = permit
        defer { installing = nil }
        let save: @Sendable () throws -> Void = { [vault] in
            do { try vault.save(data) } catch { throw SessionError.storage }
        }
        let remove: @Sendable () throws -> Void = { [vault] in
            do { try vault.remove() } catch { throw SessionError.storage }
        }
        let account = try await store.prepareAccount(
            lease, account: credentials.account, instance: id, resuming: attemptID == nil,
            valid: permit.valid, rotate: save, remove: remove
        )
        let binding = account.binding
        phase = account.initial ? .signedOut : .locked
        let candidate = AuthorizedTransport(remote: remote, binding: binding, access: credentials.access, permit: permit)
        var validated: [Membership] = []
        do {
            if let attemptID { try check(attemptID) }
            if account.initial {
                try await lifecycle(candidate).validateInitialMembership(lease)
            } else {
                validated = try await lifecycle(candidate).validateMembership()
            }
            if let attemptID { try check(attemptID) }
            try Task.checkCancellation()
            guard permit.fresh() else { throw SessionError.expired }
            try await store.confirmMembership(lease, account, save: save, promote: permit.promote, remove: remove)
        } catch SessionError.deleted {
            // This sign-in finished a deletion confirmed earlier.
            permit.revoke()
            try await finishDeletion()
            throw SessionError.scopeChanged
        } catch {
            permit.revoke()
            if attemptID == nil, error as? SessionError == .unauthorized {
                try await deny(binding)
            } else {
                try? await store.suspendAccount(lease, binding)
            }
            if let attemptID, attempt?.id != attemptID { throw SessionError.staleAttempt }
            if attemptID != nil, let answer = decision.withLock({ $0 }), answer.departure.action != .deleteAccount {
                interrupted = credentials
            }
            throw error
        }
        unsaved = nil
        active = candidate
        identity = credentials.identity
        role = SyncLifecycle.role(in: binding.space, validated)
        memberships = validated
        remembered = nil
        phase = .ready
    }

    /// Pin an external auth-change notification to one grant. A callback
    /// registered by an older login cannot revoke a new session.
    package func authorizationLossHandler() throws -> @Sendable () async throws -> Void {
        let session = try opened()
        return { [permit = session.permit, binding = session.binding] in
            permit.revoke()
            try await self.deny(binding)
        }
    }

    private func deny(_ binding: SyncBinding?) async throws {
        guard phase != .pendingSignOut, phase != .signedOut,
              active == nil || active?.binding === binding else { throw ReplicationError.invalidated }
        active?.permit.revoke()
        active = nil
        unsaved = nil
        phase = .locked
        try await store.denyAccount(lease, binding: binding) { [vault] in
            do { try vault.remove() } catch { throw SessionError.storage }
        }
    }

    /// The open grant, for local work. Its access token may have expired.
    private func opened() throws -> AuthorizedTransport {
        guard !busy, let active, phase == .ready else { throw SessionError.locked }
        guard active.permit.valid() else { throw SessionError.expired }
        return active
    }

    /// The open grant, for a request. Renews an expired access token first.
    private func authorized() async throws -> AuthorizedTransport {
        if renewal != nil {
            try await renew()
        } else if let current = try? opened(), !current.permit.fresh() {
            try await renew()
        }
        let session = try opened()
        guard session.permit.fresh() else { throw SessionError.expired }
        return session
    }

    /// Replace the access token without closing the grant, so a workout on
    /// screen keeps its scope. Failure leaves local access as it was, unless
    /// the server refuses the session. Every sync still checks membership
    /// before it moves a record. One renewal at a time: refresh tokens are
    /// single use, so cancelling a caller must not abandon one half way.
    package func renew() async throws {
        if let renewal { return try await renewal.value }
        let current = try opened()
        // The task clears itself, so whoever resumes first sees it finished.
        let task = Task {
            defer { renewal = nil }
            try await rotate(current)
        }
        renewal = task
        try await task.value
    }

    /// Wait until no renewal is running. Whoever reads the stored session
    /// next, a sign-out or another coordinator, then finds the current token.
    package func settle() async {
        while let renewal { _ = try? await renewal.value }
    }

    private func rotate(_ current: AuthorizedTransport) async throws {
        guard let saved = try await store.checkAccount(lease), saved.phase == .active else { throw SessionError.locked }
        let stored: Data?
        do { stored = try vault.load() } catch { throw SessionError.storage }
        let previous = try unsaved ?? credentials(for: saved)
        let fresh: SessionCredentials
        if let unsaved, now() < unsaved.expiresAt {
            fresh = unsaved
        } else {
            do { fresh = try await remote.resume(previous).keeping(previous) }
            catch {
                if error as? SessionError == .unauthorized { try await deny(current.binding) }
                throw sanitized(error)
            }
        }
        guard saved.space.owner == .account(fresh.account) else {
            try await deny(current.binding)
            throw SessionError.unauthorized
        }
        guard !fresh.access.isEmpty, !fresh.refresh.isEmpty else { throw SessionError.unavailable }
        let data = try JSONEncoder().encode(StoredSession(id: saved.id, credentials: fresh))
        if active?.binding === current.binding { unsaved = fresh }
        try await store.rotateAccount(lease, current.binding, instance: saved.id) { [vault] in
            let unchanged: Bool
            do { unchanged = try vault.load() == stored } catch { throw SessionError.storage }
            guard unchanged else { throw ReplicationError.invalidated }
            do { try vault.save(data) } catch { throw SessionError.storage }
        }
        unsaved = nil
        guard phase == .ready, active?.binding === current.binding else { throw SessionError.locked }
        let issue = try current.permit.renew(until: fresh.expiresAt)
        active = AuthorizedTransport(remote: remote, binding: current.binding, access: fresh.access,
                                     permit: current.permit, issue: issue)
        identity = fresh.identity
        renewals += 1
    }

    private func lifecycle(_ active: AuthorizedTransport) -> SyncLifecycle {
        SyncLifecycle(store: store, binding: active.binding, transport: active, decided: { [decision] departure, accepted in
            decision.withLock { $0 = (departure, accepted) }
        })
    }

    /// The answer to a departure since this was last asked.
    package func takeDecision() -> (departure: PendingDeparture, accepted: Bool)? {
        decision.withLock { value in
            defer { value = nil }
            return value
        }
    }

    /// Hands over a sign-in that stopped once its departure was answered.
    package func takeInterrupted() -> SessionCredentials? {
        defer { interrupted = nil }
        return interrupted
    }

    /// Finish that sign-in on a fresh coordinator. The code or callback was
    /// used up, but the session it bought is still good.
    package func continueSignIn(_ credentials: SessionCredentials) async throws {
        try begin()
        defer { busy = false }
        let id = UUID()
        attempt = (id, .exchanging)
        defer { attempt = nil }
        try await install(credentials, id: UUID(), attemptID: id)
    }

    package func command<T: Sendable>(_ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T {
        try await store.sessionCommand(opened().binding, body)
    }

    package func sync(stamp: @escaping @Sendable () -> TrainingWrite) async throws {
        _ = try await syncReporting(stamp: stamp)
    }

    package func syncReporting(resolution: GoalResolution? = nil,
                               stamp: @escaping @Sendable () -> TrainingWrite) async throws -> [Membership] {
        let session = try await authorized()
        do { return try await lifecycle(session).syncReporting(resolution: resolution, stamp: stamp) }
        catch {
            if error as? SessionError == .unauthorized { try await deny(session.binding) }
            throw error
        }
    }

    /// Onboarding requests use the same pinned identity as sync. The permit
    /// is checked before dispatch and again on the reply, so a reply that
    /// outlives its session cannot be reported as current.
    package func account(_ request: AccountRequest) async throws -> AccountReply {
        let session = try await authorized()
        let reply: AccountReply
        do { reply = try await remote.account(request, for: session.binding, access: session.access) }
        catch {
            let failure = session.failure(error)
            if failure as? SessionError == .unauthorized { try? await deny(session.binding) }
            throw failure
        }
        guard session.permit.valid(), active?.binding === session.binding else { throw SessionError.scopeChanged }
        return reply
    }

    /// See SessionTransport.scoped. The reply belongs to this exact grant.
    package func scoped(_ request: ScopedRequest) async throws -> Data {
        let session = try await authorized()
        let reply: Data
        do { reply = try await remote.scoped(request, for: session.binding, access: session.access) }
        catch {
            let failure = session.failure(error)
            if failure as? SessionError == .unauthorized { try? await deny(session.binding) }
            throw failure
        }
        guard session.permit.valid(), active?.binding === session.binding else { throw SessionError.scopeChanged }
        return reply
    }

    /// The spaces to read for a backup. Read only: a removal from the shown
    /// space goes through the next sync, which closes it (S4).
    func backupSpaces() async throws -> [Membership] {
        try await reading { session in
            let receive = try await session.prepare().start(.membership)
            return try await SyncLifecycle.membershipReply(receive)
        }
    }

    func backupPage(_ page: BackupPage) async throws -> Data {
        try await reading { [remote] in try await remote.backupPage(page, for: $0.binding, access: $0.access) }
    }

    /// Reading twice changes nothing, so a request the server called expired
    /// is sent once more with a renewed token.
    private func reading<T: Sendable>(_ request: (AuthorizedTransport) async throws -> T) async throws -> T {
        for retried in [false, true] {
            let session = try await authorized()
            do {
                let reply = try await request(session)
                guard session.permit.valid(), active?.binding === session.binding else { throw SessionError.scopeChanged }
                return reply
            } catch {
                let failure = session.failure(error)
                if failure as? SessionError == .expired, !retried { continue }
                if failure as? SessionError == .unauthorized { try? await deny(session.binding) }
                throw failure
            }
        }
        throw SessionError.expired
    }

    /// The changed scope must open a fresh coordinator and validate again.
    package func switchTo(_ id: String) async throws -> ShownSpace {
        let session = try await authorized()
        do { return try await lifecycle(session).switchTo(id) }
        catch {
            if error as? SessionError == .unauthorized { try await deny(session.binding) }
            throw error
        }
    }

    /// A confirmed leave or delete of the shown space. The changed scope must
    /// open a fresh coordinator, as after a switch.
    package func depart(_ action: Departure, membership: UUID) async throws -> ShownSpace {
        let session = try await authorized()
        do { return try await lifecycle(session).depart(action, membership: membership) }
        catch {
            if error as? SessionError == .unauthorized { try await deny(session.binding) }
            throw error
        }
    }

    /// The current membership list and what is only on this phone, for the
    /// account deletion screen. Also proves there is a connection.
    package func deletionReview() async throws -> (spaces: [Membership], changes: Int, activeWorkout: Bool) {
        let session = try await authorized()
        let spaces: [Membership]
        do { spaces = try await lifecycle(session).readMemberships() }
        catch {
            if error as? SessionError == .unauthorized { try await deny(session.binding) }
            throw error
        }
        let losses = try await store.accountLosses(lease)
        return (spaces, losses.changes, losses.activeWorkout)
    }

    /// Whether the owner confirmed deletion and the phone hasn't finished it.
    package func deletionPending() async -> Bool {
        (try? await store.deletionPending(lease)) ?? false
    }

    /// True only when the server says so. Not knowing is not a deletion.
    package func accountGone() async -> Bool {
        guard case .account(let account)? = try? await store.checkAccount(lease)?.space.owner else { return false }
        return (try? await remote.accountDeleted(account)) ?? false
    }

    /// End an open session whose account another device deleted.
    package func closeIfGone() async -> Bool {
        guard await accountGone(), let active else { return false }
        try? await deny(active.binding)
        return true
    }

    /// Delete the account and everything of it on this phone. The decision
    /// is durable, and training closed, before the request leaves. A failure
    /// after that leaves it recorded (deletionPending) for resume to finish.
    /// A definite refusal reopens the account and throws LifecycleError.denied.
    package func deleteAccount() async throws {
        let session = try await authorized()
        await settle()
        guard !busy, phase == .ready, active?.binding === session.binding else { throw SessionError.locked }
        busy = true
        defer { busy = false }
        do { _ = try await lifecycle(session).depart(.deleteAccount) }
        catch SessionError.deleted { try await finishDeletion() }
        catch {
            if error as? SessionError == .unauthorized { try await deny(session.binding) }
            throw error
        }
    }

    private func finishDeletion() async throws {
        active?.permit.revoke()
        active = nil
        phase = .pendingSignOut
        guard let saved = try await store.checkAccount(lease), saved.phase == .clearing else { throw SessionError.locked }
        try await finishSignOut(saved)
    }

    package func signOut(discardUnsent: Bool = false) async throws {
        // Sign out with the tokens a running renewal leaves behind.
        await settle()
        guard !busy, let current = active else { throw SessionError.locked }
        busy = true
        defer { busy = false }
        let saved = try await store.beginSignOut(lease, discardUnsent: discardUnsent)
        current.permit.revoke()
        active = nil
        phase = .pendingSignOut
        try await finishSignOut(saved)
    }

    package func retrySignOut() async throws {
        guard !busy, phase == .pendingSignOut else { throw SessionError.locked }
        busy = true
        defer { busy = false }
        guard let saved = try await store.checkAccount(lease), saved.phase == .signOut || saved.phase == .clearing
        else { throw SessionError.locked }
        try await finishSignOut(saved)
    }

    package func losses() async throws -> (changes: Int, activeWorkout: Bool) {
        try await store.accountLosses(lease)
    }

    /// Explicitly confirmed: remove the account from this device without its
    /// session, for an owner who can no longer sign in. The decision is
    /// durable before any request. The server step is best effort, because
    /// the credentials may be gone and the account may not exist.
    package func abandon(online: Bool) async throws {
        await settle()
        guard try await status() != .ready else { throw SessionError.locked }
        guard !busy else { throw SessionError.busy }
        busy = true
        defer { busy = false }
        attempt = nil
        guard let saved = try await store.checkAccount(lease) else { throw SessionError.locked }
        let previous = saved.phase == .clearing ? nil : unsaved ?? (try? credentials(for: saved))
        let clearing = try await store.abandonAccount(lease)
        active?.permit.revoke()
        active = nil
        phase = .pendingSignOut
        if online, let previous { try? await remote.signOut(previous, instance: saved.id) }
        try await finishSignOut(clearing)
    }

    private func finishSignOut(_ saved: AccountSession) async throws {
        if saved.phase == .signOut {
            let previous = try unsaved ?? credentials(for: saved)
            try Task.checkCancellation()
            do { try await remote.signOut(previous, instance: saved.id) }
            catch { throw sanitized(error) }
        }
        try await store.completeSignOut(lease, instance: saved.id) { [vault] in
            do { try vault.remove() } catch { throw SessionError.storage }
        }
        unsaved = nil
        phase = .signedOut
    }
}
