import Foundation
import WorkoutDomain

extension StoreCommand {
    func programRows(_ kind: RecordKind, program: RecordKey, includeDeleted: Bool = false) throws -> [RecordValue] {
        try db.rows("""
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
        guard let program = try liveRows(.programs, program: id).first else { throw StoreError.invalidRecord }
        return try TrainingProgram(program: program, days: liveRows(.days, program: id),
                                   exercises: liveRows(.exercises, program: id),
                                   plans: liveRows(.setPlans, program: id), logs: liveRows(.setLogs, program: id))
    }
}

extension StoreCommand {
    func activeProgramID() throws -> RecordKey? {
        try db.first("""
            SELECT payload FROM records WHERE owner = ? AND space = ? AND kind = 'programStates'
            AND deleted_at IS NULL AND json_extract(payload, '$.status') = 'active'
            ORDER BY updated_at DESC, id DESC LIMIT 1
            """, space.bindings) { row in
                guard let text = row.text(0), let id = try RecordValue(json: Data(text.utf8))["programId"].key
                else { throw StoreError.invalidRecord }
                return id
            }
    }
}
