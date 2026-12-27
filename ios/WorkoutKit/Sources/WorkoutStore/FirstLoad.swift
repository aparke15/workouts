import Foundation
import WorkoutDomain

public enum SpaceAvailability: Sendable {
    case ready, locked, localPrograms
}

// The existing loading row is keyed by owner and space. A new identity
// distinguishes a replacement load even if its cursor happens to match.
package struct FirstLoad: Codable, Sendable {
    let id: UUID?
    package let staged: Bool
    // Keep historical arrivals even if a later page replaces a staged row.
    // Preserve exact UTF-16, including unpaired surrogates.
    var arrived = Set<[UInt16]>()

    static func read(_ db: Database, _ space: ShownSpace) throws -> FirstLoad? {
        // Anonymous stores have no sync runner. Their legacy opaque markers
        // still block file operations through checkRestoreReady.
        guard case .account = space.owner else { return nil }
        return try db.first("SELECT marker FROM loading WHERE owner = ? AND space = ?", space.bindings) { row in
            guard let marker = try? JSONDecoder().decode(Self.self, from: row.blob(0)), marker.id != nil
            else { return FirstLoad(id: nil, staged: false) } // Unknown format. Stay locked.
            return marker
        }
    }
}

extension StoreCommand {
    public var spaceAvailability: SpaceAvailability {
        guard let loading else { return .ready }
        return loading.staged ? .localPrograms : .locked
    }

    func checkReadable(_ set: RecordSet = .space) throws {
        if set == .space && spaceAvailability == .locked { throw ReplicationError.loading }
    }

    // In staging mode the programs in records are exactly the initial local
    // programs plus successful inserts. Soft deletion keeps their identities.
    func checkLocalWrite(_ kind: RecordKind, payload: String, old: StoredRecord?, inserting: Bool) throws {
        guard kind.set == .space, let loading else { return }
        let row = try RecordValue(json: Data(payload.utf8))
        guard loading.staged, let program = kind.program(of: row) else { throw ReplicationError.loading }
        if kind == .programs && old == nil {
            guard inserting, program == SlotID.oneOffs || !loading.arrived.contains(program.units)
            else { throw ReplicationError.loading }
            return
        }
        guard try record(.programs, key: program) != nil else { throw ReplicationError.loading }
        if let old, try kind.program(of: RecordValue(json: Data(old.payload.utf8))) != program {
            throw ReplicationError.loading
        }
        if let incoming = try stagedRow(kind, id: row.id), kind.program(of: incoming) != program {
            throw ReplicationError.loading
        }
    }
}

extension WorkoutStore {
    package func beginFirstLoad(_ pass: ReplicationPass) throws -> FirstLoad? {
        try gate.locked { state in
            try state.check(pass)
            guard pass.set == .space else { throw ReplicationError.invalidated }
            return try authorizedCommand(in: pass.space, binding: state.binding) { try $0.prepareFirstLoad() }
        }
    }
}

extension StoreCommand {
    func stagedRow(_ kind: RecordKind, id: RecordKey) throws -> RecordValue? {
        guard loading?.staged == true else { return nil }
        return try db.first("""
            SELECT payload FROM staged WHERE owner = ? AND space = ? AND kind = ? AND id = ?
            """, space.bindings + [.text(kind.rawValue), id.binding]) { row in
                try RecordValue(json: row.blob(0))
            }
    }

    func prepareFirstLoad() throws -> FirstLoad? {
        if let loading {
            guard loading.id != nil else { throw ReplicationError.loading }
            return loading
        }
        // A saved cursor, including revision zero or a catch-up, is an
        // already loaded space unless its first-load marker also exists.
        guard try cursor(.space) == nil else { return nil }
        let staged = try db.integer("""
            SELECT EXISTS(SELECT 1 FROM records WHERE owner = ? AND space = ? AND kind = 'programs')
            """, space.bindings) != 0
        let marker = FirstLoad(id: UUID(), staged: staged)
        try setLoadingMarker(JSONEncoder().encode(marker))
        return marker
    }

    func checkReplicationWrite(_ set: RecordSet) throws {
        if set == .space && loading != nil { throw ReplicationError.loading }
    }

    package func stagePage(_ arrivals: [(RecordKind, RecordValue, Int64)]) throws {
        guard var marker = receiving, marker.staged else { throw ReplicationError.loading }
        let count = marker.arrived.count
        for (kind, data, revision) in arrivals {
            try Task.checkCancellation()
            try stage(kind, payload: String(decoding: data.jsonData(), as: UTF8.self), revision: revision)
            if let program = kind.program(of: data) {
                marker.arrived.insert(program.units)
                // The app can close a workout between pages, before a later
                // deletion or ended state reveals a conflict.
                // A restored slot has its own pre-generation clock for
                // reconciliation, so training can still earn new goals.
                if kind == .setPlans, data["override"] != .null, try !hasBaseline(data.id) {
                    try scheduleRegeneration(program)
                }
            }
        }
        if count != marker.arrived.count { try setLoadingMarker(JSONEncoder().encode(marker)) }
    }

    // Stream the staged payloads into records. Only the loading marker's
    // cascading delete touches staged, after this statement has finished.
    package func mergeStaged(_ merge: (RecordKind, RecordValue) throws -> Void) throws {
        guard receiving?.staged == true else { throw ReplicationError.loading }
        _ = try db.rows("SELECT kind, payload FROM staged WHERE owner = ? AND space = ?", space.bindings) { row in
            try Task.checkCancellation()
            guard let kind = row.text(0).flatMap(RecordKind.init(rawValue:)), kind.set == .space
            else { throw StoreError.invalidRecord }
            try merge(kind, RecordValue(json: row.blob(1)))
        }
    }

    func scheduleRegeneration(_ program: RecordKey) throws {
        try db.execute("""
            INSERT OR IGNORE INTO sync_regeneration(owner, space, program_id) VALUES (?, ?, ?)
            """, space.bindings + [program.binding])
    }

    // Removing a replacement can make a week appear complete until the
    // giver has its sets back. Keep the earliest such week across retries.
    func deferRegeneration(_ id: RecordKey, editingWeek: Int? = nil) throws -> Bool {
        let key = space.bindings + [id.binding]
        guard try db.integer("""
            SELECT count(*) FROM sync_regeneration WHERE owner = ? AND space = ? AND program_id = ?
            """, key) != 0 else { return false }
        if let editingWeek {
            let week = Value.integer(Int64(editingWeek))
            try db.execute("""
                UPDATE sync_regeneration SET editing_week = ?
                WHERE owner = ? AND space = ? AND program_id = ?
                    AND (editing_week IS NULL OR editing_week > ?)
                """, [week] + key + [week])
        }
        return true
    }

    // Called inside the terminal empty page transaction. A later page may
    // still carry manual goals, even on a retry with an existing work list.
    package func settlePull(mayWritePlans: Bool, stamp: () -> TrainingWrite) throws {
        try checkReplicationWrite(.space)
        if receiving != nil {
            try db.execute("""
                INSERT OR IGNORE INTO sync_regeneration(owner, space, program_id)
                SELECT owner, space, id FROM records
                WHERE owner = ? AND space = ? AND kind = 'programs' AND deleted_at IS NULL
                """, space.bindings)
        }
        // Keep the work for an authorized pull. Don't create dirty plans
        // that dropUnwritable would immediately delete on the next round.
        if mayWritePlans {
            let programs = try db.rows("""
                SELECT program_id, typeof(program_id), editing_week
                FROM sync_regeneration WHERE owner = ? AND space = ?
                """, space.bindings) { row in
                    try Task.checkCancellation()
                    return (try row.recordKey(), row.optionalInteger(2).map(Int.init))
                }
            if !programs.isEmpty {
                let write = stamp()
                var loggedSlots: Set<RecordKey>?
                for (id, week) in programs.sorted(by: { $0.0 < $1.0 }) {
                    try Task.checkCancellation()
                    guard try canRegenerate(id) else { continue }
                    try separateSupersededReturns(id, write)
                    try settleSwaps(id, write, loggedSlots: &loggedSlots)
                    _ = try regenerate(id, write, editingWeek: week, asClient: false, loggedSlots: &loggedSlots)
                    try settleReturnedPlans(id)
                }
                // A pending giver deletion can still be dropped if its
                // push fails and permission changes. Keep the swap link
                // and editing week through replay until the key settles.
                try db.execute("""
                    DELETE FROM sync_regeneration AS q WHERE owner = ? AND space = ?
                        AND NOT EXISTS (
                            SELECT 1 FROM sync_swapped_plans s JOIN records p
                                ON p.owner = s.owner AND p.space = s.space AND p.program_id = s.program_id
                                AND p.kind = 'setPlans' AND p.id = s.plan_id
                                AND p.pending IS NOT NULL AND p.deleted_at IS NOT NULL
                            WHERE s.owner = q.owner AND s.space = q.space AND s.program_id = q.program_id
                        )
                    """, space.bindings)
            }
        }
        if receiving != nil { try setLoadingMarker(nil) }
    }

    // A refused plan can leave an unsent log through multiple runs.
    // An extra empty round cannot unblock it. A later run still pulls.
    package func hasPushableSpaceRows() throws -> Bool {
        guard try hasPendingSpaceRows() else { return false }
        if try db.integer("""
            SELECT EXISTS(SELECT 1 FROM records WHERE owner = ? AND space = ?
                AND pending IS NOT NULL AND kind <> 'setLogs')
            """, space.bindings) != 0 { return true }
        for key in try pendingKeys(.setLogs) {
            try Task.checkCancellation()
            guard let row = try record(.setLogs, key: key) else { continue }
            if try !waitingForReturnedPlan(RecordValue(json: Data(row.payload.utf8))) { return true }
        }
        return false
    }

    package func hasPendingSpaceRows() throws -> Bool {
        try checkReadable()
        return try db.integer("""
            SELECT EXISTS(SELECT 1 FROM records WHERE owner = ? AND space = ? AND pending IS NOT NULL)
            """, space.bindings) != 0
    }
}
