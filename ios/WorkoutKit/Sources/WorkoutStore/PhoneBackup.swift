import Foundation
import WorkoutDomain

public enum PhoneBackupError: Error, Equatable {
    case loading, workoutInProgress, unsupportedDestination, unsupportedSource, fileTooLarge, stalePreview
    case tooManyRows(RecordSet), rowsWouldBeSkipped(RecordValue)
}

extension StoreCommand {
    fileprivate func checkPhoneDestination() throws {
        guard space.owner == .anonymous, space.id == ShownSpace.local.id else {
            throw PhoneBackupError.unsupportedDestination
        }
        guard try db.integer("SELECT count(*) FROM loading WHERE owner = ? AND space = ?", space.bindings) == 0
        else { throw PhoneBackupError.loading }
    }

    // Reject an over-limit set before allocating and sorting its rows.
    func checkBackupRowCounts() throws {
        for (set, limit) in [(RecordSet.space, BackupRules.spaceRows), (.account, BackupRules.accountRows)] {
            let count = try db.integer("""
                SELECT count(*) FROM records WHERE owner = ? AND record_set = ? AND space IS ?
                """, space.scope(set))
            guard count <= limit else { throw PhoneBackupError.tooManyRows(set) }
        }
    }

    /// One committed view of both record sets. Only payloads leave SQLite.
    fileprivate func phoneRows() throws -> [RecordKind: [RecordValue]] {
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
    public func phoneBackupStatus(in space: ShownSpace) throws -> (pending: Int, refused: Int) {
        try command(in: space) { tx in
            try tx.checkBackupReady()
            guard let counts = try tx.db.first("""
                SELECT count(pending), count(refused) FROM records
                WHERE owner = ? AND (space = ? OR record_set = 'account')
                """, space.bindings, read: { (Int($0.integer(0)), Int($0.integer(1))) })
            else { throw StoreError.unusable }
            return counts
        }
    }

    public func exportPhoneBackup(in space: ShownSpace, at: Int64) throws -> Data {
        let rows = try command(in: space) { tx in
            try tx.checkBackupReady()
            try tx.checkBackupRowCounts()
            return try tx.phoneRows()
        }
        let data = try BackupRules.phoneSnapshot(rows, at: at).jsonData()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        // Check the exact bytes, including envelope nesting and the export
        // clock. A successful backup must restore without any parser skips.
        let parsed = try BackupRules().parse(RecordValue(json: data), now: at)
        let skipped = parsed["skipped"]
        guard skipped.fields?.values.allSatisfy({ $0.int == 0 }) == true else {
            throw PhoneBackupError.rowsWouldBeSkipped(skipped)
        }
        return data
    }
}

/// The reviewed file and plan cannot be substituted at confirmation. Discard
/// the preview to cancel. A new store instance always needs a new preview.
public struct PhoneRestorePreview: Sendable {
    public let destination: ShownSpace
    public let includeAccount: Bool
    public let source, exportedAt, skipped: RecordValue
    public let summary: [String]
    public let availableAccountRows: Int
    public var changes: Int { plan["put"].elements?.count ?? 0 }
    public var spaceCounts: RecordValue { plan["space"] }
    public var accountCounts: RecordValue { plan["account"] }
    fileprivate let store: WorkoutStore
    fileprivate let revision: Int64
    fileprivate let plan: RecordValue
}

extension WorkoutStore {
    public func previewPhoneRestore(
        _ data: Data, in space: ShownSpace, includeAccount: Bool, now: Int64
    ) throws -> PhoneRestorePreview {
        try Task.checkCancellation()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        let rules = BackupRules()
        let parsed = try rules.parse(RecordValue(json: data), now: now)
        let file = parsed["backup"]
        guard file["source"] == "phone", let sections = file["spaces"].elements, sections.count == 1,
              let section = sections.first, section["id"] == .null, section["personal"] == true,
              section["role"] == "trainer" else { throw PhoneBackupError.unsupportedSource }

        return try command(in: space) { tx in
            try tx.checkBackupReady()
            let local = try tx.phoneRows().mapValues { rows in
                Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            }
            let plan = rules.planRestore(section: section, account: includeAccount ? file["account"] : [:]) {
                local[$0]?[$1]
            }
            return PhoneRestorePreview(
                destination: space, includeAccount: includeAccount, source: file["source"],
                exportedAt: file["exportedAt"], skipped: parsed["skipped"], summary: rules.summarize(file),
                availableAccountRows: rules.rowCount(file["account"]), store: self, revision: tx.version - 1, plan: plan)
        }
    }

    /// Returns merged rows, excluding derived plan changes, like db.applyRestore.
    public func confirmPhoneRestore(_ preview: PhoneRestorePreview, _ stamp: TrainingWrite) throws -> Int {
        try confirmPhoneRestoreWithSnapshot(preview, stamp).merged
    }

    /// Read the next screen inside the same transaction. Failure to load it
    /// rolls back the merge. The caller sees the snapshot only after commit.
    public func confirmPhoneRestoreWithSnapshot(
        _ preview: PhoneRestorePreview, _ stamp: TrainingWrite
    ) throws -> (merged: Int, snapshot: TrainingSnapshot) {
        guard preview.store === self else { throw PhoneBackupError.stalePreview }
        return try command(in: preview.destination) { tx in
            try tx.checkBackupReady()
            guard preview.revision == tx.version - 1 else { throw PhoneBackupError.stalePreview }
            guard let puts = preview.plan["put"].elements, let programs = preview.plan["programs"].elements
            else { throw StoreError.invalidRecord }
            for put in puts {
                try Task.checkCancellation()
                guard let kind = put["kind"].text.flatMap(RecordKind.init(rawValue:)),
                      var fields = put["row"].fields else { throw StoreError.invalidRecord }
                // Replication state is always assigned by this transaction.
                for key in ["dirty", "pending", "refused"] { fields[key] = nil }
                try tx.write(kind, .object(fields))
            }
            var loggedSlots: Set<RecordKey>?
            for program in programs {
                try Task.checkCancellation()
                guard let id = program.key else { throw StoreError.invalidRecord }
                try tx.regenerateRestoredProgram(id, stamp, loggedSlots: &loggedSlots)
            }
            return (puts.count, try tx.trainingSnapshot())
        }
    }
}

extension StoreCommand {
    fileprivate func checkBackupReady() throws {
        try checkPhoneDestination()
        guard try activeSession() == nil else { throw PhoneBackupError.workoutInProgress }
    }

    // A backup may carry just a tombstone or a child of an absent program.
    // A live state supersedes the legacy endedAt flag (web effectiveState).
    fileprivate func regenerateRestoredProgram(
        _ id: RecordKey, _ stamp: TrainingWrite, loggedSlots: inout Set<RecordKey>?
    ) throws {
        guard let program = try liveRows(.programs, program: id).first else { return }
        if let state = try record(.programStates, key: id), state.deletedAt == nil {
            if try RecordValue(json: Data(state.payload.utf8))["status"] == "ended" { return }
        } else if program.has("endedAt") {
            return
        }
        for previous in try regenerate(id, stamp, loggedSlots: &loggedSlots) {
            // A deterministic slot must never replace another program's plan.
            if let owner = previous["programId"].key, owner != id { throw StoreError.invalidRecord }
            // The file clock may lead ours by up to an hour. Moving a changed
            // plan backwards makes the same file win again on every restore.
            guard let time = previous["updatedAt"].number, time > Double(stamp.at) else { continue }
            guard let stored = try record(.setPlans, key: previous.id),
                  var fields = try RecordValue(json: Data(stored.payload.utf8)).fields
            else { throw StoreError.invalidRecord }
            fields["updatedAt"] = previous["updatedAt"]
            try write(.setPlans, .object(fields))
        }
    }
}
