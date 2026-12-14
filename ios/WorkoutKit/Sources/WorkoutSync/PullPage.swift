import WorkoutDomain
import WorkoutStore
import Foundation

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

    func apply(_ tx: borrowing StoreCommand, catchUp: SyncCursor.CatchUp?) throws -> [Replicated.Change] {
        var changed = [Replicated.Change]()
        for kind in cursor.knownKinds {
            for row in arrivals[kind] ?? [] {
                try Task.checkCancellation()
                let local = try tx.record(kind, key: row.data.id)
                if let catchUp, row.revision <= catchUp.until,
                   catchUp.known?.contains(kind) == true || local?.refused != nil { continue }
                if let local {
                    let value = try RecordValue(json: Data(local.payload.utf8))
                    if local.dirty || local.refused != nil {
                        if value["updatedAt"].atLeast(row.data["updatedAt"]) { continue }
                    } else if value == row.data { continue }
                }
                try tx.acceptRemote(kind, data: row.data)
                changed.append(.init(kind: kind, data: row.data))
            }
        }
        return changed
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
