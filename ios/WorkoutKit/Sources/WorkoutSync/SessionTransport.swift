import Foundation
import WorkoutStore
import os

/// The synthetic adapter owns provider-specific validation. Never forward a
/// provider's error text, a callback URL or credentials to the UI or logs.
package enum SessionError: Error, Equatable {
    case invalidEmail, invalidCode, captchaRequired, staleAttempt, busy
    case offline, unauthorized, expired, unavailable, storage, locked, pendingSignOut, scopeChanged
}

package struct SessionCredentials: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    package let account: String
    package let access, refresh: String
    package let expiresAt: Int64

    package init(account: String, access: String, refresh: String, expiresAt: Int64) {
        self.account = account
        self.access = access
        self.refresh = refresh
        self.expiresAt = expiresAt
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
    func exchangeGoogle(code: String, verifier: String) async throws -> SessionCredentials
    func resume(_ saved: SessionCredentials) async throws -> SessionCredentials
    func signOut(_ saved: SessionCredentials, instance: UUID) async throws
    func prepare(_ binding: SyncBinding, access: String) async throws -> PreparedTransport
}

func sanitized(_ error: Error) -> any Error {
    if error is CancellationError { return CancellationError() }
    return error as? SessionError ?? SessionError.unavailable
}

/// The store checks this same permit at dispatch, reply, read and commit.
/// An explicit authorization failure denies reads before the actor can
/// suspend to persist it. A stale reply can only disable its own permit.
final class SessionPermit: Sendable {
    private enum State { case pending, promoted, revoked }
    private let state = OSAllocatedUnfairLock(initialState: State.pending)
    private let expiresAt: Int64
    private let now: @Sendable () -> Int64

    init(_ expiresAt: Int64, _ now: @escaping @Sendable () -> Int64) {
        self.expiresAt = expiresAt
        self.now = now
    }

    func valid() -> Bool {
        let expired = now() >= expiresAt
        return state.withLock { value in
            if expired { value = .revoked }
            return value != .revoked
        }
    }

    func revoke() { state.withLock { $0 = .revoked } }

    // Cancellation and promotion have one ordering even while the actor
    // awaits the SQLite writer. A late cancel cannot revoke a completed login.
    func cancelLogin() {
        state.withLock { if $0 == .pending { $0 = .revoked } }
    }

    func promote() throws {
        guard valid() else { throw ReplicationError.invalidated }
        try state.withLock {
            try Task.checkCancellation()
            guard $0 == .pending else { throw ReplicationError.invalidated }
            $0 = .promoted
        }
    }

    func failure(_ error: Error) -> any Error {
        if let failure = error as? SessionError, failure == .unauthorized || failure == .expired { revoke() }
        return sanitized(error)
    }
}

struct AuthorizedTransport: LifecycleTransport {
    let remote: any SessionTransport
    let binding: SyncBinding
    let access: String
    let permit: SessionPermit

    func prepare() async throws -> PreparedTransport {
        guard permit.valid() else { throw SessionError.expired }
        let prepared: PreparedTransport
        do { prepared = try await remote.prepare(binding, access: access) }
        catch { throw permit.failure(error) }
        return PreparedTransport(binding: prepared.binding) { request in
            guard permit.valid() else { throw SessionError.expired }
            let receive: ReceiveReply
            do { receive = try prepared.start(request) }
            catch { throw permit.failure(error) }
            return {
                do { return try await receive() }
                catch { throw permit.failure(error) }
            }
        }
    }
}
