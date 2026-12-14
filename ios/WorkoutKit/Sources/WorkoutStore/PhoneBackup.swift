import Foundation
import WorkoutDomain

public enum PhoneBackupError: Error, Equatable {
    case loading, unsupportedDestination, fileTooLarge
}

extension StoreCommand {
    func checkPhoneDestination() throws {
        guard space.owner == .anonymous, space.id == ShownSpace.local.id else {
            throw PhoneBackupError.unsupportedDestination
        }
        guard try db.integer("SELECT count(*) FROM loading WHERE owner = ? AND space = ?", space.bindings) == 0
        else { throw PhoneBackupError.loading }
    }

    /// One committed view of both record sets. Only payloads leave SQLite.
    func phoneRows() throws -> [RecordKind: [RecordValue]] {
        let rows = try db.rows("""
            SELECT kind, payload FROM records WHERE owner = ? AND
                ((record_set = 'space' AND space = ?) OR record_set = 'account')
            """, space.bindings) { row -> (RecordKind, RecordValue) in
                try Task.checkCancellation()
                guard let kind = row.text(0).flatMap(RecordKind.init(rawValue:)), let text = row.text(1)
                else { throw StoreError.invalidRecord }
                let value = try RecordValue(json: Data(text.utf8))
                guard kind.isValid(value) else { throw StoreError.invalidRecord }
                return (kind, value)
            }
        return Dictionary(grouping: rows, by: { $0.0 }).mapValues { $0.map(\.1) }
    }
}

extension WorkoutStore {
    public func exportPhoneBackup(in space: ShownSpace, at: Int64) throws -> Data {
        let rows = try command(in: space) { tx in
            try tx.checkPhoneDestination()
            return try tx.phoneRows()
        }
        let data = try BackupRules.phoneSnapshot(rows, at: at).jsonData()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        return data
    }
}
