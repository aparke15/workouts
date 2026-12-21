import Foundation
import WorkoutDomain

extension StoreCommand {
    /// Every logged set on this phone as CSV text (Progress' "export every
    /// set (csv)" on web), or nil when nothing has been logged. Read only.
    public func exportSets(calendar: Calendar) throws -> String? {
        guard space.owner == .anonymous, space.id == ShownSpace.local.id else {
            throw PhoneBackupError.unsupportedDestination
        }
        guard try db.integer("SELECT count(*) FROM loading WHERE owner = ? AND space = ?", space.bindings) == 0
        else { throw PhoneBackupError.loading }
        // The web button shows only once a live program has a live log.
        let logs = try payloads(.setLogs)
        let programs = try payloads(.programs)
        let livePrograms = Set(programs.filter { !$0.has("deletedAt") }.map(\.id))
        guard logs.contains(where: { !$0.has("deletedAt") && livePrograms.contains($0["programId"].key ?? "") })
        else { return nil }
        return SetsCSV.make(programs: programs, days: try payloads(.days), exercises: try payloads(.exercises),
                            logs: logs, calendar: calendar)
    }

    private func payloads(_ kind: RecordKind) throws -> [RecordValue] {
        try db.rows("""
            SELECT payload FROM records WHERE owner = ? AND space = ? AND record_set = 'space' AND kind = ?
            """, space.bindings + [.text(kind.rawValue)]) { row in
                try Task.checkCancellation()
                return try RecordValue(json: row.blob(0))
            }
    }
}
