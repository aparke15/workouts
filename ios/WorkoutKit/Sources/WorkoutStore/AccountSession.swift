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
                    try database.execute("INSERT INTO account_session VALUES (1, ?, 'denied')",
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

    package func confirmMembership(_ lease: AccountLease, _ binding: SyncBinding) throws {
        try gate.locked { state in
            guard state.coordinator === lease, state.binding === binding, binding.valid(),
                  try shownSpace() == binding.space else { throw ReplicationError.invalidated }
            try Task.checkCancellation()
            state.membershipVerified = true
        }
    }

    package func suspendAccount(_ lease: AccountLease, _ binding: SyncBinding) throws {
        try gate.locked { state in
            guard state.coordinator === lease, state.binding === binding else { throw ReplicationError.invalidated }
            state.invalidate()
            state.coordinator = lease
        }
    }

    /// Persist before granting a binding. If the two stores disagree after a
    /// crash, neither a Keychain item alone nor a SQLite row grants access.
    package func authorizeAccount(
        _ lease: AccountLease, account: String, instance: UUID, valid: @escaping @Sendable () -> Bool,
        save: @Sendable () throws -> Void
    ) throws -> SyncBinding {
        try gate.locked { state in
            guard state.coordinator === lease, !account.isEmpty, valid() else { throw ReplicationError.invalidated }
            try Task.checkCancellation()
            let shown = try database.transaction {
                let from = try shownSpace()
                if let saved = try accountSession() {
                    guard saved.space.owner == .account(account),
                          saved.phase == .denied || saved.phase == .active
                    else { throw ReplicationError.invalidated }
                } else {
                    try checkLifecycleReady()
                    guard from.owner == .anonymous, try database.integer("SELECT count(*) FROM records") == 0,
                          try database.integer("SELECT count(*) FROM active_session") == 0
                    else { throw LifecycleError.incompatibleRestore }
                    try database.execute("""
                        UPDATE shown_space SET owner = ?, space = 'local', generation = generation + 1,
                            version = version + 1
                        """, [.text(ShownSpace.Owner.account(account).namespace)])
                }
                try database.execute("INSERT OR REPLACE INTO account_session VALUES (1, ?, 'active')",
                                     [.text(instance.uuidString)])
                try save()
                return try shownSpace()
            }
            state.invalidate()
            state.coordinator = lease
            let binding = SyncBinding(shown, valid: valid)
            state.binding = binding
            return binding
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
                try database.execute("DELETE FROM account_session")
                try database.execute("""
                    UPDATE shown_space SET owner = 'anonymous', space = 'local',
                        generation = generation + 1, version = version + 1
                    """)
                return try database.integer("SELECT version FROM shown_space")
            }
            state.invalidate()
            state.coordinator = lease
            return result
        }
        didCommit(version)
    }
}
