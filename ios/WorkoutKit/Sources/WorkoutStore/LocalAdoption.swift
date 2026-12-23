import Foundation

/// What a first sign-in would find on this iPhone, for the sign-in sheet.
public enum LocalTraining: Sendable, Equatable {
    /// Nothing to mention. Settings and deleted rows alone count as nothing.
    case empty
    /// Programs, history, timers or body weight that will move into the account.
    case moves
    /// Signing in closes training until the account is checked, so finish first.
    case activeWorkout
}

extension StoreCommand {
    /// Whether programs saved before sign-in still wait for the account's own
    /// space. A deleted program alone does not pick the space to open.
    package func hasLocalPrograms() throws -> Bool { try db.hasLocalPrograms() }
}

private extension Database {
    func hasLocalPrograms() throws -> Bool {
        try integer("""
            SELECT EXISTS(SELECT 1 FROM records WHERE owner = 'anonymous' AND record_set = 'space'
                AND kind = 'programs' AND deleted_at IS NULL)
            """) != 0
    }
}

extension WorkoutStore {
    package func localTraining() throws -> LocalTraining {
        guard try shownSpace().owner == .anonymous else { return .empty }
        if try database.integer("SELECT count(*) FROM active_session WHERE owner = 'anonymous'") != 0 {
            return .activeWorkout
        }
        return try database.integer("""
            SELECT EXISTS(SELECT 1 FROM records WHERE owner = 'anonymous'
                AND kind <> 'accountSettings' AND deleted_at IS NULL)
            """) != 0 ? .moves : .empty
    }

    /// Whether a first sign-in may start. Checked before any code or callback
    /// leaves the device, and again under the gate by prepareAccount and
    /// confirmMembership. Local rows never refuse it. They stay anonymous
    /// until adoptLocalData moves them.
    @discardableResult
    package func checkFirstSignIn() throws -> ShownSpace {
        try requireUnmanaged()
        try checkLifecycleReady()
        let from = try shownSpace()
        guard from.owner == .anonymous, from.generation < Int64.max,
              try database.integer("SELECT count(*) FROM records WHERE owner <> 'anonymous'") == 0,
              try database.integer("SELECT count(*) FROM active_session WHERE owner <> 'anonymous'") == 0
        else { throw LifecycleError.incompatibleRestore }
        guard try database.integer("SELECT count(*) FROM active_session") == 0
        else { throw LifecycleError.activeWorkout }
        return from
    }

    /// Move what was saved before sign-in into the account, inside the
    /// transaction that first shows one of its spaces (web spaceLifecycle.ts
    /// `settle`). Until that commits, every row is still the phone's own.
    /// Call before prepareFirstLoad: adopted programs make the first load a
    /// staged one, so the server's rows merge before anything is pushed.
    func adoptLocalData(into shown: ShownSpace, personal: Bool, version: Int64) throws {
        // Never publish someone's own programs to a trainer or a client.
        guard try personal || !database.hasLocalPrograms() else { throw LifecycleError.incompatibleRestore }
        let owner = Value.text(shown.owner.namespace)
        // The account keeps the settings it already has. For other account
        // rows the later edit wins, as on the server.
        try database.execute("""
            DELETE FROM records AS r WHERE r.owner = 'anonymous' AND r.record_set = 'account' AND EXISTS (
                SELECT 1 FROM records a WHERE a.owner = ? AND a.record_set = 'account'
                    AND a.kind = r.kind AND a.id = r.id
                    AND (a.updated_at >= r.updated_at OR (a.kind = 'accountSettings' AND a.deleted_at IS NULL)))
            """, [owner])
        try database.execute("""
            DELETE FROM records AS a WHERE a.owner = ? AND a.record_set = 'account' AND EXISTS (
                SELECT 1 FROM records r WHERE r.owner = 'anonymous' AND r.record_set = 'account'
                    AND r.kind = a.kind AND r.id = a.id)
            """, [owner])
        try database.execute("""
            UPDATE records SET owner = ?, pending = ?, refused = NULL
            WHERE owner = 'anonymous' AND record_set = 'account'
            """, [owner, .integer(version)])
        // One run per owner. A run already started in the account stays.
        try database.execute("UPDATE OR IGNORE standalone_runs SET owner = ? WHERE owner = 'anonymous'", [owner])
        guard personal else { return }
        // Deleted rows move too, so Recently deleted still has them.
        try database.execute("""
            UPDATE records SET owner = ?, space = ?, pending = ?, refused = NULL
            WHERE owner = 'anonymous' AND record_set = 'space'
            """, shown.bindings + [.integer(version)])
        // The baselines of a restored backup guard newer goals set on another
        // device while the first load merges (#109, #111).
        try database.execute("UPDATE restored_goals SET owner = ?, space = ? WHERE owner = 'anonymous'", shown.bindings)
        // Undo belongs to a workout, and none is active here.
        try database.execute("DELETE FROM undo WHERE owner = 'anonymous'")
    }
}
