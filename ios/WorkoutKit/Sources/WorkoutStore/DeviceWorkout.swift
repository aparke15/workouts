import Foundation
import WorkoutDomain

/// Only rewrite IDs known to the copy. The device-local snapshots below
/// must never be able to undo or reconcile a set in the account original.
struct CopyMapping {
    let program: RecordKey
    let keys: [RecordKey: RecordKey]

    func key(_ original: RecordKey) throws -> RecordKey {
        guard let copy = keys[original] else { throw ProgramFileError.collision }
        return copy
    }

    func rewrite(_ row: RecordValue, _ kind: RecordKind) throws -> RecordValue {
        guard var fields = row.fields else { throw StoreError.invalidRecord }
        for field in ["id", "programId"] + kind.references.map(\.0) {
            if let old = row[field].key { fields[field] = .stringUnits(try key(old)) }
        }
        return .object(fields)
    }

    func payload(_ text: String?, _ kind: RecordKind) throws -> Value {
        guard let text else { return .null }
        let row = try rewrite(RecordValue(json: Data(text.utf8)), kind)
        return .text(String(decoding: try row.jsonData(), as: UTF8.self))
    }
}

extension StoreCommand {
    func moveSession(_ session: WorkoutSession, to mapping: CopyMapping) throws {
        var current = session
        var moved = try WorkoutSession(programId: mapping.program.requireString(),
                                       dayId: mapping.key(RecordKey(session.dayId)).requireString(),
                                       week: session.week, startedAt: session.startedAt)
        moved.revision = version
        moved.pausedAt = session.pausedAt
        moved.pausedMs = session.pausedMs
        moved.rest = session.rest
        moved.interval = try session.interval?.copied(using: mapping)
        moved.nextExerciseId = session.nextExerciseId.flatMap { mapping.keys[RecordKey($0)]?.string }
        for (id, ticks) in session.warmupTicks ?? [:] {
            if let key = mapping.keys[RecordKey(id)]?.string {
                if moved.warmupTicks == nil { moved.warmupTicks = [:] }
                moved.warmupTicks?[key] = ticks
            }
        }
        if let drops = session.addedDrops {
            let plans = try liveRows(.setPlans, program: RecordKey(session.programId))
            moved.addedDrops = try plans.filter { drops.contains(WorkoutSession.DropSlot($0)) }
                .map { try WorkoutSession.DropSlot(mapping.rewrite($0, .setPlans)) }
        }
        if let undo = try currentUndo(&current), var fields = undo.fields {
            fields["log"] = try mapping.rewrite(undo["log"], .setLogs)
            for field in ["plans", "after"] {
                if let rows = undo[field].elements {
                    fields[field] = .array(try rows.map { try mapping.rewrite($0, .setPlans) })
                }
            }
            if let next = undo["nextExerciseId"].key {
                fields["nextExerciseId"] = mapping.keys[next].map(RecordValue.stringUnits)
            }
            try removeUndo(current.undoSequence)
            try saveUndo(RecordValue.object(fields).jsonData())
            moved.undoSequence = version
            if current.undoingType { moved.typeEditSequence = version }
        }
        try setActiveSession(JSONEncoder().encode(moved))
    }

    /// Swaps and give-backs may have been entered while the first load was
    /// paused. Move their dependencies before deleting the original rows,
    /// whose cleanup triggers would otherwise discard them.
    func moveWorkoutMetadata(from old: RecordKey, to mapping: CopyMapping) throws {
        let scope = space.bindings + [old.binding]
        try db.execute("""
            INSERT INTO sync_regeneration(owner, space, program_id, editing_week)
            SELECT owner, space, ?, editing_week FROM sync_regeneration
            WHERE owner = ? AND space = ? AND program_id = ?
            """, [mapping.program.binding] + scope)
        let swaps = try db.rows("""
            SELECT replacement, typeof(replacement), source, deletion, rowid, 0 FROM workout_swap_slots
            WHERE owner = ? AND space = ? AND program_id = ?
            UNION ALL
            SELECT replacement, typeof(replacement), source, NULL, rowid, 1 FROM sync_swapped_plans
            WHERE owner = ? AND space = ? AND program_id = ?
            """, scope + scope) { row in
                (try row.recordKey(), try RecordValue(json: row.blob(2)), row.text(3), row.integer(4), row.integer(5))
            }
        for (replacement, source, deletion, rowID, deferred) in swaps {
            try Task.checkCancellation()
            let plan = try mapping.rewrite(source, .setPlans)
            guard let giver = plan["exerciseId"].key else { throw StoreError.invalidRecord }
            var values: [Value] = [mapping.program.binding, try mapping.key(replacement).binding,
                                   giver.binding, plan.id.binding, .text(String(decoding: try plan.jsonData(), as: UTF8.self))]
            if deferred == 1 {
                try db.execute("""
                    UPDATE sync_swapped_plans SET program_id = ?, replacement = ?, giver = ?, plan_id = ?, source = ?
                    WHERE rowid = ?
                    """, values + [.integer(rowID)])
            } else {
                values.append(try mapping.payload(deletion, .setPlans))
                try db.execute("""
                    UPDATE workout_swap_slots SET program_id = ?, replacement = ?, giver = ?, plan_id = ?,
                        source = ?, deletion = ? WHERE rowid = ?
                    """, values + [.integer(rowID)])
            }
        }
        let returns = try db.rows("""
            SELECT rowid, draft, deletion, local_log FROM sync_returned_plans
            WHERE owner = ? AND space = ? AND program_id = ?
            """, scope) { ($0.integer(0), try RecordValue(json: $0.blob(1)), $0.text(2), $0.text(3)) }
        for (rowID, draft, deletion, log) in returns {
            let plan = try mapping.rewrite(draft, .setPlans)
            try db.execute("""
                UPDATE sync_returned_plans SET program_id = ?, plan_id = ?, draft = ?, deletion = ?, local_log = ?
                WHERE rowid = ?
                """, [mapping.program.binding, plan.id.binding, .text(String(decoding: try plan.jsonData(), as: UTF8.self)),
                      try mapping.payload(deletion, .setPlans), try mapping.payload(log, .setLogs), .integer(rowID)])
        }
        try db.execute("DELETE FROM sync_regeneration WHERE owner = ? AND space = ? AND program_id = ?", scope)
    }
}
