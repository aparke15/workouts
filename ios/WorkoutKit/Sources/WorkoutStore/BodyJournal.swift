import Foundation
import WorkoutDomain

public enum BodyError: Error, Equatable { case invalid, stale, unavailable }

public enum BodyAction: Sendable {
    case save(day: String, weight: Double?, bodyFat: Double?, unit: String)
    case delete(RecordKey)
    case undo
}

/// Private owner data is queried separately from the shown space's training history.
public struct BodyJournal: Sendable {
    public let entries: [RecordValue]
    public let unit: String
    fileprivate let space: ShownSpace
    fileprivate let connection: UUID
    fileprivate let revision: Int64
    fileprivate let deleted: RecordValue?
    public var deletedDay: String? { deleted?["date"].text }

    public func entry(on day: String) -> RecordValue? {
        entries.first { $0.id == RecordKey("w-" + day) && $0["date"].text == day }
    }

    public func trend(in unit: String, days: BodyDay) -> BodyTrend {
        BodyTrend(rows: entries, unit: unit, days: days)
    }
}

extension StoreCommand {
    public func bodyJournal() throws -> BodyJournal { try bodyJournal(deleted: nil) }

    /// A sync acknowledgement can refresh Progress during the five-second
    /// Undo window. Keep only this connection's own unchanged deletion.
    public func bodyJournal(carryingUndoFrom previous: BodyJournal?) throws -> BodyJournal {
        guard let previous, previous.space == space, previous.connection == db.connectionID,
              let deleted = previous.deleted,
              let current = try record(.bodyEntries, key: deleted.id),
              try RecordValue(json: Data(current.payload.utf8)) == deleted else { return try bodyJournal() }
        return try bodyJournal(deleted: deleted)
    }

    private func bodyJournal(deleted: RecordValue?) throws -> BodyJournal {
        try checkReadable(.account)
        let rows = try db.rows("""
            SELECT payload FROM records WHERE owner = ? AND record_set = 'account'
            AND space IS NULL AND kind = 'bodyEntries' AND deleted_at IS NULL
            """, [.text(space.owner.namespace)]) { row in
                try RecordValue(json: row.blob(0))
            }.sorted { ($0["date"].text ?? "", $0.id) < ($1["date"].text ?? "", $1.id) }
        return try BodyJournal(entries: rows, unit: plateSettings().unit, space: space, connection: db.connectionID,
                               revision: snapshotRevision, deleted: deleted)
    }

    @discardableResult
    public func changeBody(_ action: BodyAction, reviewing journal: BodyJournal, days: BodyDay,
                           _ stamp: TrainingWrite) throws -> BodyJournal {
        guard space == journal.space, db.connectionID == journal.connection else { throw StoreError.wrongSpace }
        guard journal.revision == snapshotRevision, journal.revision == version - 1 else { throw BodyError.stale }
        try Task.checkCancellation()
        var deleted: RecordValue?
        let key: RecordKey
        switch action {
        case .save(let day, _, _, _): key = RecordKey("w-" + day)
        case .delete(let id): key = id
        case .undo:
            guard let tombstone = journal.deleted else { throw BodyError.stale }
            key = tombstone.id
        }
        let current = try record(.bodyEntries, key: key).map { try RecordValue(json: Data($0.payload.utf8)) }
        let timestamp = stamp.draftEdit.version(after: current?["updatedAt"])
        var fields = current?.fields ?? [:]
        switch action {
        case let .save(day, weight, bodyFat, unit):
            guard days.start(day) != nil, day <= days.key(Date(timeIntervalSince1970: Double(stamp.at) / 1000)),
                  unit == "lb" || unit == "kg", weight != nil || bodyFat != nil,
                  weight.map({ (1...1500).contains($0) }) ?? true,
                  bodyFat.map({ (1...80).contains($0) }) ?? true else { throw BodyError.invalid }
            // Never overwrite a different day's record under an imported colliding ID.
            guard current == nil || current?["date"].text == day else { throw BodyError.unavailable }
            fields["id"] = .stringUnits(key)
            fields["createdAt"] = fields["createdAt"] ?? stamp.time
            fields["date"] = .string(day)
            fields["unit"] = .string(unit)
            fields["weight"] = weight.map(RecordValue.numeric)
            fields["bodyFat"] = bodyFat.map(RecordValue.numeric)
            fields["deletedAt"] = nil
        case .delete:
            guard let current, journal.entries.contains(current) else { throw BodyError.stale }
            fields["deletedAt"] = timestamp
        case .undo:
            guard let current, current == journal.deleted else { throw BodyError.stale }
            fields["deletedAt"] = nil
        }
        fields["updatedAt"] = timestamp
        let row = RecordValue.object(fields)
        try write(.bodyEntries, row)
        if case .delete = action { deleted = row }
        let result = try bodyJournal(deleted: deleted)
        try Task.checkCancellation()
        return result
    }
}
