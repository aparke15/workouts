import Foundation

package enum LifecycleError: Error, Equatable {
    case pendingDecision, unsentChanges, activeWorkout, denied, incompatibleRestore
    /// The account left and joined again since the person reviewed this stay.
    case changed
}

package enum Departure: String, Sendable {
    case leave, deleteSpace, deleteAccount
}

package struct PendingDeparture: Sendable, Equatable {
    package let action: Departure
    /// Names this departure to the server, which answers a repeat the same way.
    package let request: UUID
    /// The stay in the space the person reviewed. A later one is never ended.
    package let membership: UUID?

    package init(action: Departure, request: UUID, membership: UUID? = nil) {
        self.action = action
        self.request = request
        self.membership = membership
    }

    /// `lifecycle_pending.request`: the operation, then the stay if it has one.
    var saved: String { ([request] + [membership].compactMap { $0 }).map(\.uuidString).joined(separator: " ") }

    init?(action: Departure, saved: String) {
        let parts = saved.split(separator: " ", omittingEmptySubsequences: false)
        let ids = parts.compactMap { UUID(uuidString: String($0)) }
        guard (1...2).contains(parts.count), ids.count == parts.count else { return nil }
        self.init(action: action, request: ids[0], membership: ids.count == 2 ? ids[1] : nil)
    }
}

package enum LifecycleRecovery: Sendable {
    case departure(PendingDeparture)
    case forget, removed
}

package enum ScopeChange: Sendable {
    /// `personal`: the membership list says this is the account's own space.
    case switchTo(String, personal: Bool)
    case lostAccess, retryRemoval
    case forget
    case changeAccount(String)
    case resolve(PendingDeparture, accepted: Bool)
}

extension WorkoutStore {
    /// The durable scope outlives the original request. Even a retry from
    /// another connection has to name the same authenticated destination.
    private func recovery(in space: ShownSpace) throws -> LifecycleRecovery? {
        try database.first("""
            SELECT owner, space, generation, action, request FROM lifecycle_pending
            """) { row in
                guard let owner = row.text(0), let id = row.text(1),
                      owner.utf8.elementsEqual(space.owner.namespace.utf8), id.utf8.elementsEqual(space.id.utf8),
                      row.integer(2) == space.generation else { throw StoreError.unusable }
                if row.text(3) == "forget", row.text(4) == "" { return .forget }
                if row.text(3) == "removed", row.text(4) == "" { return .removed }
                guard let action = row.text(3).flatMap(Departure.init(rawValue:)),
                      action == .deleteAccount || space.id != ShownSpace.local.id,
                      let saved = row.text(4).flatMap({ PendingDeparture(action: action, saved: $0) })
                else { throw StoreError.unusable }
                return .departure(saved)
            }
    }

    private func pending(in space: ShownSpace) throws -> PendingDeparture? {
        guard let recovery = try recovery(in: space) else { return nil }
        guard case .departure(let saved) = recovery else { throw LifecycleError.pendingDecision }
        return saved
    }

    /// A confirmed departure still waiting for its answer. For the account
    /// screen only: it opens nothing and decides nothing.
    package func waitingDeparture() throws -> PendingDeparture? {
        guard case .departure(let saved)? = try recovery(in: shownSpace()) else { return nil }
        return saved
    }

    /// Recovery before membership can only finish the previously confirmed
    /// operation. It cannot start a new departure or open the record store.
    package func lifecycleRecovery(_ pass: ReplicationPass) throws -> LifecycleRecovery? {
        try gate.locked { state in
            try state.check(pass)
            guard pass.run.transition, state.coordinator != nil, !state.membershipVerified,
                  try shownSpace() == pass.space else { throw ReplicationError.invalidated }
            if gate.unrecordedRemoval == pass.space { return .removed }
            return try recovery(in: pass.space)
        }
    }

    package func pendingDeparture(_ pass: ReplicationPass) throws -> PendingDeparture? {
        try gate.locked { state in
            try state.check(pass)
            guard try shownSpace() == pass.space else { throw StoreError.wrongSpace }
            return try pending(in: pass.space)
        }
    }

    /// Whether this account's owner confirmed deleting it and no answer has
    /// been recorded, or cleanup after one hasn't finished. Needs no session.
    package func deletionPending(_ lease: AccountLease) throws -> Bool {
        try gate.locked { state in
            guard state.coordinator === lease else { throw ReplicationError.invalidated }
            guard case .departure(let saved)? = try recovery(in: shownSpace()) else { return false }
            return saved.action == .deleteAccount
        }
    }

    /// The server deleted the account of a managed session. Close it for good
    /// before anything is removed, so a killed app finishes at the next
    /// launch, offline too. completeSignOut then removes the credentials and
    /// every signed-in row. False without a managed session (package tests),
    /// where changeScope removes the rows itself.
    package func acceptDeletion(_ decision: PendingDeparture, _ pass: ReplicationPass) throws -> Bool {
        try gate.locked { state in
            try state.check(pass)
            guard try pending(in: pass.space) == decision else { throw ReplicationError.invalidated }
            guard let lease = state.coordinator else { return false }
            try closeDeleted(lease, &state)
            return true
        }
    }

    /// The same, when the server says the account is gone but the session
    /// that asked for it can no longer be used.
    package func confirmDeletion(_ lease: AccountLease) throws {
        try gate.locked { state in
            guard state.coordinator === lease, case .departure(let saved)? = try recovery(in: shownSpace()),
                  saved.action == .deleteAccount else { throw ReplicationError.invalidated }
            try closeDeleted(lease, &state)
        }
    }

    private func closeDeleted(_ lease: AccountLease, _ state: inout SyncGate.State) throws {
        try database.transaction(persistRemoval: true) {
            try database.execute("UPDATE account_session SET phase = 'clearing'")
        }
        state.invalidate()
        state.coordinator = lease
        restoreSession = nil
    }

    /// No outbound mutation until the durable lock is committed. A lost
    /// response, cancellation or cleanup failure leaves it in place.
    ///
    /// Leaving waits for unsent edits, as on web: the trainer keeps the
    /// client's log, so it has to reach them first. An edit the server refused
    /// can never go up, so it does not hold anyone in the space. Deleting
    /// waits for nothing, because it deletes the space for both people.
    package func prepareDeparture(_ action: Departure, membership: UUID? = nil,
                                  _ pass: ReplicationPass) throws -> PendingDeparture {
        guard pass.run.transition, action == .deleteAccount || pass.space.id != ShownSpace.local.id
        else { throw ReplicationError.invalidScope }
        return try gate.locked { state in
            try state.check(pass)
            let decision = PendingDeparture(action: action, request: UUID(), membership: membership)
            let version = try database.transaction {
                guard try shownSpace() == pass.space else { throw StoreError.wrongSpace }
                try checkLifecycleReady()
                if action == .leave { try checkLeave(pass.space) }
                try database.execute("""
                    INSERT INTO lifecycle_pending VALUES (1, ?, ?, ?, ?, ?)
                    """, pass.space.bindings + [.integer(pass.space.generation), .text(action.rawValue),
                                               .text(decision.saved)])
                try database.execute("UPDATE shown_space SET version = version + 1")
                return try database.integer("SELECT version FROM shown_space")
            }
            state.grant = nil
            restoreSession = nil
            didCommit(version)
            return decision
        }
    }

    /// A prepared adapter must synchronously enqueue for the immutable
    /// identity. Only awaiting the result happens outside this boundary.
    package func dispatchDeparture<T: Sendable>(
        _ decision: PendingDeparture, _ pass: ReplicationPass, _ start: () throws -> T
    ) throws -> T {
        try gate.locked { state in
            try state.check(pass)
            try Task.checkCancellation()
            guard pass.run.transition, try shownSpace() == pass.space, try pending(in: pass.space) == decision
            else { throw ReplicationError.invalidated }
            return try start()
        }
    }

    package func removalInterrupted(_ binding: SyncBinding) throws -> Bool {
        try gate.locked { state in
            guard state.binding === binding, try shownSpace() == binding.space else { throw ReplicationError.invalidated }
            if gate.unrecordedRemoval == binding.space { return true }
            return try database.integer("SELECT count(*) FROM lifecycle_pending WHERE action = 'removed'") != 0
        }
    }

    // Revocation and confirmed local forget have no RPC to retry. Commit
    // their read barrier first so a failed wipe cannot reveal old records
    // on relaunch. Only a prior removal permits a local removal retry.
    private func lockForCleanup(_ change: ScopeChange, _ pass: ReplicationPass) throws {
        guard try shownSpace() == pass.space else { throw StoreError.wrongSpace }
        let action: String
        switch change {
        case .forget, .changeAccount:
            guard pass.run.transition else { throw ReplicationError.invalidScope }
            if case .changeAccount(let account) = change {
                guard !account.isEmpty, pass.space.owner != .account(account) else { throw ReplicationError.invalidScope }
            }
            action = "forget"
        case .lostAccess, .retryRemoval:
            guard pass.space.id != ShownSpace.local.id else { throw ReplicationError.invalidScope }
            action = "removed"
        default:
            return
        }
        try database.transaction(persistRemoval: action == "removed") {
            if case .retryRemoval = change, gate.unrecordedRemoval != pass.space {
                guard try database.integer("""
                    SELECT count(*) FROM lifecycle_pending
                    WHERE owner = ? AND space = ? AND generation = ? AND action = 'removed'
                    """, pass.space.bindings + [.integer(pass.space.generation)]) == 1 else {
                    throw ReplicationError.invalidated
                }
                return
            }
            if action == "removed", try database.integer("SELECT count(*) FROM lifecycle_pending") != 0 {
                throw LifecycleError.pendingDecision
            }
            try database.execute("""
                INSERT OR REPLACE INTO lifecycle_pending VALUES (1, ?, ?, ?, ?, '')
                """, pass.space.bindings + [.integer(pass.space.generation), .text(action)])
            try database.execute("UPDATE shown_space SET version = version + 1")
        }
        gate.unrecordedRemoval = nil
        didCommit(try database.integer("SELECT version FROM shown_space"))
    }

    @discardableResult
    package func changeScope(_ change: ScopeChange, _ pass: ReplicationPass) throws -> ShownSpace {
        let from = pass.space
        let (destination, version) = try gate.locked { state in
            // Check the exact run before touching any authority. A stale
            // reply may name the same account, space and generation.
            if case .lostAccess = change {
                // Expiry while awaiting the list must not suppress a removal
                // from the same run. A replacement still has a different run.
                try state.check(pass, removal: true)
                guard state.binding?.space == from, from.id != ShownSpace.local.id else {
                    throw ReplicationError.invalidated
                }
                gate.unrecordedRemoval = from
                state.invalidate()
                restoreSession = nil
            } else {
                try state.check(pass)
                try Task.checkCancellation()
            }
            try lockForCleanup(change, pass)
            try Task.checkCancellation()
            let result = try database.transaction {
                guard try shownSpace() == from else { throw StoreError.wrongSpace }
                var owner = from.owner
                var next = ShownSpace.local.id
                var clearAccount = false
                var clearSpace = true
                switch change {
                case .resolve(let decision, let accepted):
                    guard pass.run.transition, try pending(in: from) == decision else { throw ReplicationError.invalidated }
                    try database.execute("DELETE FROM lifecycle_pending")
                    if !accepted {
                        next = from.id
                        clearSpace = false
                    } else if decision.action == .deleteAccount {
                        owner = .anonymous
                        clearAccount = true
                    }
                case .forget, .changeAccount:
                    if case .changeAccount(let account) = change {
                        owner = .account(account)
                    } else {
                        owner = .anonymous
                    }
                    try database.execute("DELETE FROM lifecycle_pending")
                    clearAccount = true
                case .lostAccess, .retryRemoval:
                    try database.execute("DELETE FROM lifecycle_pending")
                case .switchTo(let id, _):
                    try checkLifecycleReady()
                    guard pass.run.transition, !id.isEmpty, id != ShownSpace.local.id,
                          !id.utf8.elementsEqual(from.id.utf8) else { throw ReplicationError.invalidScope }
                    try checkSwitch(from)
                    next = id
                }

                if clearAccount {
                    try forgetAccounts()
                    try database.execute("DELETE FROM account_session")
                } else if clearSpace {
                    try removeSpace(from)
                }
                try database.execute("""
                    UPDATE shown_space SET owner = ?, space = ?, generation = generation + 1, version = version + 1
                    WHERE singleton = 1
                    """, [.text(owner.namespace), .text(next)])
                try database.execute("UPDATE account_session SET membership = NULL")
                let shown = try shownSpace()
                let version = try database.integer("SELECT version FROM shown_space")
                if case .switchTo(_, let personal) = change {
                    if from.id == ShownSpace.local.id {
                        try adoptLocalData(into: shown, personal: personal, version: version)
                    }
                    let tx = StoreCommand(db: database, space: shown, version: version,
                                          loading: try FirstLoad.read(database, shown), receiving: nil)
                    _ = try tx.prepareFirstLoad()
                }
                return (shown, version)
            }
            state.invalidate()
            return result
        }
        restoreSession = nil
        didCommit(version)
        return destination
    }

    private func checkLeave(_ from: ShownSpace) throws {
        guard try database.integer("SELECT count(*) FROM records WHERE owner = ? AND space = ? AND pending IS NOT NULL",
                                   from.bindings) == 0 else { throw LifecycleError.unsentChanges }
        guard try database.integer("SELECT count(*) FROM active_session WHERE owner = ? AND space = ?",
                                   from.bindings) == 0 else { throw LifecycleError.activeWorkout }
    }

    private func checkSwitch(_ from: ShownSpace) throws {
        guard try database.integer("""
            SELECT count(*) FROM records WHERE owner = ? AND space = ?
                AND (pending IS NOT NULL OR refused IS NOT NULL)
            """, from.bindings) == 0 else { throw LifecycleError.unsentChanges }
        // Until relinking an active native workout after a fresh download
        // is supported, require an explicit finish or discard.
        guard try database.integer("SELECT count(*) FROM active_session WHERE owner = ? AND space = ?",
                                   from.bindings) == 0 else { throw LifecycleError.activeWorkout }
        if from.id == ShownSpace.local.id,
           try database.integer("SELECT count(*) FROM records WHERE owner = ? AND space = ?", from.bindings) != 0 {
            throw LifecycleError.incompatibleRestore
        }
    }

    private func removeSpace(_ space: ShownSpace) throws {
        // Loading and regeneration cascade to staged and swapped rows.
        for sql: StaticString in [
            "DELETE FROM restored_goals WHERE owner = ? AND space = ?",
            "DELETE FROM restored_programs WHERE owner = ? AND space = ?",
            "DELETE FROM undo WHERE owner = ? AND space = ?",
            "DELETE FROM active_session WHERE owner = ? AND space = ?",
            "DELETE FROM workout_swap_slots WHERE owner = ? AND space = ?",
            "DELETE FROM sync_returned_plans WHERE owner = ? AND space = ?",
            "DELETE FROM sync_regeneration WHERE owner = ? AND space = ?",
            "DELETE FROM loading WHERE owner = ? AND space = ?",
            "DELETE FROM cursors WHERE owner = ? AND space = ?",
            "DELETE FROM records WHERE owner = ? AND space = ?",
        ] { try database.execute(sql, space.bindings) }
    }

    func forgetAccounts() throws {
        // No signed-in cache may be inherited on the next sign-in, even
        // one from an old namespace. Anonymous Files data stays separate.
        for sql: StaticString in [
            "DELETE FROM restored_goals WHERE owner <> 'anonymous'",
            "DELETE FROM restored_programs WHERE owner <> 'anonymous'",
            "DELETE FROM undo WHERE owner <> 'anonymous'",
            "DELETE FROM active_session WHERE owner <> 'anonymous'",
            "DELETE FROM standalone_runs WHERE owner <> 'anonymous'",
            "DELETE FROM shared_library WHERE owner <> 'anonymous'",
            "DELETE FROM workout_swap_slots WHERE owner <> 'anonymous'",
            "DELETE FROM sync_returned_plans WHERE owner <> 'anonymous'",
            "DELETE FROM sync_regeneration WHERE owner <> 'anonymous'",
            "DELETE FROM loading WHERE owner <> 'anonymous'",
            "DELETE FROM cursors WHERE owner <> 'anonymous'",
            "DELETE FROM records WHERE owner <> 'anonymous'",
            "UPDATE backup_times SET synced_owner = NULL, synced_at = NULL",
        ] { try database.execute(sql) }
        // An interrupted unlink leaves cleanup pending. Retrying is safe
        // even when an earlier attempt removed some files before rollback.
        try database.discardAccountRecoveryCopies()
    }
}
