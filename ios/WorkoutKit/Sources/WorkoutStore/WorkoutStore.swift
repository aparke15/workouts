import Foundation

/// Own one writer per store. Only the synchronous body runs between BEGIN and COMMIT.
public actor WorkoutStore {
    private let database: Database
    private let didCommit: @Sendable (Int64) -> Void

    /// initialSpace seeds a new store. Reopening never changes the shown space.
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

    @discardableResult
    public func command<T: Sendable>(
        in space: ShownSpace, _ body: @Sendable (borrowing StoreCommand) throws -> T
    ) throws -> T {
        try Task.checkCancellation()
        var committedVersion: Int64?
        let result = try database.transaction {
            guard let version = try database.first("""
                SELECT version FROM shown_space WHERE owner = ? AND space = ?
                """, space.bindings, read: { $0.integer(0) }) else { throw StoreError.wrongSpace }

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
    fileprivate let db: Database
    fileprivate let space: ShownSpace
    fileprivate let version: Int64

    public func record(_ kind: RecordKind, id: String) throws -> StoredRecord? {
        try db.first("""
            SELECT payload, updated_at, deleted_at, pending, refused FROM records
            WHERE owner = ? AND record_set = ? AND ifnull(space, '') = ifnull(?, '') AND kind = ? AND id = ?
            """, space.key(kind, id)) { row in
                guard let payload = row.text(0) else { throw StoreError.invalidRecord }
                return StoredRecord(payload: payload, updatedAt: row.integer(1),
                                    deletedAt: row.optionalInteger(2), pending: row.optionalInteger(3),
                                    refused: row.text(4))
            }
    }

    @discardableResult
    public func put(_ kind: RecordKind, payload: String) throws -> Bool {
        let value = try Payload(payload)
        if let old = try record(kind, id: value.id), try value.matches(old.payload) { return false }
        try db.execute("""
            INSERT INTO records(owner, record_set, space, kind, id, payload, updated_at, deleted_at, pending)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT DO UPDATE SET payload = excluded.payload, updated_at = excluded.updated_at,
                deleted_at = excluded.deleted_at, pending = excluded.pending, refused = NULL
            """, space.key(kind, value.id) + [
                .text(payload), .integer(value.updatedAt), value.deletedAt.map(Value.integer) ?? .null,
                .integer(version)
            ])
        return true
    }

    /// A reply for an earlier version cannot clear a newer edit.
    public func settle(_ kind: RecordKind, id: String, pending: Int64, refused: String? = nil) throws {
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
                       space.bindings + [.text(kind.rawValue), .text(value.id), .text(payload)])
    }

    public func setCursor(_ set: RecordSet, revision: Int64, knownKinds: [RecordKind]) throws {
        guard knownKinds.allSatisfy({ $0.set == set }) else { throw StoreError.invalidRecord }
        let kinds = try JSONEncoder().encode(knownKinds.map(\.rawValue))
        try db.execute("INSERT OR REPLACE INTO cursors VALUES (?, ?, ?, ?, ?)",
                       space.scope(set) + [.integer(revision), .text(String(decoding: kinds, as: UTF8.self))])
    }
}
