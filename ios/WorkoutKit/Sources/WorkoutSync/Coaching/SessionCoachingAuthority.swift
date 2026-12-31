import Foundation
import os
import WorkoutDomain
import WorkoutStore

/// Coaching's hold on one grant. AccountService ends it with the grant, and
/// it never becomes valid again.
final class CoachingLife: Sendable {
    let token = CoachingGrantToken()
    private let state = OSAllocatedUnfairLock(initialState: true)
    var valid: Bool { state.withLock { $0 } }
    func end() { state.withLock { $0 = false } }
}

/// A coaching step that changes or syncs the account.
public typealias CoachingStep = @Sendable (AccountService, _ online: Bool) async throws -> AccountSnapshot
/// Runs a step in turn with the account's other work and returns what it left.
/// `user` marks a step a person started.
public typealias CoachingQueue = @Sendable (_ user: Bool, _ step: @escaping CoachingStep) async throws -> AccountSnapshot

/// CoachingAuthority over the signed-in account (#122). It holds no
/// credentials and is not a second auth boundary: every read, edit, call and
/// switch goes through AccountService under the exact scope its grant names.
///
/// The app passes its own queue, so a coaching switch or sync never overlaps
/// another one and the training screens leave the old space first.
public actor SessionCoachingAuthority: CoachingAuthority {
    private let service: AccountService
    private let queue: CoachingQueue
    private var current: (token: CoachingGrantToken, scope: ScopeToken)?

    public init(service: AccountService, queue: CoachingQueue? = nil) {
        self.service = service
        self.queue = queue ?? { [service] _, step in try await step(service, true) }
    }

    public func grant() async throws -> CoachingGrant {
        let (grant, scope) = try await service.coachingGrant()
        // Two calls can finish out of order. Keep the one still open.
        if grant.isValid { current = (grant.token, scope) }
        return grant
    }

    private func resolve(_ grant: CoachingGrant) throws -> ScopeToken {
        guard grant.isValid, let current, current.token === grant.token else { throw CoachingError.stale }
        return current.scope
    }

    public func transport(for grant: CoachingGrant) async throws -> any CoachingTransport {
        let scope = try resolve(grant)
        return SessionCoachingTransport(
            send: { [service] in try await service.scoped($0, in: scope) },
            choose: { [queue] type in
                let after = try await queue(true) { service, _ in
                    try await service.chooseAccountType(type, from: scope)
                }
                return after.context?.accountType
            })
    }

    public func command<T: Sendable>(_ grant: CoachingGrant,
                                     _ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T {
        let scope = try resolve(grant)
        return try await service.perform(in: scope, body)
    }

    public func show(_ space: String, from grant: CoachingGrant) async throws {
        let scope = try resolve(grant)
        do {
            _ = try await queue(true) { service, online in
                try await service.request(.switchSpace(space), from: scope, online: online)
            }
        } catch AccountError.unsentChanges {
            let left = await service.snapshot()
            throw CoachingError.unsentChanges(max(1, left.pending + left.refused))
        }
    }

    public func depart(_ action: CoachingDeparture, membership: UUID, from grant: CoachingGrant) async throws {
        let scope = try resolve(grant)
        let after: AccountSnapshot
        do {
            after = try await queue(true) { service, online in
                try await service.depart(action, membership: membership, from: scope, online: online)
            }
        } catch AccountError.unsentChanges {
            let left = try? await service.perform(in: scope) { try $0.coachingUnsentCount() }
            throw CoachingError.unsentChanges(max(1, left ?? 1))
        }
        switch after.departure?.answer {
        case .accepted?: return
        case .refused?: throw CoachingError.departureRefused
        case .waiting?: throw CoachingError.departureUnconfirmed
        case nil: throw CoachingError.locked
        }
    }

    /// A sync reports trouble in its snapshot instead of throwing.
    public func sync(_ grant: CoachingGrant) async throws {
        let scope = try resolve(grant)
        let after = try await queue(false) { service, online in
            try await service.request(.refresh, from: scope, online: online)
        }
        switch after.activity {
        case .offline: throw CoachingError.offline
        case .failed(.activeWorkout): throw CoachingError.activeWorkout
        case .failed: throw CoachingError.unavailable
        case .idle, .syncing, .loading: break
        }
    }
}
