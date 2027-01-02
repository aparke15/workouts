import Foundation
import WorkoutStore
import os

/// The synthetic adapter owns provider-specific validation. Never forward a
/// provider's error text, a callback URL or credentials to the UI or logs.
package enum SessionError: Error, Equatable {
    case invalidEmail, invalidCode, invalidPassword, captchaRequired, staleAttempt, busy
    case offline, unauthorized, expired, unavailable, storage, locked, pendingSignOut, scopeChanged
    /// A rate limit or provider refusal the person can retry later.
    case refused
    /// The owner blocked the account. Only signing in reports it: a renewal or
    /// sign-out refused for a block is unauthorized, like any ended session.
    case blocked
    /// The server knows this session but does not allow the request, for
    /// example a client pushing a new program. The session stays valid.
    case denied
    /// The server deleted the account. Only local cleanup is left.
    case deleted
}

package struct SessionCredentials: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    package let account: String
    package let access, refresh: String
    package let expiresAt: Int64
    /// Nil when the reply said nothing about it, or for a session saved by an older build.
    package let identity: SignInIdentity?

    package init(account: String, access: String, refresh: String, expiresAt: Int64, identity: SignInIdentity? = nil) {
        self.account = account
        self.access = access
        self.refresh = refresh
        self.expiresAt = expiresAt
        self.identity = identity
    }

    /// A renewal may leave the identity out. The person hasn't changed.
    func keeping(_ previous: SessionCredentials) -> SessionCredentials {
        guard identity == nil, account == previous.account else { return self }
        return SessionCredentials(account: account, access: access, refresh: refresh, expiresAt: expiresAt,
                                  identity: previous.identity)
    }

    package var description: String { "[private session]" }
    package var debugDescription: String { description }
}

/// No provider or URL handling in the app. resume must authenticate the
/// owner online and rotate expired credentials. signOut must be replayable
/// for exactly this session, even if the previous acknowledgement was lost.
package protocol SessionTransport: Sendable {
    func sendCode(email: String, captcha: String?) async throws
    func verify(email: String, code: String, captcha: String?) async throws -> SessionCredentials
    /// Only for accounts that were given a password, such as App Review's.
    func signIn(email: String, password: String, captcha: String?) async throws -> SessionCredentials
    func exchangeGoogle(code: String, verifier: String) async throws -> SessionCredentials
    /// Apple's ID token carries the SHA-256 of `nonce`. The server compares them.
    func exchangeApple(token: String, nonce: String) async throws -> SessionCredentials
    /// Ends Apple's access for this account with a fresh, single-use
    /// authorization code. False: the code belongs to another Apple Account.
    func revokeApple(code: String, access: String) async throws -> Bool
    func resume(_ saved: SessionCredentials) async throws -> SessionCredentials
    func signOut(_ saved: SessionCredentials, instance: UUID) async throws
    func prepare(_ binding: SyncBinding, access: String) async throws -> PreparedTransport
    /// Onboarding calls bound to the same pinned identity. The web client
    /// reaches these through my_account_type, set_account_type and
    /// create_space. An adapter without a verified mapping keeps the default.
    func account(_ request: AccountRequest, for binding: SyncBinding, access: String) async throws -> AccountReply
    /// Feature work (coaching under #122) for the shown space. The adapter
    /// owns the mapping from an operation name to an existing server call
    /// and refuses any name it does not know. The default refuses all.
    func scoped(_ request: ScopedRequest, for binding: SyncBinding, access: String) async throws -> Data
    /// Read one page for a backup, from any space the account is in. The same
    /// rows and normalized reply as a sync pull, and never a write.
    func backupPage(_ page: BackupPage, for binding: SyncBinding, access: String) async throws -> Data
    /// Whether the account no longer exists. Needs no session, because a
    /// deleted account can't authenticate. An adapter that can't tell throws.
    func accountDeleted(_ account: String) async throws -> Bool
}

/// A nil space reads the account's own records.
package struct BackupPage: Sendable, Equatable {
    package static let limit: Int64 = 1_000
    package let space: String?
    package let after: Int64

    var kinds: [RecordKind] { RecordKind.allCases.filter { $0.set == (space == nil ? .account : .space) } }
}

extension SessionTransport {
    package func exchangeApple(token: String, nonce: String) async throws -> SessionCredentials {
        throw SessionError.unavailable
    }

    package func revokeApple(code: String, access: String) async throws -> Bool {
        throw SessionError.unavailable
    }

    package func accountDeleted(_ account: String) async throws -> Bool { throw SessionError.unavailable }

    package func account(_ request: AccountRequest, for binding: SyncBinding, access: String) async throws -> AccountReply {
        throw SessionError.unavailable
    }

    package func scoped(_ request: ScopedRequest, for binding: SyncBinding, access: String) async throws -> Data {
        throw SessionError.unavailable
    }

    package func backupPage(_ page: BackupPage, for binding: SyncBinding, access: String) async throws -> Data {
        throw SessionError.unavailable
    }
}

package enum AccountRequest: Sendable, Equatable {
    case accountType
    case chooseAccountType(AccountType)
    case createPersonalSpace
}

package enum AccountReply: Sendable {
    case accountType(AccountType?)
    case space(Membership)
}

func sanitized(_ error: Error) -> any Error {
    if error is CancellationError { return CancellationError() }
    return error as? SessionError ?? SessionError.unavailable
}

/// The store checks this same permit at dispatch, read and commit. Only
/// revocation closes local access. An expired access token stops requests
/// until it is renewed, but a running app keeps the person's own workouts
/// open (docs/auth-sync.md). An explicit authorization failure denies reads
/// before the actor can suspend to persist it. A stale reply can only
/// disable its own permit, and only for the token it was sent with.
final class SessionPermit: Sendable {
    private enum Phase { case pending, promoted, revoked }
    private struct State {
        var phase = Phase.pending
        var expiresAt: Int64
        /// Counts access tokens issued to this grant.
        var issue = 0
        var expired = false
    }
    private let state: OSAllocatedUnfairLock<State>
    private let now: @Sendable () -> Int64

    init(_ expiresAt: Int64, _ now: @escaping @Sendable () -> Int64) {
        state = OSAllocatedUnfairLock(initialState: State(expiresAt: expiresAt))
        self.now = now
    }

    /// For a session read from this device. Its access token counts as
    /// expired whatever the clock says, so the server must confirm the
    /// session with a renewal before any request.
    init(reopened now: @escaping @Sendable () -> Int64) {
        state = OSAllocatedUnfairLock(initialState: State(phase: .promoted, expiresAt: 0, expired: true))
        self.now = now
    }

    /// Not revoked. Enough for local reads and edits.
    func valid() -> Bool { state.withLock { $0.phase != .revoked } }

    /// Valid, with an access token that requests can still use. Expiry
    /// sticks even if the phone's clock moves back.
    func fresh() -> Bool {
        let time = now()
        return state.withLock { value in
            if time >= value.expiresAt { value.expired = true }
            return value.phase != .revoked && !value.expired
        }
    }

    func revoke() { state.withLock { $0.phase = .revoked } }

    /// Continue the same grant with a new access token.
    func renew(until expiresAt: Int64) throws -> Int {
        try state.withLock {
            guard $0.phase == .promoted else { throw ReplicationError.invalidated }
            $0.expiresAt = expiresAt
            $0.expired = false
            $0.issue += 1
            return $0.issue
        }
    }

    // Cancellation and promotion have one ordering even while the actor
    // awaits the SQLite writer. A late cancel cannot revoke a completed login.
    func cancelLogin() {
        state.withLock { if $0.phase == .pending { $0.phase = .revoked } }
    }

    func promote() throws {
        guard fresh() else { throw ReplicationError.invalidated }
        try state.withLock {
            try Task.checkCancellation()
            guard $0.phase == .pending else { throw ReplicationError.invalidated }
            $0.phase = .promoted
        }
    }

    func failure(_ error: Error, issue: Int) -> any Error {
        guard let failure = error as? SessionError, failure == .unauthorized || failure == .expired else {
            return sanitized(error)
        }
        return state.withLock { value -> SessionError in
            // The token was replaced while this request was out. Its refusal
            // says nothing about the one in use now.
            guard value.issue == issue else { return .expired }
            if failure == .unauthorized { value.phase = .revoked } else { value.expired = true }
            return failure
        }
    }
}

struct AuthorizedTransport: LifecycleTransport {
    let remote: any SessionTransport
    let binding: SyncBinding
    let access: String
    let permit: SessionPermit
    var issue = 0

    func failure(_ error: Error) -> any Error { permit.failure(error, issue: issue) }

    func prepare() async throws -> PreparedTransport {
        guard permit.fresh() else { throw SessionError.expired }
        let prepared: PreparedTransport
        do { prepared = try await remote.prepare(binding, access: access) }
        catch { throw failure(error) }
        return PreparedTransport(binding: prepared.binding) { request in
            guard permit.fresh() else { throw SessionError.expired }
            let receive: ReceiveReply
            do { receive = try prepared.start(request) }
            catch { throw failure(error) }
            return {
                let reply: LifecycleResponse
                do { reply = try await receive() }
                catch { throw failure(error) }
                // Records that outlive their token are fetched again. A
                // membership or departure answer must still reach the store.
                if case .records = reply, !permit.fresh() { throw SessionError.expired }
                return reply
            }
        }
    }
}
