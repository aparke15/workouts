import Foundation
import WorkoutDomain

package enum ReplicationError: Error, Equatable {
    case invalidScope, busy, invalidated, loading, staleCursor, invalidResponse
    /// Finish or discard the current workout on this device, then retry.
    case activeWorkoutConflict
}

/// One writer owns the pass across suspensions. Identity is independent of the
/// data version so a local edit during a request can still commit.
package final class ReplicationPass: Sendable {
    package let space: ShownSpace
    package let set: RecordSet

    let run: SyncGate.Run

    fileprivate init(space: ShownSpace, set: RecordSet, run: SyncGate.Run) {
        self.space = space
        self.set = set
        self.run = run
    }

    package func spacePass() throws -> ReplicationPass {
        guard space.id != ShownSpace.local.id else { throw ReplicationError.invalidScope }
        return ReplicationPass(space: space, set: .space, run: run)
    }
}

extension WorkoutStore {
    package func withReplication<T: Sendable>(
        in space: ShownSpace, set: RecordSet, binding: SyncBinding? = nil, transition: Bool = false,
        _ body: @Sendable (isolated WorkoutStore, ReplicationPass) async throws -> T
    ) async throws -> T {
        guard case .account(let account) = space.owner, !account.isEmpty, !space.id.isEmpty,
              set == .account || space.id != ShownSpace.local.id else { throw ReplicationError.invalidScope }
        try Task.checkCancellation()
        let run = SyncGate.Run(transition: transition)
        try gate.locked { state in
            if let binding {
                guard state.binding === binding, binding.valid(), binding.space == space else { throw ReplicationError.invalidated }
            } else {
                try requireUnmanaged()
                guard state.binding == nil else { throw ReplicationError.invalidated }
            }
            guard try shownSpace() == space else { throw StoreError.wrongSpace }
            if !transition {
                try checkLifecycleReady()
                if try database.integer("SELECT count(*) FROM restored_programs WHERE owner = ? AND space = ?",
                                        space.bindings) != 0 { throw LifecycleError.incompatibleRestore }
            }
            // A transition may supersede a paused sync, never another
            // transition. An old defer cannot release the new owner's slot.
            if let active = state.run, !transition || active.transition { throw ReplicationError.busy }
            state.run = run
        }
        defer { gate.locked { state in if state.run === run { state.run = nil } } }
        return try await body(self, ReplicationPass(space: space, set: set, run: run))
    }

    package func replicationCommand<T: Sendable>(
        _ pass: ReplicationPass, loading: FirstLoad? = nil, _ body: @Sendable (borrowing StoreCommand) throws -> T
    ) throws -> T {
        try gate.locked { state in
            try state.check(pass)
            return try checkedCommand(pass, binding: state.binding, loading: loading, body)
        }
    }

    package func startRequest<T: Sendable>(
        _ pass: ReplicationPass, loading: FirstLoad?, _ start: () throws -> T
    ) throws -> T {
        try gate.locked { state in
            try state.check(pass)
            try checkedCommand(pass, binding: state.binding, loading: loading) { _ in }
            try Task.checkCancellation()
            return try start()
        }
    }

    private func checkedCommand<T: Sendable>(
        _ pass: ReplicationPass, binding: SyncBinding?, loading: FirstLoad?, _ body: @Sendable (borrowing StoreCommand) throws -> T
    ) throws -> T {
        let outcome: Result<T, ReplicationError> = try authorizedCommand(in: pass.space, binding: binding) { tx in
            guard pass.set == .space else { return .success(try body(tx)) }
            if let loading {
                guard let current = tx.loading, current.id != nil, current.id == loading.id,
                      current.staged == loading.staged else { throw ReplicationError.invalidated }
                // Only a matching first-load pass may see and settle partial data.
                let writer = StoreCommand(db: tx.db, space: tx.space, version: tx.version, loading: nil, receiving: current)
                return try writer.withWorkoutProtection(body)
            }
            guard tx.loading == nil else { throw ReplicationError.loading }
            return try tx.withWorkoutProtection(body)
        }
        // Publish the recoverable conflict only after its scoped work is durable.
        return try outcome.get()
    }
}

extension StoreCommand {
    // Keep the workout usable while rejecting a whole page, push batch or
    // staged settlement. Commit just the obligation to reconcile this program
    // before a finish/discard can publish goals derived from the old copy.
    fileprivate func withWorkoutProtection<T>(
        _ body: (borrowing StoreCommand) throws -> T
    ) throws -> Result<T, ReplicationError> {
        guard let original = try session() else { return .success(try body(self)) }
        try db.execute("SAVEPOINT active_workout")
        let before = db.changes
        let result = try body(self)
        if db.changes != before {
            // Keeping both versions moves the running workout to the phone’s
            // copy. Check that destination, never the account’s old IDs.
            var session = try self.session() ?? original
            let program = RecordKey(session.programId)
            guard try canRegenerate(program),
                  let day = try record(.days, id: session.dayId), day.deletedAt == nil,
                  try RecordValue(json: Data(day.payload.utf8))["programId"].key == program
            else {
                try db.execute("ROLLBACK TO active_workout")
                try db.execute("RELEASE active_workout")
                try scheduleRegeneration(RecordKey(original.programId))
                return .failure(.activeWorkoutConflict)
            }
            _ = try currentUndo(&session)
        }
        try db.execute("RELEASE active_workout")
        return .success(result)
    }

    /// Snapshot keys only. Each batch reads the current payload and pending
    /// version immediately before dispatch, including any edits to later keys.
    package func pendingKeys(_ kind: RecordKind) throws -> [RecordKey] {
        try checkReadable(kind.set)
        return try db.rows("""
            SELECT id, typeof(id) FROM records WHERE owner = ? AND record_set = ?
                AND ifnull(space, '') = ifnull(?, '') AND kind = ? AND pending IS NOT NULL
            """, space.scope(kind.set) + [.text(kind.rawValue)]) { row -> RecordKey in
                try Task.checkCancellation()
                return try row.recordKey()
            }.sorted()
    }

    // Only actual replacements enqueue work. Include the old parent for
    // moves and parentless deletions. First load already settles all programs.
    /// `merged`: a combination of ours and theirs (GoalMerge) that nobody else has yet, so it goes up.
    package func acceptRemote(_ kind: RecordKind, data: RecordValue, replacing old: StoredRecord?,
                              merged: Bool = false) throws {
        try acceptRemote(kind, data: data, merged: merged)
        guard receiving == nil, kind.set == .space, kind != .workouts else { return }
        let before = try old.map { try RecordValue(json: Data($0.payload.utf8)) }
        // Goals the app worked out are the same on every phone. One set by
        // hand can carry on into later weeks, which are worked out from it.
        if kind == .setPlans, GoalMerge.sameGoal(before ?? .null, data) { return }
        let parent = kind.program(of: data)
        if let parent { try scheduleRegeneration(parent) }
        if let previous = before.flatMap(kind.program), previous != parent { try scheduleRegeneration(previous) }
    }

    func acceptRemote(_ kind: RecordKind, data: RecordValue, merged: Bool = false) throws {
        try checkReplicationWrite(kind.set)
        guard kind.isValid(data) else { throw StoreError.invalidRecord }
        if kind == .setPlans {
            // A permission reset may replay the exact old source. Only
            // that version is subject to the unacknowledged deletion.
            let key = space.bindings + [data.id.binding]
            // A push winner can arrive after the queue has drained.
            // Reconcile it at the next terminal page, before releasing
            // the exact local log attached to the defeated plan.
            try db.execute("""
                INSERT INTO sync_regeneration(owner, space, program_id, editing_week)
                SELECT owner, space, program_id, json_extract(draft, '$.week') FROM sync_returned_plans
                WHERE owner = ? AND space = ? AND plan_id = ?
                ON CONFLICT(owner, space, program_id) DO UPDATE SET editing_week = excluded.editing_week
                    WHERE editing_week IS NULL OR excluded.editing_week < editing_week
                """, key)
            let swaps = try db.rows("""
                SELECT rowid, source FROM sync_swapped_plans WHERE owner = ? AND space = ? AND plan_id = ?
                """, key) { ($0.integer(0), $0.blob(1)) }
            for (id, source) in swaps where try RecordValue(json: source) != data {
                try db.execute("DELETE FROM sync_swapped_plans WHERE rowid = ?", [.integer(id)])
            }
        }
        let payload = String(decoding: try data.jsonData(), as: UTF8.self)
        try replace(kind, payload: payload, value: Payload(payload), pending: merged ? version : nil)
    }
}

extension StoreCommand {
    /// Only when the coordinator explicitly supplies a writable subset. As
    /// on web, force a pull from zero if any disallowed local edits are removed.
    package func dropUnwritable(_ set: RecordSet, kinds: [RecordKind]) throws {
        try checkReplicationWrite(set)
        var reset = false
        for kind in kinds {
            guard kind.set == set else { throw StoreError.invalidRecord }
            if kind == .setPlans {
                // The forced replay can consist entirely of unchanged rows.
                // Dropping the last open plans can advance currentWeek.
                // Retain the earliest live week even if a previous drain
                // succeeded and only its subsequent push failed.
                try db.execute("""
                    INSERT INTO sync_regeneration(owner, space, program_id, editing_week)
                    SELECT owner, space, program_id, min(CASE WHEN deleted_at IS NULL
                        AND json_type(payload, '$.week') = 'integer' AND json_extract(payload, '$.week') > 0
                        THEN json_extract(payload, '$.week') END)
                    FROM records WHERE owner = ? AND space = ? AND kind = 'setPlans'
                        AND pending IS NOT NULL AND program_id IS NOT NULL
                    GROUP BY owner, space, program_id
                    ON CONFLICT(owner, space, program_id) DO UPDATE SET editing_week = excluded.editing_week
                        WHERE editing_week IS NULL OR excluded.editing_week < editing_week
                    """, space.bindings)
            }
            let before = db.changes
            try db.execute("""
                DELETE FROM records WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '')
                    AND kind = ? AND pending IS NOT NULL
                """, space.scope(set) + [.text(kind.rawValue)])
            if db.changes != before { reset = true }
        }
        if reset {
            try db.execute("""
                DELETE FROM cursors WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '')
                """, space.scope(set))
        }
    }
}

extension Row {
    // For queries selecting an ID and typeof(ID) as their first two columns.
    func recordKey() throws -> RecordKey { try recordKey(at: 0) }

    /// The ID in one column and its typeof in the next.
    func recordKey(at column: Int32) throws -> RecordKey {
        if self.text(column + 1) == "blob" {
            // RecordKey.binding stores unpaired UTF-16 in big-endian order.
            let bytes = self.blob(column)
            guard bytes.count.isMultiple(of: 2) else { throw StoreError.invalidRecord }
            return RecordKey(utf16: stride(from: 0, to: bytes.count, by: 2).map {
                (UInt16(bytes[$0]) << 8) | UInt16(bytes[$0 + 1])
            })
        }
        guard let text = self.text(column) else { throw StoreError.invalidRecord }
        return RecordKey(text)
    }
}
