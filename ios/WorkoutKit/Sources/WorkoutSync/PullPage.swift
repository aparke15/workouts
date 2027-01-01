import Foundation
import WorkoutDomain
import WorkoutStore

extension SyncCursor {
    static func start(_ saved: SyncCursor?, kinds: [RecordKind]) -> SyncCursor {
        guard let saved else { return SyncCursor(revision: 0, knownKinds: kinds) }
        if kinds.allSatisfy(saved.knownKinds.contains) {
            return SyncCursor(revision: saved.revision, knownKinds: kinds, catchUp: saved.catchUp)
        }
        // A second upgrade during catch-up must retain the original boundary.
        let catchUp = saved.catchUp ?? CatchUp(until: saved.revision, known: saved.knownKinds)
        return SyncCursor(revision: 0, knownKinds: kinds, catchUp: catchUp)
    }
}

struct PullPage: Sendable {
    private struct Arrival: Sendable {
        let revision: Int64
        let data: RecordValue
    }

    let cursor: SyncCursor
    private let arrivals: [RecordKind: [Arrival]]

    init(_ rows: [RecordValue], start: SyncCursor) throws {
        var revision = start.revision
        var byKind: [RecordKind: [Arrival]] = [:]
        for row in rows {
            try Task.checkCancellation()
            // Always advance past unrecognized or invalid data, never past a
            // malformed revision. The server returns strictly ordered revisions.
            guard let rev = row["rev"].int, Int64(rev) > revision else { throw ReplicationError.invalidResponse }
            revision = Int64(rev)
            guard let kind = row["kind"].text.flatMap(RecordKind.init(rawValue:)),
                  start.knownKinds.contains(kind), let data = row.storable(kind) else { continue }
            byKind[kind, default: []].append(Arrival(revision: revision, data: data))
        }
        let catchUp = start.catchUp.flatMap { !rows.isEmpty && revision < $0.until ? $0 : nil }
        cursor = SyncCursor(revision: revision, knownKinds: start.knownKinds, catchUp: catchUp)
        arrivals = byKind
    }

    func apply(_ tx: borrowing StoreCommand, catchUp: SyncCursor.CatchUp?,
               loading: FirstLoad?) throws -> [Replicated.Change] {
        var changed = [Replicated.Change]()
        var staged: [(RecordKind, RecordValue, Int64)] = []
        for kind in cursor.knownKinds {
            for row in arrivals[kind] ?? [] {
                try Task.checkCancellation()
                if let catchUp, row.revision <= catchUp.until {
                    if catchUp.known?.contains(kind) == true { continue }
                    if try tx.record(kind, key: row.data.id)?.refused != nil { continue }
                }
                if loading?.staged == true {
                    staged.append((kind, row.data, row.revision))
                } else if let data = try Self.merge(tx, kind, row.data), loading == nil {
                    changed.append(.init(kind: kind, data: data))
                }
            }
        }
        if !staged.isEmpty { try tx.stagePage(staged) }
        return changed
    }

    // Read the latest local edit at merge time, never the one from when the
    // page arrived. The same conflict rule settles all three pull paths.
    // Returns what is stored now, or nil if that is still the local version.
    /// `preferred`: a restored goal gives way to this one, however new the local row is (GoalSelection).
    @discardableResult
    static func merge(_ tx: borrowing StoreCommand, _ kind: RecordKind, _ data: RecordValue,
                      preferred: Bool = false) throws -> RecordValue? {
        guard let local = try tx.record(kind, key: data.id) else {
            try tx.acceptRemote(kind, data: data, replacing: nil)
            return data
        }
        let here = try RecordValue(json: Data(local.payload.utf8))
        let waiting = local.dirty || local.refused != nil
        let ours = waiting && !preferred && here["updatedAt"].atLeast(data["updatedAt"])
        let base = ours ? here : data
        // A refused record is left as it is. Merged, it would only be refused again.
        let merged = local.refused != nil ? base : GoalMerge.versions(kind, base: base, other: ours ? data : here)
        if merged == here, ours || !waiting { return nil }
        if !waiting, kind == .setPlans, try tx.replaysSwapDeletion(data, local: local) { return nil }
        try tx.acceptRemote(kind, data: merged, replacing: local, merged: merged != data)
        return merged
    }
}

private extension RecordValue {
    // Preserve exact integer clocks even beyond binary64's consecutive integers.
    func atLeast(_ other: RecordValue) -> Bool {
        switch (self, other) {
        case (.integer(let a), .integer(let b)): a >= b
        case (.fraction(let a), .integer(let b)): Int64(exactly: a.rounded(.down)).map { $0 >= b } ?? true
        case (.integer(let a), .fraction(let b)): Int64(exactly: b.rounded(.up)).map { a >= $0 } ?? false
        case (.fraction(let a), .fraction(let b)): a >= b
        default: false
        }
    }
}
