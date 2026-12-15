import Foundation
import WorkoutDomain

extension StoreCommand {
    func programRows(_ kind: RecordKind, program: RecordKey, includeDeleted: Bool = false) throws -> [RecordValue] {
        try checkReadable()
        return try db.rows("""
            SELECT payload FROM records
            WHERE owner = ? AND space = ? AND program_id = ? AND kind = ? AND (? OR deleted_at IS NULL)
            """, space.bindings + [program.binding, .text(kind.rawValue),
                                   .integer(includeDeleted ? 1 : 0)]) { row in
                guard let payload = row.text(0) else { throw StoreError.invalidRecord }
                let value = try RecordValue(json: Data(payload.utf8))
                guard kind.isValid(value) else { throw StoreError.invalidRecord }
                return value
            }.sorted { $0.id < $1.id }
    }

    func liveRows(_ kind: RecordKind, program: RecordKey) throws -> [RecordValue] {
        try programRows(kind, program: program)
    }

    public func trainingProgram(_ id: RecordKey) throws -> TrainingProgram {
        try trainingProgram(id, projectingReturns: true)
    }

    func trainingProgram(_ id: RecordKey, projectingReturns: Bool) throws -> TrainingProgram {
        guard let program = try liveRows(.programs, program: id).first else { throw StoreError.invalidRecord }
        let logs = try liveRows(.setLogs, program: id)
        var hidden = try swappedPlans(id)
        if !hidden.isEmpty { hidden.subtract(logs.compactMap { $0["setPlanId"].key }) }
        var plans = try liveRows(.setPlans, program: id)
        if projectingReturns { try includeUnresolvedReturns(id, plans: &plans, logs: logs) }
        return try TrainingProgram(program: program, days: liveRows(.days, program: id),
                                   exercises: liveRows(.exercises, program: id),
                                   plans: plans.filter { !hidden.contains($0.id) },
                                   logs: logs)
    }
}

extension StoreCommand {
    func activeProgramID() throws -> RecordKey? {
        // Web deletion leaves the state behind. Rank only programs that
        // entriesOf would show, and compare tied IDs as UTF-16, since SQLite
        // orders every BLOB after every TEXT regardless of its contents.
        try checkReadable()
        return try db.rows("""
            SELECT payload FROM (
                SELECT s.payload, rank() OVER (ORDER BY s.updated_at DESC) AS position
                FROM records AS s JOIN records AS p
                    ON p.owner = s.owner AND p.space = s.space AND p.id = s.program_id
                WHERE s.owner = ? AND s.space = ? AND s.kind = 'programStates'
                    AND s.deleted_at IS NULL AND json_extract(s.payload, '$.status') = 'active'
                    AND p.kind = 'programs' AND p.deleted_at IS NULL AND p.id <> ?
                    AND NOT json_extract(p.payload, '$.isTemplate')
                    AND NOT ifnull(json_extract(p.payload, '$.draft'), 0)
            ) WHERE position = 1
            """, space.bindings + [SlotID.oneOffs.binding]) { row in
                guard let text = row.text(0), let id = try RecordValue(json: Data(text.utf8))["programId"].key
                else { throw StoreError.invalidRecord }
                return id
            }.max()
    }

    // Training progress omits logs of absent exercises and other programs.
    // Every live reference in this space protects its original plan.
    func liveLogPlanIDs() throws -> Set<RecordKey> {
        try checkReadable()
        let references = try db.rows("""
            SELECT payload FROM records WHERE owner = ? AND space = ?
                AND kind = 'setLogs' AND deleted_at IS NULL
            """, space.bindings) { row -> RecordKey in
                try Task.checkCancellation()
                guard let text = row.text(0), let id = try RecordValue(json: Data(text.utf8))["setPlanId"].key
                else { throw StoreError.invalidRecord }
                return id
            }
        return Set(references)
    }
}
