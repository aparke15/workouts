import Foundation
import WorkoutDomain

extension RecordValue {
    // Both native file formats reserve these top-level keys on import and export.
    // Replication preserves opaque web fields with the same names.
    func sanitizedFileRow() throws -> RecordValue {
        guard var fields else { throw StoreError.invalidRecord }
        for key in ["dirty", "pending", "refused"] { fields[key] = nil }
        return .object(fields)
    }
}

public enum PhoneBackupError: Error, Equatable {
    case loading, workoutInProgress, unsupportedDestination, unsupportedSource, fileTooLarge, stalePreview
    case tooManyRows(RecordSet), rowsWouldBeSkipped(RecordValue)
}

extension StoreCommand {
    func checkBackupReady() throws {
        guard space.owner == .anonymous, space.id == ShownSpace.local.id else {
            throw PhoneBackupError.unsupportedDestination
        }
        try checkRestoreReady()
    }

    func checkRestoreReady() throws {
        guard try db.integer("SELECT count(*) FROM loading WHERE owner = ? AND space = ?", space.bindings) == 0
        else { throw PhoneBackupError.loading }
        guard try activeSession() == nil else { throw PhoneBackupError.workoutInProgress }
    }

    // Reject an over-limit set before allocating and sorting its rows.
    @discardableResult
    func checkBackupRowCounts() throws -> Int {
        var spaceRemaining = BackupRules.spaceRows
        for (set, limit) in [(RecordSet.space, BackupRules.spaceRows), (.account, BackupRules.accountRows)] {
            let count = try db.integer("""
                SELECT count(*) FROM records WHERE owner = ? AND record_set = ? AND space IS ?
                """, space.scope(set))
            guard count <= limit else { throw PhoneBackupError.tooManyRows(set) }
            if set == .space { spaceRemaining -= Int(count) }
        }
        return spaceRemaining
    }

    // Count the compact JSON, including the envelope and list separators,
    // while reading. Release the collected rows before reparsing the file.
    private func encodePhoneBackup(at: Int64) throws -> Data {
        try checkBackupRowCounts()
        var remaining = try BackupRules.maxFileBytes - BackupRules.phoneSnapshot([:], at: at).jsonData().count
        var kinds = Set<RecordKind>()
        let rows = try db.rows("""
            SELECT kind, payload, length(CAST(payload AS BLOB)) FROM records WHERE owner = ? AND
                ((record_set = 'space' AND space = ?) OR record_set = 'account')
            """, space.bindings) { row -> (RecordKind, RecordValue) in
                try Task.checkCancellation()
                guard row.integer(2) <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
                guard let kind = row.text(0).flatMap(RecordKind.init(rawValue:)) else { throw StoreError.invalidRecord }
                let value = try RecordValue(json: row.blob(1)).sanitizedFileRow()
                guard kind.isValid(value) else { throw StoreError.invalidRecord }
                if !kinds.insert(kind).inserted { remaining -= 1 }
                remaining -= try value.jsonData().count
                guard remaining >= 0 else { throw PhoneBackupError.fileTooLarge }
                return (kind, value)
            }
        let grouped = Dictionary(grouping: rows, by: { $0.0 }).mapValues { $0.map(\.1) }
        return try BackupRules.phoneSnapshot(grouped, at: at).jsonData()
    }

    // The same check runs on the uncommitted merge and on actual exports.
    func checkedPhoneBackup(at: Int64) throws -> Data {
        let data = try encodePhoneBackup(at: at)
        try Task.checkCancellation()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        let parsed = try BackupRules().parse(RecordValue(json: data), now: at)
        let skipped = parsed["skipped"]
        guard skipped.fields?.values.allSatisfy({ $0.int == 0 }) == true else {
            throw PhoneBackupError.rowsWouldBeSkipped(skipped)
        }
        return data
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
        try command(in: space) { tx in
            try tx.checkBackupReady()
            return try tx.checkedPhoneBackup(at: at)
        }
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
    let plan: RecordValue
    fileprivate let records: RecordValue
    fileprivate let reviewID = UUID()
}

extension WorkoutStore {
    public func previewPhoneRestore(
        _ data: Data, in space: ShownSpace, includeAccount: Bool, now: Int64
    ) throws -> PhoneRestorePreview {
        try previewPhoneRestore(data, in: space, includeAccount: includeAccount, now: now, personalSource: false)
    }

    // Synthetic transfers can carry a personal source ID. The public
    // offline Files flow still requires an anonymous phone section.
    func previewPhoneRestore(
        _ data: Data, in space: ShownSpace, includeAccount: Bool, now: Int64, personalSource: Bool
    ) throws -> PhoneRestorePreview {
        try Task.checkCancellation()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        let rules = BackupRules()
        let parsed = try rules.parse(RecordValue(json: data), now: now)
        let file = parsed["backup"]
        guard file["source"] == "phone", let sections = file["spaces"].elements, sections.count == 1,
              let section = sections.first, (section["id"] == .null || personalSource), section["personal"] == true,
              section["role"] == "trainer" else { throw PhoneBackupError.unsupportedSource }

        return try command(in: space) { tx in
            try tx.checkBackupReady()
            let available = rules.rowCount(file["account"])
            let include = includeAccount && available > 0
            let plan = try tx.planRestore(section: section, account: include ? file["account"] : [:], asClient: false)
            return PhoneRestorePreview(
                destination: space, includeAccount: include, source: file["source"],
                exportedAt: file["exportedAt"], skipped: parsed["skipped"], summary: rules.summarize(file),
                availableAccountRows: available, store: self, revision: tx.version - 1, plan: plan, records: section["records"])
        }
    }

    /// Returns merged rows, excluding derived plan changes, like db.applyRestore.
    public func confirmPhoneRestore(_ preview: PhoneRestorePreview, _ stamp: TrainingWrite) throws -> Int {
        try confirmPhoneRestoreWithSnapshot(preview, stamp).merged
    }

    /// Read the next screen inside the same transaction. Failure to load it
    /// rolls back the merge. The caller sees the snapshot only after commit.
    public func confirmPhoneRestoreWithSnapshot(
        _ preview: PhoneRestorePreview, _ stamp: TrainingWrite, resolution: GoalResolution? = nil
    ) throws -> (merged: Int, snapshot: TrainingSnapshot) {
        try confirmPhoneRestore(preview, stamp, resolution: resolution)
    }

    package func confirmPhoneRestore(
        _ preview: PhoneRestorePreview, _ stamp: TrainingWrite, resolution: GoalResolution?
    ) throws -> (merged: Int, snapshot: TrainingSnapshot) {
        guard preview.store === self else { throw PhoneBackupError.stalePreview }
        return try command(in: preview.destination) { tx in
            try tx.checkBackupReady()
            return try tx.applyRestore(preview.plan, revision: preview.revision, asClient: false, stamp,
                                       preview: preview, resolution: resolution)
        }
    }
}

extension StoreCommand {
    // Read only the indexed comparison fields, except for plans, which are
    // merged, and one-offs that could overwrite trainer structure. Preserve
    // typed IDs in the lookup.
    func planRestore(section: RecordValue, account: RecordValue, asClient: Bool) throws -> RecordValue {
        let saved = try space.owner == .anonymous ? savedGoals() : [:]
        let selection = try goalSelection(saved, logs: section["records"]["setLogs"].elements ?? [])
        return try BackupRules().planRestore(section: section, account: account, asClient: asClient,
                                             preferPlan: selection.prefers) { kind, id in
            try Task.checkCancellation()
            if kind == .setPlans || (asClient && kind.role == .structure) {
                guard let local = try record(kind, key: id) else { return nil }
                return try RecordValue(json: Data(local.payload.utf8))
            }
            return try db.first("""
                SELECT updated_at, deleted_at FROM records WHERE owner = ? AND record_set = ?
                    AND ifnull(space, '') = ifnull(?, '') AND kind = ? AND id = ?
                """, space.key(kind, id)) { row -> RecordValue in
                    func timestamp(_ value: StoreTimestamp) -> RecordValue {
                        switch value {
                        case .integer(let n): .integer(n)
                        case .real(let n): .fraction(n)
                        }
                    }
                    guard let updated = row.timestamp(0) else { throw StoreError.invalidRecord }
                    return ["updatedAt": timestamp(updated), "deletedAt": row.timestamp(1).map(timestamp) ?? .null]
                }
        }
    }

    func applyRestore(_ plan: RecordValue, revision: Int64, asClient: Bool, _ stamp: TrainingWrite,
                      preview: PhoneRestorePreview? = nil, resolution: GoalResolution? = nil)
        throws -> (merged: Int, snapshot: TrainingSnapshot) {
        guard revision == version - 1 else { throw PhoneBackupError.stalePreview }
        guard let puts = plan["put"].elements, let programs = plan["programs"].elements
        else { throw StoreError.invalidRecord }
        var decisions = GoalDecisions()
        if let preview {
            let saved = try savedGoals()
            if !saved.isEmpty || resolution != nil {
                let plans = puts.filter { $0["kind"] == "setPlans" }.map { $0["row"] }
                let logs = puts.filter { $0["kind"] == "setLogs" }.map { $0["row"] }
                // Deciding can write one of the file's own plans, like the rows below.
                let own = try (preview.records["setPlans"].elements ?? []).map { try $0.sanitizedFileRow() }
                var records = preview.records.fields ?? [:]
                records["setPlans"] = .array(own)
                decisions = try decideGoals(records: .object(records), plans: plans, logs: logs, saved: saved,
                                            source: preview.reviewID, writable: true,
                                            resolution: resolution, stamp: { stamp })
            }
        }
        for put in puts {
            try Task.checkCancellation()
            guard let kind = put["kind"].text.flatMap(RecordKind.init(rawValue:)) else { throw StoreError.invalidRecord }
            if asClient && kind.set == .space && !BackupRules.clientMayPush(kind, row: put["row"]) {
                throw StoreError.invalidRecord
            }
            let row = try put["row"].sanitizedFileRow()
            if kind == .setPlans, decisions.retained.contains(row.id) { continue }
            try write(kind, row)
            if preview != nil, kind == .setPlans, row["deletedAt"] == .null { try saveBaseline(row) }
        }
        // Tombstones still count. Bound plan expansion before a large
        // program can generate more slots than a phone backup can hold.
        var remaining = try checkBackupRowCounts()
        var loggedSlots: Set<RecordKey>?
        for program in programs {
            try Task.checkCancellation()
            guard let id = program.key else { throw StoreError.invalidRecord }
            try regenerateRestoredProgram(id, stamp, asClient: asClient, loggedSlots: &loggedSlots, remaining: &remaining)
        }
        try verifyGoals(resolution)
        _ = try checkedPhoneBackup(at: stamp.at)
        return (puts.count, try trainingSnapshot())
    }

    // A backup may carry just a tombstone or a child of an absent program.
    fileprivate func regenerateRestoredProgram(
        _ id: RecordKey, _ stamp: TrainingWrite, asClient: Bool,
        loggedSlots: inout Set<RecordKey>?, remaining: inout Int
    ) throws {
        guard try canRegenerate(id) else { return }
        let prior = try regenerate(id, stamp, asClient: asClient, loggedSlots: &loggedSlots) {
            guard remaining > 0 else { throw PhoneBackupError.tooManyRows(.space) }
            remaining -= 1
        }
        for previous in prior {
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
