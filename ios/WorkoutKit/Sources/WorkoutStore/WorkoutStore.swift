import Foundation
import WorkoutDomain

/// Own one writer per store. Only the synchronous body runs between BEGIN and COMMIT.
public actor WorkoutStore {
    private let database: Database
    private let didCommit: @Sendable (Int64) -> Void
    // In-memory only. The writer serializes membership changes with restores.
    var restoreSession: RestoreSession?
    var replicationPass: ReplicationPass?

    /// initialSpace seeds a new store at generation 0. Reopening never changes the shown space.
    public init(
        url: URL, initialSpace: ShownSpace = .local,
        didCommit: @escaping @Sendable (Int64) -> Void = { _ in }
    ) throws {
        let database = try Database(url: url)
        try database.migrate(url: url, initialSpace: initialSpace)
        try database.enableWAL()
        self.database = database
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
    /// The committed version carries on. Loading and merge rules belong to #120.
    @discardableResult
    public func switchShownSpace(owner: ShownSpace.Owner, id: String) throws -> ShownSpace {
        try Task.checkCancellation()
        let (shown, version) = try database.transaction {
            try database.execute("""
                UPDATE shown_space SET owner = ?, space = ?, generation = generation + 1, version = version + 1
                WHERE singleton = 1
                """, [.text(owner.namespace), .text(id)])
            return (try shownSpace(), try database.integer("SELECT version FROM shown_space"))
        }
        restoreSession = nil
        replicationPass = nil
        didCommit(version)
        return shown
    }

    /// For tests: pragmas belong to a connection, so a second one can't show the writer's.
    func withWriter<T: Sendable>(_ body: @Sendable (Database) throws -> T) rethrows -> T {
        try body(database)
    }

    @discardableResult
    public func command<T: Sendable>(
        in space: ShownSpace, _ body: @Sendable (borrowing StoreCommand) throws -> T
    ) throws -> T {
        try Task.checkCancellation()
        var committedVersion: Int64?
        let result = try database.transaction {
            guard let version = try database.first("""
                SELECT version FROM shown_space WHERE owner = ? AND space = ? AND generation = ?
                """, space.bindings + [.integer(space.generation)], read: { $0.integer(0) }) else {
                throw StoreError.wrongSpace
            }

            guard version < Int64.max else { throw StoreError.unusable }
            let before = database.changes
            let result = try body(StoreCommand(db: database, space: space, version: version + 1))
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

    public func record(_ kind: RecordKind, id: String) throws -> StoredRecord? {
        try record(kind, key: RecordKey(id))
    }

    public func record(_ kind: RecordKind, key id: RecordKey) throws -> StoredRecord? {
        try db.first("""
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
        let value = try Payload(payload)
        if let old = try record(kind, key: value.id), try value.matches(old.payload) { return false }
        try replace(kind, payload: payload, value: value, pending: version)
        return true
    }

    // Remote winners share all projections with local writes, but land clean.
    func replace(_ kind: RecordKind, payload: String, value: Payload, pending: Int64?) throws {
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
        try db.execute("""
            UPDATE records SET pending = NULL, refused = ?
            WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '')
                AND kind = ? AND id = ? AND pending = ?
            """, [refused.map(Value.text) ?? .null] + space.key(kind, id) + [.integer(pending)])
    }

    public func activeSession() throws -> Data? {
        try db.first("SELECT data FROM active_session WHERE owner = ? AND space = ?", space.bindings) {
            $0.blob(0)
        }
    }

    public func setActiveSession(_ data: Data?) throws {
        if let data {
            try db.execute("INSERT OR REPLACE INTO active_session VALUES (?, ?, ?)", space.bindings + [.blob(data)])
        } else {
            try db.execute("DELETE FROM active_session WHERE owner = ? AND space = ?", space.bindings)
        }
    }

    public func saveUndo(_ data: Data) throws {
        try db.execute("INSERT INTO undo VALUES (?, ?, ?, ?)", space.bindings + [.integer(version), .blob(data)])
    }

    public func setLoadingMarker(_ marker: Data?) throws {
        if let marker {
            try db.execute("""
                INSERT INTO loading VALUES (?, ?, ?) ON CONFLICT DO UPDATE SET marker = excluded.marker
                """, space.bindings + [.blob(marker)])
        } else {
            try db.execute("DELETE FROM loading WHERE owner = ? AND space = ?", space.bindings)
        }
    }

    public func stage(_ kind: RecordKind, payload: String) throws {
        guard kind.set == .space else { throw StoreError.invalidRecord }
        let value = try Payload(payload)
        try db.execute("INSERT OR REPLACE INTO staged VALUES (?, ?, ?, ?, ?)",
                       space.bindings + [.text(kind.rawValue), value.id.binding, .text(payload)])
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
