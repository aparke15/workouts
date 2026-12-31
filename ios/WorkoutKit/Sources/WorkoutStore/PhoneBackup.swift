import Foundation
import WorkoutDomain

extension RecordValue {
    // Both native file formats reserve these top-level keys on import and export.
    // Replication preserves opaque web fields with the same names.
    package func sanitizedFileRow() throws -> RecordValue {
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
    /// Files work on what's shown: the phone's own programs, or a signed-in
    /// account's shown space. An account with no space has no programs.
    func checkFileSpace() throws {
        guard (space.owner == .anonymous) == (space.id == ShownSpace.local.id) else {
            throw PhoneBackupError.unsupportedDestination
        }
    }

    func checkBackupReady() throws {
        try checkFileSpace()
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
    private func encodePhoneBackup(at: Int64, as info: RecordValue) throws -> Data {
        func file(_ rows: RecordValue) throws -> Data {
            // A client's section holds only their own training.
            let records = info["role"] == "client" ? BackupRules().clientTraining(rows) : rows
            return try BackupRules.build(source: "phone", at: at, sections: [.init(info: info, records: records)],
                                         account: rows).jsonData()
        }
        try checkBackupRowCounts()
        var remaining = try BackupRules.maxFileBytes - file([:]).count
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
        return try file(BackupRules.keyed(grouped))
    }

    // The same check runs on the uncommitted merge and on actual exports.
    func checkedPhoneBackup(at: Int64, as info: RecordValue = BackupRules.phoneSpace) throws -> Data {
        let data = try encodePhoneBackup(at: at, as: info)
        try Task.checkCancellation()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        let parsed = try BackupRules().parse(RecordValue(json: data), now: at)
        let skipped = parsed["skipped"]
        // Another device with a fast clock can sync a row dated ahead. Web keeps
        // it in the file, and so does this: it must not block every backup.
        guard space.owner != .anonymous || skipped.fields?.values.allSatisfy({ $0.int == 0 }) == true else {
            throw PhoneBackupError.rowsWouldBeSkipped(skipped)
        }
        return data
    }
}

/// What only this phone has: edits waiting to go up and ones the server refused.
package struct UnsentRecords: Sendable {
    package let space, account: RecordValue
    /// BackupRules.pendingKey for each, as `overlay` reads them.
    package let keys: Set<RecordKey>
}

extension StoreCommand {
    /// Records waiting to sync and records the server refused.
    public func backupStatus() throws -> (pending: Int, refused: Int) {
        try checkBackupReady()
        guard let counts = try db.first("""
            SELECT count(pending), count(refused) FROM records
            WHERE owner = ? AND (space = ? OR record_set = 'account')
            """, space.bindings, read: { (Int($0.integer(0)), Int($0.integer(1))) })
        else { throw StoreError.unusable }
        return counts
    }

    /// The signed-out phone's backup. AccountService.backup makes a signed-in one.
    public func exportBackup(at: Int64) throws -> Data {
        try checkBackupReady()
        return try checkedPhoneBackup(at: at)
    }

    /// For a backup read from the server. An account that shows no space yet
    /// still has its own records.
    package func unsentRecords() throws -> UnsentRecords {
        try checkRestoreReady()
        var keys = Set<RecordKey>()
        let rows = try db.rows("""
            SELECT kind, payload FROM records WHERE owner = ? AND (pending IS NOT NULL OR refused IS NOT NULL)
                AND ((record_set = 'space' AND space = ?) OR record_set = 'account')
            """, space.bindings) { row -> (RecordKind, RecordValue) in
                try Task.checkCancellation()
                guard let kind = row.text(0).flatMap(RecordKind.init(rawValue:)) else { throw StoreError.invalidRecord }
                let value = try RecordValue(json: row.blob(1)).sanitizedFileRow()
                guard kind.isValid(value) else { throw StoreError.invalidRecord }
                keys.insert(BackupRules.pendingKey(kind, value.id))
                return (kind, value)
            }
        func keyed(_ set: RecordSet) -> RecordValue {
            BackupRules.keyed(Dictionary(grouping: rows.filter { $0.0.set == set }, by: \.0).mapValues { $0.map(\.1) })
        }
        return UnsentRecords(space: keyed(.space), account: keyed(.account), keys: keys)
    }

    /// A signed-in backup without the server: the shown space and the account
    /// records, as this phone has them (web phoneSnapshot).
    package func phoneBackup(as info: RecordValue?, at: Int64) throws -> Data {
        try checkRestoreReady()
        guard let info else { return try checkedPhoneBackup(at: at) }
        guard info["id"] == .string(space.id) else { throw StoreError.wrongSpace }
        return try checkedPhoneBackup(at: at, as: info)
    }
}

extension WorkoutStore {
    public func phoneBackupStatus(in space: ShownSpace) throws -> (pending: Int, refused: Int) {
        try command(in: space) { try $0.backupStatus() }
    }

    public func exportPhoneBackup(in space: ShownSpace, at: Int64) throws -> Data {
        try command(in: space) { try $0.exportBackup(at: at) }
    }
}

/// A backup file that passed every check that doesn't need the store. Reading
/// one can be slow. Do it off the main actor and outside a transaction.
public struct BackupFile: Sendable {
    let value, skipped: RecordValue

    public init(_ data: Data, now: Int64) throws {
        try Task.checkCancellation()
        guard data.count <= BackupRules.maxFileBytes else { throw PhoneBackupError.fileTooLarge }
        let parsed = try BackupRules().parse(RecordValue(json: data), now: now)
        value = parsed["backup"]
        skipped = parsed["skipped"]
    }
}

/// Restoring into a signed-in account can still replace a goal set by hand on
/// another device (#109, #111). It is built and tested, and stays off until
/// those are fixed. This is the one place to turn it on.
public enum SignedInRestore {
    private static let on = false

    public static var isEnabled: Bool {
        #if DEBUG
        // UI tests over the synthetic account, in their own disposable folder.
        let process = ProcessInfo.processInfo
        if process.arguments.contains("-signedInRestore"),
           UUID(uuidString: process.environment["WORKOUT_TEST_ID"] ?? "") != nil { return true }
        #endif
        return on
    }
}

/// One space in a reviewed file, and why it can't go into the shown space.
public struct RestoreSection: Sendable, Equatable {
    public let label: String
    public let refusal: String?
}

/// The reviewed file and plan cannot be substituted at confirmation. Discard
/// the preview to cancel. A new store instance always needs a new preview.
public struct PhoneRestorePreview: Sendable {
    public let destination: ShownSpace
    public let includeAccount: Bool
    public let source, exportedAt, skipped: RecordValue
    public let summary: [String]
    public let sections: [RestoreSection]
    /// Nil when nothing but the account records can be restored here.
    public let section: Int?
    public let availableAccountRows: Int
    public var changes: Int { plan["put"].elements?.count ?? 0 }
    public var spaceCounts: RecordValue { plan["space"] }
    public var accountCounts: RecordValue { plan["account"] }
    fileprivate let connection: UUID
    fileprivate let revision: Int64
    fileprivate let asClient: Bool
    let plan: RecordValue
    fileprivate let records: RecordValue
    fileprivate let reviewID = UUID()
}

extension StoreCommand {
    /// `shown` describes the account's shown space from its membership list.
    /// Signed out there is none, and any section can be restored, as on web.
    /// `section` nil starts on the one web would pick.
    public func previewRestore(_ file: BackupFile, section choice: Int? = nil, includeAccount: Bool,
                               shown: RecordValue? = nil) throws -> PhoneRestorePreview {
        try checkBackupReady()
        guard (space.owner == .anonymous) == (shown == nil) else { throw PhoneBackupError.unsupportedDestination }
        if let shown {
            guard shown["id"] == .string(space.id), (shown["role"] == "client") == client else { throw StoreError.wrongSpace }
        }
        let rules = BackupRules()
        let context: RecordValue = ["syncOn": .bool(shown != nil), "shown": shown ?? .null]
        let sections = file.value["spaces"].elements ?? []
        let targets = sections.map { BackupRules.restoreTarget(section: $0, context: context) }
        if let choice, !targets.indices.contains(choice) || targets[choice]["ok"] != true {
            throw PhoneBackupError.unsupportedSource
        }
        let index = choice ?? BackupRules.defaultSection(sections, context: context)
        let account = file.value["account"]
        let available = rules.rowCount(account)
        // With no section for this space, the account's own records still can be restored.
        guard index != nil || available > 0 else { throw PhoneBackupError.unsupportedSource }
        let include = includeAccount && available > 0
        let asClient = index.map { targets[$0]["asClient"] == true } ?? false
        let section = index.map { sections[$0] } ?? .null
        let plan = try planRestore(section: section, account: include ? account : [:], asClient: asClient)
        return PhoneRestorePreview(
            destination: space, includeAccount: include, source: file.value["source"],
            exportedAt: file.value["exportedAt"], skipped: file.skipped, summary: rules.summarize(file.value),
            sections: zip(sections, targets).map { RestoreSection(label: BackupRules.sectionLabel($0), refusal: $1["why"].text) },
            section: index, availableAccountRows: available, connection: db.connectionID,
            revision: snapshotRevision, asClient: asClient, plan: plan, records: section["records"])
    }

    /// Returns merged rows, excluding derived plan changes, like db.applyRestore.
    /// Reads the next screen inside the same transaction, so a failure to load
    /// it rolls back the merge.
    public func confirmRestore(_ preview: PhoneRestorePreview, _ stamp: TrainingWrite,
                               resolution: GoalResolution? = nil) throws -> (merged: Int, snapshot: TrainingSnapshot) {
        try confirmRestore(preview, stamp, resolution: resolution, signedIn: SignedInRestore.isEnabled)
    }

    /// Tests pass `signedIn` to run the restore while it's off in the app.
    package func confirmRestore(_ preview: PhoneRestorePreview, _ stamp: TrainingWrite, resolution: GoalResolution?,
                                signedIn: Bool) throws -> (merged: Int, snapshot: TrainingSnapshot) {
        guard preview.connection == db.connectionID else { throw PhoneBackupError.stalePreview }
        guard preview.destination == space else { throw StoreError.wrongSpace }
        try checkBackupReady()
        guard space.owner == .anonymous || signedIn else { throw PhoneBackupError.unsupportedDestination }
        // The role can change between the review and now.
        guard preview.section == nil || preview.asClient == client else { throw PhoneBackupError.stalePreview }
        return try applyRestore(preview.plan, revision: preview.revision, asClient: preview.asClient, stamp,
                                preview: preview, resolution: resolution)
    }
}

/// Signed-out calls straight to the writer.
extension WorkoutStore {
    public func previewPhoneRestore(_ data: Data, in space: ShownSpace, section: Int? = nil, includeAccount: Bool,
                                    now: Int64) throws -> PhoneRestorePreview {
        let file = try BackupFile(data, now: now)
        return try command(in: space) { try $0.previewRestore(file, section: section, includeAccount: includeAccount) }
    }

    public func confirmPhoneRestore(_ preview: PhoneRestorePreview, _ stamp: TrainingWrite) throws -> Int {
        try confirmPhoneRestoreWithSnapshot(preview, stamp).merged
    }

    public func confirmPhoneRestoreWithSnapshot(
        _ preview: PhoneRestorePreview, _ stamp: TrainingWrite, resolution: GoalResolution? = nil
    ) throws -> (merged: Int, snapshot: TrainingSnapshot) {
        guard preview.connection == database.connectionID else { throw PhoneBackupError.stalePreview }
        return try command(in: preview.destination) { try $0.confirmRestore(preview, stamp, resolution: resolution) }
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
        // Signed out, the check at the end finds these. Signed in, that check lets
        // through what other devices synced, so the file's own rows are checked here.
        let future = puts.count { ($0["row"]["updatedAt"].number ?? 0) > Double(stamp.at) + Double(BackupRules.maxAhead) }
        guard future == 0 || space.owner == .anonymous else {
            throw PhoneBackupError.rowsWouldBeSkipped(["invalid": 0, "unknownKind": 0, "tooLarge": 0, "future": .integer(Int64(future))])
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
