import Foundation

/// A new coordinator supersedes all callbacks, including when the owner,
/// space and stored session have exactly the same identifiers.
package final class AccountLease: Sendable {
    fileprivate init() {}
}

package struct AccountSession: Sendable {
    package enum Phase: String, Sendable { case active, denied, signOut, clearing }
    package let id: UUID
    package let phase: Phase
    package let space: ShownSpace
}

/// The shown space as the last membership list described it. It opens that
/// space without a connection, with the right permissions and name. It never
/// authorizes a request.
package struct SavedMembership: Codable, Sendable, Equatable {
    package enum Role: String, Codable, Sendable { case personal, trainer, client }
    package let role: Role
    package let name: String
    package let trainerEmail: String?
    package let members: Int

    package init(role: Role, name: String, trainerEmail: String?, members: Int) {
        self.role = role
        self.name = name
        self.trainerEmail = trainerEmail
        self.members = members
    }
}

private struct StoredMembership: Codable, Equatable {
    /// Every change of owner or space raises the generation.
    let generation: Int64
    let membership: SavedMembership
}

/// Only prepareAccount can pair a proposed destination with a new instance.
/// A rotation continues an already confirmed instance.
package struct AccountCandidate: Sendable {
    package let binding: SyncBinding
    package let initial: Bool
    fileprivate let newInstance: UUID?
}

extension WorkoutStore {
    func requireUnmanaged() throws {
        guard try database.integer("SELECT count(*) FROM account_session") == 0 else {
            throw ReplicationError.invalidated
        }
    }

    private func accountSession() throws -> AccountSession? {
        let shown = try shownSpace()
        return try database.first("SELECT instance, phase FROM account_session") { row in
            guard case .account = shown.owner,
                  let id = row.text(0).flatMap(UUID.init(uuidString:)),
                  let phase = row.text(1).flatMap(AccountSession.Phase.init(rawValue:))
            else { throw StoreError.unusable }
            return AccountSession(id: id, phase: phase, space: shown)
        }
    }

    package func claimAccount() throws -> (AccountLease, AccountSession?) {
        try gate.locked { state in
            state.invalidate()
            restoreSession = nil
            let lease = AccountLease()
            let saved = try database.transaction {
                // Existing S4 stores have no trusted session. Require fresh
                // authentication by that owner before reading their rows.
                if case .account = try shownSpace().owner, try accountSession() == nil {
                    try database.execute("INSERT INTO account_session(singleton, instance, phase) VALUES (1, ?, 'denied')",
                                         [.text(UUID().uuidString)])
                }
                return try accountSession()
            }
            state.coordinator = lease
            return (lease, saved)
        }
    }

    package func checkAccount(_ lease: AccountLease) throws -> AccountSession? {
        try gate.locked { state in
            guard state.coordinator === lease else { throw ReplicationError.invalidated }
            return try accountSession()
        }
    }

    private func savedMembership(in space: ShownSpace) throws -> SavedMembership? {
        let data = try database.first("SELECT membership FROM account_session") { $0.text(0) } ?? nil
        guard let data, let stored = try? JSONDecoder().decode(StoredMembership.self, from: Data(data.utf8)),
              stored.generation == space.generation else { return nil }
        return stored.membership
    }

    /// Call with a membership list the server just returned to this pass.
    package func rememberMembership(_ membership: SavedMembership, _ pass: ReplicationPass) throws {
        try gate.locked { state in
            try state.check(pass)
            guard try shownSpace() == pass.space else { throw StoreError.wrongSpace }
            guard try savedMembership(in: pass.space) != membership else { return }
            let stored = try JSONEncoder().encode(StoredMembership(generation: pass.space.generation, membership: membership))
            try database.execute("UPDATE account_session SET membership = ?", [.text(String(decoding: stored, as: UTF8.self))])
        }
    }

    /// Open the shown space from this device alone. The caller has matched the
    /// stored credentials to this session and owner. Nil, with nothing opened,
    /// unless a server confirmed this exact scope before, its first load
    /// settled, and no sign-out, denial, departure or removal is recorded.
    package func openSavedAccount(
        _ lease: AccountLease, instance: UUID, valid: @escaping @Sendable () -> Bool
    ) throws -> (binding: SyncBinding, membership: SavedMembership)? {
        try gate.locked { state in
            guard state.coordinator === lease, valid() else { throw ReplicationError.invalidated }
            guard let saved = try accountSession(), saved.phase == .active, saved.id == instance,
                  saved.space.id != ShownSpace.local.id, gate.unrecordedRemoval != saved.space,
                  try database.integer("SELECT count(*) FROM lifecycle_pending") == 0,
                  try FirstLoad.read(database, saved.space) == nil,
                  try database.integer("""
                      SELECT count(*) FROM cursors WHERE owner = ? AND record_set = 'space' AND space = ?
                      """, saved.space.bindings) != 0,
                  let membership = try savedMembership(in: saved.space) else { return nil }
            state.invalidate()
            state.coordinator = lease
            let binding = SyncBinding(saved.space, valid: valid)
            binding.recordRole(isClient: membership.role == .client, trainsClient: membership.role == .trainer)
            state.binding = binding
            // From an earlier launch. Local commands may run. Every sync
            // still reads a new list before it moves a record.
            state.membershipVerified = true
            return (binding, membership)
        }
    }

    package func suspendAccount(_ lease: AccountLease, _ binding: SyncBinding) throws {
        try gate.locked { state in
            guard state.coordinator === lease, state.binding === binding else { throw ReplicationError.invalidated }
            state.invalidate()
            state.coordinator = lease
        }
    }

    private func initialDestination(_ owner: ShownSpace.Owner) throws -> ShownSpace {
        let from = try checkFirstSignIn()
        return ShownSpace(owner: owner, id: ShownSpace.local.id, generation: from.generation + 1)
    }

    /// A first login has only a proposed destination. No ownership change
    /// or credential survives a crash while membership is outstanding.
    /// A fresh login to an established account retires any prior session
    /// but never removes that owner's data or pending lifecycle decision.
    package func prepareAccount(
        _ lease: AccountLease, account: String, instance: UUID, resuming: Bool,
        valid: @escaping @Sendable () -> Bool,
        rotate: @Sendable () throws -> Void, remove: @Sendable () throws -> Void
    ) throws -> AccountCandidate {
        try gate.locked { state in
            guard state.coordinator === lease, !account.isEmpty, valid() else { throw ReplicationError.invalidated }
            try Task.checkCancellation()
            let (shown, initial) = try database.transaction {
                guard let saved = try accountSession() else {
                    guard !resuming else { throw ReplicationError.invalidated }
                    return (try initialDestination(.account(account)), true)
                }
                guard saved.space.owner == .account(account), saved.phase == .denied || saved.phase == .active
                else { throw ReplicationError.invalidated }
                if resuming {
                    guard saved.phase == .active, saved.id == instance else { throw ReplicationError.invalidated }
                    // A previously confirmed session may receive a single-use
                    // rotation before membership goes offline. Keep it for retry.
                    try rotate()
                } else if saved.phase == .active {
                    try database.execute("UPDATE account_session SET phase = 'denied'")
                    try remove()
                }
                return (saved.space, false)
            }
            state.invalidate()
            state.coordinator = lease
            let binding = SyncBinding(shown, valid: valid)
            state.binding = binding
            return AccountCandidate(binding: binding, initial: initial, newInstance: resuming ? nil : instance)
        }
    }

    /// Save rotated credentials for the open session. Nothing about the grant
    /// changes, so local work carries on across a renewal. The server has
    /// retired the previous token, so save even if a switch or a successor
    /// replaced this grant meanwhile. Only the current grant may go on using
    /// the new token. `save` must not replace a successor's newer token.
    package func rotateAccount(_ lease: AccountLease, _ binding: SyncBinding, instance: UUID,
                               save: @Sendable () throws -> Void) throws {
        try gate.locked { state in
            guard let saved = try accountSession(), saved.id == instance, saved.phase == .active
            else { throw ReplicationError.invalidated }
            try save()
            guard state.coordinator === lease, state.binding === binding, binding.valid(), state.membershipVerified
            else { throw ReplicationError.invalidated }
        }
    }

    /// Only membership discovery may use a proposed (still anonymous)
    /// destination. Recheck it both at dispatch and at final promotion.
    package func startInitialMembership<T: Sendable>(
        _ lease: AccountLease, _ binding: SyncBinding, _ start: () throws -> T
    ) throws -> T {
        try gate.locked { state in
            guard state.coordinator === lease, state.binding === binding, binding.valid(),
                  try initialDestination(binding.space.owner) == binding.space else { throw ReplicationError.invalidated }
            try Task.checkCancellation()
            return try start()
        }
    }

    /// Correlate the Keychain item and SQLite session only after membership.
    /// Serialize cleanup of a failed save with successor claims as well.
    package func confirmMembership(
        _ lease: AccountLease, _ candidate: AccountCandidate,
        save: @Sendable () throws -> Void, promote: @Sendable () throws -> Void,
        remove: @Sendable () throws -> Void
    ) throws {
        let binding = candidate.binding
        try gate.locked { state in
            guard state.coordinator === lease, state.binding === binding, binding.valid()
            else { throw ReplicationError.invalidated }
            var saved = false
            do {
                try database.transaction {
                    try Task.checkCancellation()
                    try checkLifecycleReady()
                    if candidate.initial {
                        guard try initialDestination(binding.space.owner) == binding.space else {
                            throw ReplicationError.invalidated
                        }
                        try database.execute("""
                            UPDATE shown_space SET owner = ?, space = 'local', generation = generation + 1,
                                version = version + 1
                            """, [.text(binding.space.owner.namespace)])
                    }
                    guard try shownSpace() == binding.space else { throw ReplicationError.invalidated }
                    if let newInstance = candidate.newInstance {
                        try database.execute("""
                            INSERT INTO account_session(singleton, instance, phase) VALUES (1, ?, 'active')
                            ON CONFLICT(singleton) DO UPDATE SET instance = excluded.instance, phase = excluded.phase
                            """, [.text(newInstance.uuidString)])
                        try save()
                        saved = true
                    }
                    try promote()
                }
            } catch {
                if saved { try? remove() }
                throw error
            }
            state.membershipVerified = true
        }
    }

    /// A server denial cannot be cancelled. Invalidate the in-process grant
    /// first and attempt both durable barriers even if one fails.
    package func denyAccount(_ lease: AccountLease, binding: SyncBinding?, remove: @Sendable () throws -> Void) throws {
        try gate.locked { state in
            guard state.coordinator === lease, state.binding === binding else { throw ReplicationError.invalidated }
            state.invalidate()
            restoreSession = nil
            state.coordinator = lease
            do {
                try database.transaction(persistRemoval: true) {
                    guard try accountSession()?.phase == .active else { throw ReplicationError.invalidated }
                    try database.execute("UPDATE account_session SET phase = 'denied'")
                }
            } catch {
                try? remove()
                throw error
            }
            try remove()
        }
    }

    /// Commit the lock before the sign-out request can leave the device.
    package func beginSignOut(_ lease: AccountLease, discardUnsent: Bool) throws -> AccountSession {
        try gate.locked { state in
            guard state.coordinator === lease else { throw ReplicationError.invalidated }
            let pending = try database.transaction {
                guard let saved = try accountSession(), saved.phase == .active else {
                    throw ReplicationError.invalidated
                }
                try checkLifecycleReady()
                if !discardUnsent {
                    guard try database.integer("""
                        SELECT count(*) FROM records WHERE owner <> 'anonymous'
                            AND (pending IS NOT NULL OR refused IS NOT NULL)
                        """) == 0 else { throw LifecycleError.unsentChanges }
                    guard try database.integer("SELECT count(*) FROM active_session WHERE owner <> 'anonymous'") == 0
                    else { throw LifecycleError.activeWorkout }
                }
                try database.execute("UPDATE account_session SET phase = 'signOut'")
                return AccountSession(id: saved.id, phase: .signOut, space: saved.space)
            }
            state.invalidate()
            state.coordinator = lease
            restoreSession = nil
            return pending
        }
    }

    /// What removing this installation's account data would lose. Counts
    /// every owner that isn't anonymous, as completeSignOut does.
    package func accountLosses(_ lease: AccountLease) throws -> (changes: Int, activeWorkout: Bool) {
        try gate.locked { state in
            guard state.coordinator === lease else { throw ReplicationError.invalidated }
            return (Int(try database.integer("""
                SELECT count(*) FROM records WHERE owner <> 'anonymous'
                    AND (pending IS NOT NULL OR refused IS NOT NULL)
                """)), try database.integer("SELECT count(*) FROM active_session WHERE owner <> 'anonymous'") != 0)
        }
    }

    /// Confirmed removal without the owner's session. Commit 'clearing'
    /// before anything is removed, so a killed app finishes it on relaunch,
    /// offline too. completeSignOut does the rest.
    package func abandonAccount(_ lease: AccountLease) throws -> AccountSession {
        try gate.locked { state in
            guard state.coordinator === lease else { throw ReplicationError.invalidated }
            let clearing = try database.transaction(persistRemoval: true) {
                guard let saved = try accountSession() else { throw ReplicationError.invalidated }
                try database.execute("UPDATE account_session SET phase = 'clearing'")
                // An unanswered decision ends here. One still waiting while
                // clearing means the server confirmed the deletion.
                if saved.phase != .clearing { try database.execute("DELETE FROM lifecycle_pending") }
                return AccountSession(id: saved.id, phase: .clearing, space: saved.space)
            }
            state.invalidate()
            state.coordinator = lease
            restoreSession = nil
            return clearing
        }
    }

    /// Persist the acknowledgement before removing credentials. Reopening
    /// 'clearing' retries only local cleanup, even after a failed SQLite wipe.
    package func completeSignOut(_ lease: AccountLease, instance: UUID, remove: @Sendable () throws -> Void) throws {
        let version = try gate.locked { state in
            guard state.coordinator === lease else { throw ReplicationError.invalidated }
            try database.transaction(persistRemoval: true) {
                guard let saved = try accountSession(), saved.id == instance,
                      saved.phase == .signOut || saved.phase == .clearing else { throw ReplicationError.invalidated }
                try database.execute("UPDATE account_session SET phase = 'clearing'")
            }
            try remove()
            let result = try database.transaction {
                try forgetAccounts()
                // A confirmed account deletion is still recorded here.
                try database.execute("DELETE FROM lifecycle_pending")
                try database.execute("DELETE FROM account_session")
                try database.execute("""
                    UPDATE shown_space SET owner = 'anonymous', space = 'local',
                        generation = generation + 1, version = version + 1
                    """)
                return try database.integer("SELECT version FROM shown_space")
            }
            gate.unrecordedRemoval = nil
            state.invalidate()
            state.coordinator = lease
            return result
        }
        didCommit(version)
    }
}
