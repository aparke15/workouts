import Foundation
import WorkoutDomain

public struct ProgramDeletion: Sendable {
    fileprivate let source: UUID
    fileprivate let space: ShownSpace
    fileprivate let row: RecordValue
    public var id: RecordKey { row.id }
}

public enum ProgramRecoveryAction: Sendable {
    case delete(RecordKey, confirmed: Bool)
    case undo(ProgramDeletion)
    case restore(RecordKey)
}

extension StoreCommand {
    // Check the original program key, including non-string SQLite keys.
    // Do not limit this to current exercises, visible plans or latest logs.
    // The program_records index lets EXISTS stop at the first trained row.
    func recoveryRows() throws -> ([RecordValue], Set<RecordKey>, [RecordValue]) {
        try checkReadable()
        let rows = try db.rows("""
            SELECT p.payload, EXISTS (
                SELECT 1 FROM records r
                WHERE r.owner = p.owner AND r.space = p.space AND r.program_id = p.id
                    AND r.deleted_at IS NULL AND r.kind IN ('workouts', 'setLogs')
                    AND (r.kind = 'workouts' OR EXISTS (
                        SELECT 1 FROM json_each(r.payload) WHERE key = 'done' AND type = 'true'
                    ))
            )
            FROM records p WHERE p.owner = ? AND p.space = ? AND p.kind = 'programs'
            """, space.bindings) { row in
                try Task.checkCancellation()
                return (try RecordValue(json: row.blob(0)), row.integer(1) != 0)
            }
        var live = [RecordValue](), trained = Set<RecordKey>(), deleted = [RecordValue]()
        for (row, hasTraining) in rows {
            if !row.has("deletedAt") { live.append(row) }
            guard hasTraining, row.id != SlotID.oneOffs, row["draft"] != true, row["isTemplate"] != true else { continue }
            trained.insert(row.id)
            if row.has("deletedAt"), var fields = row.fields {
                // Account purges and imports can contain bare deletion markers.
                fields["deletedAt"] = nil
                if RecordKind.programs.isValid(.object(fields)) { deleted.append(row) }
            }
        }
        deleted.sort {
            let a = $0["deletedAt"].number ?? 0, b = $1["deletedAt"].number ?? 0
            return a == b ? $0.id < $1.id : a > b
        }
        return (live, trained, deleted)
    }

    /// Undo depends only on the deleted program's own row. A sync or another
    /// edit can publish a new revision while the offer is still on screen.
    public func canUndo(_ deletion: ProgramDeletion) throws -> Bool {
        guard deletion.source == db.connectionID, deletion.space == space,
              let current = try record(.programs, key: deletion.id) else { return false }
        return try RecordValue(json: Data(current.payload.utf8)) == deletion.row
    }

    /// Only the program changes. Its durable state still belongs to its
    /// original ID and the normal lineup rules decide winners on recovery.
    public func recoverProgram(_ action: ProgramRecoveryAction, reviewing review: ProgramLineup,
                               _ stamp: TrainingWrite) throws -> TrainingSnapshot {
        try checkTrainingSpace()
        try checkMayEdit()
        if case .undo = action {
            // The reviewed lineup may predate a sync (see canUndo).
            try checkSetup(programLineup())
        } else {
            try checkSetup(review)
        }
        guard snapshotRevision == version - 1 else { throw ProgramScheduleError.stale }
        let row: RecordValue
        let deleting: Bool
        switch action {
        case .delete(let id, let confirmed):
            guard review.schedule.entry(id) != nil, let current = try liveRows(.programs, program: id).first
            else { throw ProgramScheduleError.stale }
            guard confirmed || !review.hasTraining(id) else { throw ProgramScheduleError.needsConfirmation }
            row = current
            deleting = true
        case .restore(let id):
            guard let recent = review.recentlyDeleted(at: stamp.at).first(where: { $0.id == id })
            else { throw ProgramScheduleError.stale }
            row = recent
            deleting = false
        case .undo(let receipt):
            guard try canUndo(receipt) else { throw ProgramScheduleError.stale }
            row = receipt.row
            deleting = false
        }
        guard let current = try record(.programs, key: row.id),
              try RecordValue(json: Data(current.payload.utf8)) == row,
              var fields = row.fields else { throw ProgramScheduleError.stale }
        // Keep the deletion date on the real clock. Advance only the merge
        // version past an imported fractional or clock-ahead timestamp.
        fields["deletedAt"] = deleting ? stamp.time : nil
        fields["updatedAt"] = stamp.draftEdit.version(after: row["updatedAt"])
        let updated = RecordValue.object(fields)
        try write(.programs, updated)
        try checkDraftBackup(stamp)
        var result = try trainingSnapshot()
        if deleting {
            result.deletion = ProgramDeletion(source: db.connectionID, space: space, row: updated)
        }
        return result
    }
}
