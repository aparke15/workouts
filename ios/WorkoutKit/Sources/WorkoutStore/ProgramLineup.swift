import Foundation
import WorkoutDomain

public enum WorkoutListView: String, Sendable { case programs, combined }

/// The exact choices displayed on the training screen. Never carry a
/// confirmation into another database, visit to a space or store revision.
public struct ProgramLineup: Sendable {
    public let drafts, templates: [RecordValue]
    public let templateDayCounts: [RecordKey: Int]
    public let schedule: ProgramSchedule
    public let view: WorkoutListView
    fileprivate let trained: Set<RecordKey>
    fileprivate let deleted: [RecordValue]
    fileprivate let space: ShownSpace
    fileprivate let source: UUID
    fileprivate let revision: Int64

    public func hasTraining(_ id: RecordKey) -> Bool { trained.contains(id) }

    public func recentlyDeleted(at now: Int64) -> [RecordValue] {
        deleted.filter { row in
            guard let at = row["deletedAt"].number else { return false }
            return Double(now) - at < 30 * 86_400_000
        }
    }
}

extension StoreCommand {
    func programRowsForLineup(_ kind: RecordKind) throws -> [RecordValue] {
        try checkReadable()
        return try db.rows("""
            SELECT payload FROM records WHERE owner = ? AND space = ? AND kind = ? AND deleted_at IS NULL
            """, space.bindings + [.text(kind.rawValue)]) { row in
                try Task.checkCancellation()
                return try RecordValue(json: row.blob(0))
            }
    }

    func programSchedule() throws -> ProgramSchedule {
        try ProgramSchedule(programs: programRowsForLineup(.programs), states: programRowsForLineup(.programStates))
    }

    func activeProgramID(_ type: ProgramType? = nil) throws -> RecordKey? {
        let schedule = try programSchedule()
        if let type { return schedule.current(type)?.id }
        return schedule.current.max { $0.stateAt < $1.stateAt }?.id
    }

    func settingsRow() throws -> RecordValue? {
        guard let old = try record(.accountSettings, id: "settings") else { return nil }
        return try RecordValue(json: Data(old.payload.utf8))
    }

    /// Every settings screen edits part of one row. Preserve the other
    /// fields, and keep a replay from a faster clock from undoing the edit.
    func saveSettings(_ changes: RecordValue.Fields, replacing old: RecordValue?, _ stamp: TrainingWrite) throws {
        var fields: RecordValue.Fields = old?.has("deletedAt") == true ? [:] : old?.fields ?? [:]
        fields.merge(changes) { _, new in new }
        fields["id"] = "settings"
        fields["createdAt"] = old?.fields?["createdAt"] ?? stamp.time
        let version = stamp.draftEdit.version(after: old?["updatedAt"])
        fields["updatedAt"] = version
        let row = RecordValue.object(fields)
        guard let time = version.number, time <= Double(stamp.at) + Double(BackupRules.maxAhead),
              try row.webRowByteCount() <= BackupRules.accountBytes else { throw StoreError.invalidRecord }
        try write(.accountSettings, row)
    }

    public func programLineup() throws -> ProgramLineup {
        let settings = try settingsRow()
        let (rows, trained, deleted) = try recoveryRows()
        let schedule = try ProgramSchedule(programs: rows, states: programRowsForLineup(.programStates))
        let library = rows.filter { $0.id != SlotID.oneOffs }.sorted {
            ($0["updatedAt"].number ?? 0, $0.id) > ($1["updatedAt"].number ?? 0, $1.id)
        }
        let templates = library.filter { $0["draft"] != true && $0["isTemplate"] == true }
        var dayCounts = [RecordKey: Int]()
        if !templates.isEmpty {
            let counts = try db.rows("""
                SELECT program_id, typeof(program_id), count(*) FROM records
                WHERE owner = ? AND space = ? AND kind = 'days' AND deleted_at IS NULL AND program_id IS NOT NULL
                GROUP BY program_id
                """, space.bindings) { (try $0.recordKey(), Int($0.integer(2))) }
            let byProgram = Dictionary(uniqueKeysWithValues: counts)
            for template in templates { dayCounts[template.id] = byProgram[template.id, default: 0] }
        }
        return ProgramLineup(drafts: library.filter { $0["draft"] == true && $0["isTemplate"] != true },
                             templates: templates, templateDayCounts: dayCounts,
                             schedule: schedule,
                             view: settings?["deletedAt"] == .null && settings?["workoutView"] == "combined" ? .combined : .programs,
                             trained: trained, deleted: deleted,
                             space: space, source: db.connectionID, revision: snapshotRevision)
    }

    public func checkLineup(_ review: ProgramLineup) throws {
        guard review.space == space, review.source == db.connectionID else { throw StoreError.wrongSpace }
        guard try activeSession() == nil else { throw ProgramScheduleError.activeWorkout }
        guard review.revision == snapshotRevision else { throw ProgramScheduleError.stale }
    }

    public func setWorkoutListView(_ view: WorkoutListView, reviewing review: ProgramLineup,
                                   _ stamp: TrainingWrite) throws {
        try checkLineup(review)
        guard review.view != view else { return }
        try saveSettings(["workoutView": .string(view.rawValue)], replacing: settingsRow(), stamp)
    }

    // entriesOf resolves duplicates by the last live UTF-16 key. Write
    // that exact row, leaving earlier rows (even a canonical one) intact.
    // A different program or a parentless tombstone may own the preferred
    // key. In that case only a new, unclaimed identity is safe.
    private func stateForWrite(_ entry: ProgramEntry, _ stamp: TrainingWrite) throws -> RecordValue {
        let key = entry.stateID ?? entry.id
        let stored = try record(.programStates, key: key).map { try RecordValue(json: Data($0.payload.utf8)) }
        if let stored, stored["programId"].key == entry.id { return stored }
        guard entry.stateID == nil else { throw StoreError.invalidRecord }
        if stored == nil {
            return ["id": .stringUnits(key)]
        }
        for _ in 0..<8 {
            try Task.checkCancellation()
            let fresh = RecordKey(stamp.ids.nextID())
            guard try record(.programStates, key: fresh) == nil, try record(.programs, key: fresh) == nil,
                  try stagedRow(.programStates, id: fresh) == nil, try stagedRow(.programs, id: fresh) == nil
            else { continue }
            return ["id": .stringUnits(fresh)]
        }
        throw StoreError.invalidRecord
    }

    @discardableResult
    public func changeProgram(_ id: RecordKey, action: ProgramAction, reviewing review: ProgramLineup,
                              confirmed: Bool = false, _ stamp: TrainingWrite) throws -> RecordKey? {
        try checkLineup(review)
        if case .changeType = action { try checkMayEdit() }
        let schedule = try programSchedule()
        guard schedule == review.schedule else { throw ProgramScheduleError.stale }
        let change = try schedule.transition(action, for: id)
        guard confirmed || (change.displaced.isEmpty && action != .end) else {
            throw ProgramScheduleError.needsConfirmation
        }
        let affected = schedule.entries.filter { change.writes[$0.id] != nil }
        for entry in affected {
            let key = entry.id
            try Task.checkCancellation()
            guard let status = change.writes[key] else { throw StoreError.invalidRecord }
            guard var row = try stateForWrite(entry, stamp).fields else { throw StoreError.invalidRecord }
            row["programId"] = .stringUnits(key)
            row["status"] = .string(status.rawValue)
            row["createdAt"] = row["createdAt"] ?? stamp.time
            row["updatedAt"] = stamp.version(after: row["updatedAt"])
            row["deletedAt"] = nil
            row["after"] = status == .next ? change.after.map(RecordValue.stringUnits) : nil
            row["endedAt"] = status == .ended ? stamp.time : nil
            try write(.programStates, .object(row))
        }
        if case .changeType(let type) = action {
            guard let row = try liveRows(.programs, program: id).first else { throw StoreError.invalidRecord }
            try revise(.programs, row, stamp) { $0["type"] = .string(type.rawValue) }
        }
        if action == .reopen { try regenerate(id, stamp) }
        return change.started?.id
    }
}
