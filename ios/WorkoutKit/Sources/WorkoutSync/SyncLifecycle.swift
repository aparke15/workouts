import Foundation
import WorkoutDomain
import WorkoutStore

package enum SpaceRole: Sendable { case personal, trainer, client }

package struct Membership: Sendable, Equatable {
    package let id: String
    package let role: SpaceRole
    /// For labels only. Nothing is decided by them.
    package let name: String
    package let trainerEmail: String?
    package let members: Int
    package init(_ id: String, _ role: SpaceRole, name: String = "", trainerEmail: String? = nil, members: Int = 1) {
        self.id = id
        self.role = role
        self.name = name
        self.trainerEmail = trainerEmail
        self.members = members
    }
}

/// These are logical operations for a synthetic adapter, not new RPCs.
package enum LifecycleRequest: Sendable {
    case membership
    case records(RecordSet, Data)
    case depart(PendingDeparture)
}

package enum LifecycleResponse: Sendable {
    case membership([Membership])
    case records(Data)
    case decision(PendingDeparture, accepted: Bool)
}

package typealias ReceiveReply = @Sendable () async throws -> LifecycleResponse

/// Preparation may suspend but gets no payload. The adapter pins a single
/// authenticated identity, including the session instance, before handoff.
/// start must synchronously enqueue without blocking or consulting global
/// credentials. A response may arrive after the session is gone.
package struct PreparedTransport: Sendable {
    package let binding: SyncBinding
    package let start: @Sendable (LifecycleRequest) throws -> ReceiveReply
    package init(binding: SyncBinding, start: @escaping @Sendable (LifecycleRequest) throws -> ReceiveReply) {
        self.binding = binding
        self.start = start
    }
}

package protocol LifecycleTransport: Sendable {
    func prepare() async throws -> PreparedTransport
}

package struct SyncLifecycle: Sendable {
    let store: WorkoutStore
    let binding: SyncBinding
    let transport: any LifecycleTransport

    package init(store: WorkoutStore, binding: SyncBinding, transport: any LifecycleTransport) {
        self.store = store
        self.binding = binding
        self.transport = transport
    }

    private func start(_ request: LifecycleRequest, _ pass: ReplicationPass, _ writer: isolated WorkoutStore,
                       loading: FirstLoad? = nil) async throws -> ReceiveReply {
        try writer.replicationCommand(pass, loading: loading) { _ in }
        let adapter = try await transport.prepare()
        guard adapter.binding === binding else { throw ReplicationError.invalidated }
        return try writer.startRequest(pass, loading: loading) { try adapter.start(request) }
    }

    func send(_ request: LifecycleRequest, _ pass: ReplicationPass, _ writer: isolated WorkoutStore,
              loading: FirstLoad? = nil) async throws -> LifecycleResponse {
        let receive = try await start(request, pass, writer, loading: loading)
        let reply = try await receive()
        try writer.replicationCommand(pass, loading: loading) { _ in }
        return reply
    }

    private func memberships(_ writer: isolated WorkoutStore, _ pass: ReplicationPass) async throws -> [Membership] {
        let receive = try await start(.membership, pass, writer)
        // Inspect a delivered membership list before any cancellable store
        // operation. A valid removal must reach the run check and read barrier
        // even when the request task was cancelled while awaiting its reply.
        let rows = try await Self.membershipReply(receive)
        if pass.space.id != ShownSpace.local.id && !rows.contains(where: { $0.id.utf8.elementsEqual(pass.space.id.utf8) }) {
            try writer.changeScope(.lostAccess, pass)
            throw LifecycleError.denied
        }
        try writer.replicationCommand(pass) { _ in }
        binding.recordRole(isClient: Self.role(in: pass.space, rows) == .client)
        return rows
    }

    /// The server refused a request this run was allowed to make when it began.
    /// Throws if the account has lost the space since; returns if it hasn't.
    func recheckMembership(_ pass: ReplicationPass, _ writer: isolated WorkoutStore) async throws {
        _ = try await memberships(writer, pass)
    }

    private static func role(in space: ShownSpace, _ list: [Membership]) -> SpaceRole? {
        list.first { $0.id.utf8.elementsEqual(space.id.utf8) }?.role
    }

    private static func membershipReply(_ receive: ReceiveReply) async throws -> [Membership] {
        guard case .membership(let rows) = try await receive() else { throw ReplicationError.invalidResponse }
        var ids = Set<[UInt8]>()
        for row in rows {
            guard !row.id.isEmpty, row.id != ShownSpace.local.id, ids.insert(Array(row.id.utf8)).inserted
            else { throw ReplicationError.invalidResponse }
        }
        return rows
    }

    func validateInitialMembership(_ lease: AccountLease) async throws {
        let adapter = try await transport.prepare()
        guard adapter.binding === binding else { throw ReplicationError.invalidated }
        let receive = try await store.startInitialMembership(lease, binding) { try adapter.start(.membership) }
        _ = try await Self.membershipReply(receive)
    }

    private func finishRemoval() async throws {
        if try await store.removalInterrupted(binding) {
            try await store.withSyncRun(binding, transition: true) { writer, pass in
                try writer.changeScope(.retryRemoval, pass)
                throw LifecycleError.denied
            }
        }
    }

    /// Authenticate membership without exposing records or sending pending
    /// edits. Reopening always passes this check before any offline access.
    /// Returns the role in the shown space, or nil when no space is shown.
    @discardableResult
    func validateMembership() async throws -> SpaceRole? {
        // A pre-S5 operation already has its authorization and durable
        // scope. Never require membership in a space we may have just left.
        try await store.withSyncRun(binding, transition: true) { writer, pass in
            guard let recovery = try writer.lifecycleRecovery(pass) else { return }
            switch recovery {
            case .departure(let saved):
                _ = try await resolve(saved, writer, pass)
            case .forget:
                try writer.changeScope(.forget, pass)
            case .removed:
                try writer.changeScope(.retryRemoval, pass)
                throw LifecycleError.denied
            }
            throw SessionError.scopeChanged
        }
        return try await store.withSyncRun(binding) { writer, pass in
            Self.role(in: pass.space, try await memberships(writer, pass))
        }
    }

    /// Bind before discovery. Hold one lease through account sync,
    /// first-load settlement and every ordinary space round.
    package func sync(stamp: @escaping @Sendable () -> TrainingWrite) async throws {
        _ = try await syncReporting(stamp: stamp)
    }

    /// The same run, returning the authoritative membership list it read
    /// under this grant. Callers must not reuse it after the grant changes.
    /// `resolution` answers the restored goal review of a staged first load.
    package func syncReporting(resolution: GoalResolution? = nil,
                               stamp: @escaping @Sendable () -> TrainingWrite) async throws -> [Membership] {
        try await finishRemoval()
        return try await store.withSyncRun(binding) { writer, pass in
            let list = try await memberships(writer, pass)
            let role = list.first { $0.id.utf8.elementsEqual(pass.space.id.utf8) }?.role
            let rules = try await goalRules(writer, pass)
            try await Replicator(store: store, lifecycle: self, manualGoals: rules)
                .syncBound(writer, pass, client: role == .client, resolution: resolution, stamp: stamp)
            return list
        }
    }

    // Only a synthetic or loopback Debug transport can request the draft.
    // A missing capability is never permission to fall back to v1.
    private func goalRules(_ writer: isolated WorkoutStore, _ pass: ReplicationPass) async throws -> ManualGoals? {
        #if DEBUG
        if let session = transport as? AuthorizedTransport, let version = session.remote.goalRehearsalVersion {
            guard version == ManualGoals.protocolVersion else { throw SessionError.updateRequired }
            let probe: RecordValue = ["rpc": "goal_protocol"]
            let result = try await send(.records(.account, probe.jsonData()), pass, writer)
            guard case .records(let bytes) = result, let contract = try? RecordValue(json: bytes),
                  contract.fields?.count == 3, let web = contract["web"].int, let iphone = contract["iphone"].int,
                  let server = contract["server"].int else { throw SessionError.updateRequired }
            return try ManualGoals.rehearsal(web: web, iphone: iphone, server: server)
        }
        #endif
        return nil
    }

    package func switchTo(_ id: String) async throws -> ShownSpace {
        try await store.withSyncRun(binding, transition: true) { writer, pass in
            let list = try await memberships(writer, pass)
            guard let space = list.first(where: { $0.id.utf8.elementsEqual(id.utf8) }) else { throw LifecycleError.denied }
            return try writer.changeScope(.switchTo(id, personal: space.role == .personal), pass)
        }
    }

    /// Explicitly confirmed, destructive actions. The sender must support
    /// replay by the same operation ID after a lost acknowledgement.
    package func depart(_ action: Departure) async throws -> ShownSpace {
        try await store.withSyncRun(binding, transition: true) { writer, pass in
            let decision: PendingDeparture
            if let saved = try writer.pendingDeparture(pass) {
                guard saved.action == action else { throw LifecycleError.pendingDecision }
                decision = saved
            } else {
                if action != .deleteAccount {
                    let list = try await memberships(writer, pass)
                    let role = list.first { $0.id.utf8.elementsEqual(pass.space.id.utf8) }?.role
                    guard role == (action == .leave ? .client : .trainer) else { throw LifecycleError.denied }
                }
                decision = try writer.prepareDeparture(action, pass)
            }
            return try await resolve(decision, writer, pass)
        }
    }

    private func resolve(_ decision: PendingDeparture, _ writer: isolated WorkoutStore,
                         _ pass: ReplicationPass) async throws -> ShownSpace {
        let adapter = try await transport.prepare()
        guard adapter.binding === binding else { throw ReplicationError.invalidated }
        let receive = try writer.dispatchDeparture(decision, pass) { try adapter.start(.depart(decision)) }
        guard case .decision(let result, let accepted) = try await receive(), decision == result
        else { throw ReplicationError.invalidResponse }
        let shown = try writer.changeScope(.resolve(decision, accepted: accepted), pass)
        guard accepted else { throw LifecycleError.denied }
        return shown
    }

    /// Local forget after explicit confirmation, including any unsent
    /// account data. Never promotes an anonymous namespace into an account.
    package func forget(replacingWith account: String? = nil) async throws -> ShownSpace {
        try await store.withSyncRun(binding, transition: true) { writer, pass in
            try writer.changeScope(account.map(ScopeChange.changeAccount) ?? .forget, pass)
        }
    }
}
