import Foundation
import WorkoutDomain

/// Own one writer per store. Only the synchronous body runs between BEGIN and COMMIT.
public actor WorkoutStore {
    let database: Database
    let didCommit: @Sendable (Int64) -> Void
    // In-memory only. The writer serializes membership changes with restores.
    var restoreSession: RestoreSession?
    let gate: SyncGate

    /// initialSpace seeds a new store at generation 0. Reopening never changes the shown space.
    public init(
        url: URL, initialSpace: ShownSpace = .local,
        didCommit: @escaping @Sendable (Int64) -> Void = { _ in }
    ) throws {
        let database = try Database(url: url)
        try database.migrate(initialSpace: initialSpace)
        try database.enableWAL()
        self.database = database
        self.gate = try SyncGate.shared(url)
        self.didCommit = didCommit
    }

    /// The shown space and its generation, which commands must name.
    public func shownSpace() throws -> ShownSpace {
        let shown = try database.first(
            "SELECT owner, space, generation FROM shown_space WHERE singleton = 1"
        ) { row -> ShownSpace? in
            guard let owner = row.text(0).flatMap(ShownSpace.Owner.init(namespace:)),
                  let id = row.text(1) else { return nil }
            return ShownSpace(owner: owner, id: id, generation: row.integer(2))
        }
        guard let shown = shown ?? nil else { throw StoreError.unrecognizedDatabase }
        return shown
    }

    /// Bumps the generation, so work from an earlier visit to the same space is refused.
    /// The committed version and scoped recovery state carry on.
    @discardableResult
    public func switchShownSpace(owner: ShownSpace.Owner, id: String) throws -> ShownSpace {
        try switchShownSpace(owner: owner, id: id, loadingFrom: nil)
    }

    // A coordinator entering an account space must publish the new generation
    // and its lock together, before any transport or screen can run.
    package func showSpaceForSync(from current: ShownSpace, account: String, id: String) throws -> ShownSpace {
        guard !account.isEmpty, !id.isEmpty, id != ShownSpace.local.id else { throw ReplicationError.invalidScope }
        return try switchShownSpace(owner: .account(account), id: id, loadingFrom: current)
    }

    private func switchShownSpace(owner: ShownSpace.Owner, id: String, loadingFrom current: ShownSpace?) throws -> ShownSpace {
        try Task.checkCancellation()
        let (shown, version) = try gate.locked { state in
            let result = try changeShownSpace(owner: owner, id: id, from: current)
            state.invalidate()
            return result
        }
        restoreSession = nil
        didCommit(version)
        return shown
    }

    private func changeShownSpace(owner: ShownSpace.Owner, id: String, from current: ShownSpace?) throws -> (ShownSpace, Int64) {
        try database.transaction {
            try requireUnmanaged()
            try checkLifecycleReady()
            if let current {
                guard try database.integer("""
                    SELECT count(*) FROM shown_space WHERE owner = ? AND space = ? AND generation = ?
                    """, current.bindings + [.integer(current.generation)]) == 1 else { throw StoreError.wrongSpace }
                // Only a signed-in switch adopts anonymous rows (adoptLocalData).
                // This unmanaged path has no membership to check them against.
                if current.owner == .anonymous, try database.integer("""
                    SELECT count(*) FROM records WHERE owner = ? AND space = ?
                    """, current.bindings) != 0 { throw LifecycleError.incompatibleRestore }
            }
            try database.execute("""
                UPDATE shown_space SET owner = ?, space = ?, generation = generation + 1, version = version + 1
                WHERE singleton = 1
                """, [.text(owner.namespace), .text(id)])
            let shown = try shownSpace()
            let version = try database.integer("SELECT version FROM shown_space")
            if current != nil {
                let tx = StoreCommand(db: database, space: shown, version: version,
                                      loading: try FirstLoad.read(database, shown), receiving: nil)
                _ = try tx.prepareFirstLoad()
            }
            return (shown, version)
        }
    }

    func checkLifecycleReady() throws {
        if let denied = gate.unrecordedRemoval, try shownSpace() == denied {
            throw LifecycleError.pendingDecision
        }
        guard try database.integer("SELECT count(*) FROM lifecycle_pending") == 0 else {
            throw LifecycleError.pendingDecision
        }
    }

    /// For tests: pragmas belong to a connection, so a second one can't show the writer's.
    func withWriter<T: Sendable>(_ body: @Sendable (Database) throws -> T) rethrows -> T {
        try body(database)
    }

    @discardableResult
    public func command<T: Sendable>(
        in space: ShownSpace, _ body: @Sendable (borrowing StoreCommand) throws -> T
    ) throws -> T {
        try authorizedCommand(in: space, binding: nil, body)
    }

    // A binding here has already been checked under the shared gate.
    func authorizedCommand<T: Sendable>(
        in space: ShownSpace, binding: SyncBinding?, _ body: @Sendable (borrowing StoreCommand) throws -> T
    ) throws -> T {
        try Task.checkCancellation()
        var committedVersion: Int64?
        let result = try database.transaction {
            if binding == nil { try requireUnmanaged() }
            try checkLifecycleReady()
            guard let version = try database.first("""
                SELECT version FROM shown_space WHERE owner = ? AND space = ? AND generation = ?
                """, space.bindings + [.integer(space.generation)], read: { $0.integer(0) }) else {
                throw StoreError.wrongSpace
            }

            guard version < Int64.max else { throw StoreError.unusable }
            let before = database.changes
            let loading = try FirstLoad.read(database, space)
            let result = try body(StoreCommand(db: database, space: space, version: version + 1, loading: loading, receiving: nil,
                                               client: binding?.isClient == true,
                                               trainsClient: binding?.trainsClient == true))
            guard binding?.valid() != false else { throw ReplicationError.invalidated }
            if database.changes != before {
                try database.execute("UPDATE shown_space SET version = version + 1")
                committedVersion = version + 1
            }
            return result
        }
        if let committedVersion { didCommit(committedVersion) }
        return result
    }
}

/// The borrowed command cannot escape the transaction. Goal-changing callers
/// will explicitly regenerate affected programs here before returning (ADR 0002).
public struct StoreCommand: ~Copyable {
    let db: Database
    let space: ShownSpace
    let version: Int64
    let loading: FirstLoad?
    let receiving: FirstLoad?
    /// The grant is for a trainer's space this account follows.
    let client: Bool
    /// The grant is for a client's space this account trains.
    let trainsClient: Bool
    private let initialChanges: Int64

    init(db: Database, space: ShownSpace, version: Int64, loading: FirstLoad?, receiving: FirstLoad?,
         client: Bool = false, trainsClient: Bool = false) {
        self.db = db
        self.space = space
        self.version = version
        self.loading = loading
        self.receiving = receiving
        self.client = client
        self.trainsClient = trainsClient
        initialChanges = db.changes
    }

    // A snapshot taken at the end of a write will be published with
    // the new version. A read-only command leaves the version unchanged.
    var snapshotRevision: Int64 { db.changes == initialChanges ? version - 1 : version }

    public func record(_ kind: RecordKind, id: String) throws -> StoredRecord? {
        try record(kind, key: RecordKey(id))
    }

    public func record(_ kind: RecordKind, key id: RecordKey) throws -> StoredRecord? {
        try checkReadable(kind.set)
        return try db.first("""
            SELECT payload, updated_at, deleted_at, pending, refused FROM records
            WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '') AND kind = ? AND id = ?
            """, space.key(kind, id)) { row in
                guard let payload = row.text(0), let updated = row.timestamp(1) else { throw StoreError.invalidRecord }
                return StoredRecord(payload: payload, updatedAt: updated,
                                    deletedAt: row.timestamp(2), pending: row.optionalInteger(3),
                                    refused: row.text(4))
            }
    }

    @discardableResult
    public func put(_ kind: RecordKind, payload: String) throws -> Bool {
        try put(kind, payload: payload, inserting: false)
    }

    @discardableResult
    func put(_ kind: RecordKind, payload: String, inserting: Bool) throws -> Bool {
        try checkReadable(kind.set)
        let value = try Payload(payload)
        let old = try record(kind, key: value.id)
        if inserting && old != nil { throw StoreError.invalidRecord }
        try checkLocalWrite(kind, payload: payload, old: old, inserting: inserting)
        if let old, try value.matches(old.payload) { return false }
        if kind == .setLogs, let old, old.pending != nil, value.deletedAt == nil {
            try updateHeldLog(previous: old.payload, edited: payload)
        }
        try replace(kind, payload: payload, value: value, pending: version)
        return true
    }

    // Remote winners share all projections with local writes, but land clean.
    func replace(_ kind: RecordKind, payload: String, value: Payload, pending: Int64?) throws {
        if kind == .exercises, case .account = space.owner {
            // Retire provenance with the replacement, including a remote
            // deletion, move or reuse of the replacement ID.
            try db.execute("""
                DELETE FROM workout_swap_slots WHERE owner = ? AND space = ? AND replacement = ?
                    AND (? IS NOT NULL OR program_id IS NOT ? OR created_at IS NOT json_extract(?, '$.createdAt')
                        OR json_extract(?, '$.swapOf') IS NULL)
                """, space.bindings + [value.id.binding, value.deletedAt?.binding ?? .null,
                                       value.reference("programId"), .text(payload), .text(payload)])
        }
        try db.execute("""
            INSERT INTO records(owner, record_set, space, kind, id, payload, updated_at, deleted_at, pending,
                                program_id, day_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT DO UPDATE SET payload = excluded.payload, updated_at = excluded.updated_at,
                deleted_at = excluded.deleted_at, pending = excluded.pending, refused = NULL,
                program_id = excluded.program_id, day_id = excluded.day_id
            """, space.key(kind, value.id) + [
                .text(payload), value.updatedAt.binding, value.deletedAt?.binding ?? .null, pending.map(Value.integer) ?? .null,
                kind == .programs ? value.id.binding : value.reference("programId"), value.reference("dayId")
            ])
    }

    /// A reply for an earlier version cannot clear a newer edit.
    public func settle(_ kind: RecordKind, id: String, pending: Int64, refused: String? = nil) throws {
        try settle(kind, key: RecordKey(id), pending: pending, refused: refused)
    }

    public func settle(_ kind: RecordKind, key id: RecordKey, pending: Int64, refused: String? = nil) throws {
        try checkReplicationWrite(kind.set)
        let before = db.changes
        try db.execute("""
            UPDATE records SET pending = NULL, refused = ?
            WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '')
                AND kind = ? AND id = ? AND pending = ?
            """, [refused.map(Value.text) ?? .null] + space.key(kind, id) + [.integer(pending)])
        if kind == .setPlans, before != db.changes {
            try decideReturnedPlan(id, refused: refused != nil)
            try db.execute("""
                DELETE FROM sync_swapped_plans AS s WHERE owner = ? AND space = ? AND plan_id = ?
                    AND EXISTS (SELECT 1 FROM records p WHERE p.owner = s.owner AND p.space = s.space
                        AND p.program_id = s.program_id AND p.kind = 'setPlans' AND p.id = s.plan_id
                        AND p.deleted_at IS NOT NULL)
                """, space.bindings + [id.binding])
        }
    }

    public func activeSession() throws -> Data? {
        try checkReadable()
        return try db.first("SELECT data FROM active_session WHERE owner = ? AND space = ?", space.bindings) {
            $0.blob(0)
        }
    }

    public func setActiveSession(_ data: Data?) throws {
        try checkReadable()
        if let data {
            if loading != nil {
                let session = try JSONDecoder().decode(WorkoutSession.self, from: data)
                guard try record(.programs, id: session.programId) != nil else { throw ReplicationError.loading }
            }
            try db.execute("INSERT OR REPLACE INTO active_session VALUES (?, ?, ?)", space.bindings + [.blob(data)])
        } else {
            try db.execute("DELETE FROM active_session WHERE owner = ? AND space = ?", space.bindings)
        }
    }

    public func saveUndo(_ data: Data) throws {
        try checkReadable()
        try db.execute("INSERT INTO undo VALUES (?, ?, ?, ?)", space.bindings + [.integer(version), .blob(data)])
    }

    func setLoadingMarker(_ marker: Data?) throws {
        if let marker {
            try db.execute("""
                INSERT INTO loading VALUES (?, ?, ?) ON CONFLICT DO UPDATE SET marker = excluded.marker
                """, space.bindings + [.blob(marker)])
        } else {
            try db.execute("DELETE FROM loading WHERE owner = ? AND space = ?", space.bindings)
        }
    }

    func stage(_ kind: RecordKind, payload: String, revision: Int64? = nil) throws {
        guard kind.set == .space else { throw StoreError.invalidRecord }
        let value = try Payload(payload)
        let key = space.bindings + [.text(kind.rawValue), value.id.binding, .text(payload)]
        if let revision {
            try db.execute("INSERT OR REPLACE INTO staged VALUES (?, ?, ?, ?, ?, ?)", key + [.integer(revision)])
        } else {
            try db.execute("""
                INSERT OR REPLACE INTO staged(owner, space, kind, id, payload) VALUES (?, ?, ?, ?, ?)
                """, key)
        }
    }

    public func cursor(_ set: RecordSet) throws -> SyncCursor? {
        try db.first("""
            SELECT revision, known_kinds, catch_up_until, catch_up_known FROM cursors
            WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '')
            """, space.scope(set)) { row in
                var catchUp: SyncCursor.CatchUp?
                if let until = row.optionalInteger(2) {
                    let known = row.text(3)
                    catchUp = SyncCursor.CatchUp(until: until, known: try known.map(Self.kinds))
                }
                guard let known = row.text(1) else { throw StoreError.invalidRecord }
                return SyncCursor(revision: row.integer(0), knownKinds: try Self.kinds(known), catchUp: catchUp)
            }
    }

    public func setCursor(
        _ set: RecordSet, revision: Int64, knownKinds: [RecordKind], catchUp: SyncCursor.CatchUp? = nil
    ) throws {
        try checkReplicationWrite(set)
        guard (knownKinds + (catchUp?.known ?? [])).allSatisfy({ $0.set == set }) else {
            throw StoreError.invalidRecord
        }
        try db.execute("""
            INSERT OR REPLACE INTO cursors(
                owner, record_set, space, revision, known_kinds, catch_up_until, catch_up_known
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
            """, space.scope(set) + [
                .integer(revision), .text(try Self.json(knownKinds)),
                catchUp.map { .integer($0.until) } ?? .null,
                try catchUp?.known.map { .text(try Self.json($0)) } ?? .null
            ])
    }

    private static func json(_ kinds: [RecordKind]) throws -> String {
        String(decoding: try JSONEncoder().encode(kinds.map(\.rawValue)), as: UTF8.self)
    }

    /// A kind this build doesn't know counts as not stored, so it would be caught up again.
    private static func kinds(_ json: String) throws -> [RecordKind] {
        try JSONDecoder().decode([String].self, from: Data(json.utf8)).compactMap(RecordKind.init(rawValue:))
    }
}
