import Darwin
import Foundation

extension Database {
    // Version n is the result of applying the first n steps. Append in release order.
    static let migrations: [@Sendable (Database, ShownSpace) throws -> Void] = [
        { db, _ in
            try db.execute("CREATE TABLE migrations (version INTEGER PRIMARY KEY)")
        },
        { db, initialSpace in
            try db.execute("""
                CREATE TABLE shown_space (
                    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                    owner TEXT NOT NULL, space TEXT NOT NULL CHECK (space <> ''),
                    version INTEGER NOT NULL DEFAULT 0 CHECK (version >= 0),
                    generation INTEGER NOT NULL DEFAULT 0 CHECK (generation >= 0)
                ) STRICT
                """)
            try db.execute("INSERT INTO shown_space(singleton, owner, space) VALUES (1, ?, ?)",
                           initialSpace.bindings)
            try db.execute("""
                CREATE TABLE records (
                    owner TEXT NOT NULL, record_set TEXT NOT NULL, space TEXT,
                    kind TEXT NOT NULL, id TEXT NOT NULL,
                    payload TEXT NOT NULL CHECK (json_valid(payload) AND json_type(payload) = 'object'),
                    updated_at INTEGER NOT NULL, deleted_at INTEGER,
                    pending INTEGER, refused TEXT,
                    dirty INTEGER GENERATED ALWAYS AS (pending IS NOT NULL) VIRTUAL,
                    program_id TEXT AS (CASE WHEN kind = 'programs' THEN id ELSE json_extract(payload, '$.programId') END),
                    day_id TEXT AS (json_extract(payload, '$.dayId')),
                    history_at INTEGER AS (CASE kind
                        WHEN 'workouts' THEN json_extract(payload, '$.startedAt')
                        WHEN 'setLogs' THEN json_extract(payload, '$.date') END),
                    CHECK (pending IS NULL OR refused IS NULL),
                    CHECK ((record_set = 'account' AND space IS NULL) OR
                           (record_set = 'space' AND space IS NOT NULL AND space <> ''))
                ) STRICT
                """)
            // SQLite treats two NULLs as distinct in an ordinary composite unique index.
            try db.execute("""
                CREATE UNIQUE INDEX record_key ON records(owner, record_set, ifnull(space, ''), kind, id)
                """)
            try db.execute("CREATE INDEX program_records ON records(owner, space, program_id, kind)")
            try db.execute("CREATE INDEX day_records ON records(owner, space, day_id, kind)")
            try db.execute("CREATE INDEX history ON records(owner, space, kind, history_at)")
            try db.execute("""
                CREATE TABLE active_session (
                    owner TEXT NOT NULL, space TEXT NOT NULL, data BLOB NOT NULL,
                    PRIMARY KEY(owner, space)
                ) STRICT
                """)
            try db.execute("""
                CREATE TABLE undo (
                    owner TEXT NOT NULL, space TEXT NOT NULL, sequence INTEGER NOT NULL, data BLOB NOT NULL,
                    PRIMARY KEY(owner, space, sequence)
                ) STRICT
                """)
            try db.execute("""
                CREATE TABLE loading (
                    owner TEXT NOT NULL, space TEXT NOT NULL, marker BLOB NOT NULL,
                    PRIMARY KEY(owner, space)
                ) STRICT
                """)
            try db.execute("""
                CREATE TABLE staged (
                    owner TEXT NOT NULL, space TEXT NOT NULL, kind TEXT NOT NULL, id TEXT NOT NULL,
                    payload TEXT NOT NULL CHECK (json_valid(payload)),
                    PRIMARY KEY(owner, space, kind, id),
                    FOREIGN KEY(owner, space) REFERENCES loading(owner, space) ON DELETE CASCADE
                ) STRICT
                """)
            try db.execute("""
                CREATE TABLE cursors (
                    owner TEXT NOT NULL, record_set TEXT NOT NULL, space TEXT,
                    revision INTEGER NOT NULL CHECK (revision >= 0), known_kinds TEXT NOT NULL,
                    catch_up_until INTEGER CHECK (catch_up_until >= 0), catch_up_known TEXT,
                    CHECK (catch_up_known IS NULL OR catch_up_until IS NOT NULL),
                    CHECK ((record_set = 'account' AND space IS NULL) OR
                           (record_set = 'space' AND space IS NOT NULL AND space <> ''))
                ) STRICT
                """)
            try db.execute("CREATE UNIQUE INDEX cursor_key ON cursors(owner, record_set, ifnull(space, ''))")
        },
        { db, _ in
            // SQLite STRICT INTEGER cannot hold the web's fractional dates.
            // ANY avoids converting exact Int64 values to REAL on upgrade.
            try db.execute("ALTER TABLE records RENAME TO records_v2")
            try db.execute("""
                CREATE TABLE records (
                    owner TEXT NOT NULL, record_set TEXT NOT NULL, space TEXT,
                    kind TEXT NOT NULL, id ANY NOT NULL CHECK (typeof(id) IN ('text','blob')),
                    payload TEXT NOT NULL CHECK (json_valid(payload) AND json_type(payload) = 'object'),
                    updated_at ANY NOT NULL CHECK (typeof(updated_at) IN ('integer','real')),
                    deleted_at ANY CHECK (typeof(deleted_at) IN ('integer','real','null')),
                    pending INTEGER, refused TEXT,
                    dirty INTEGER GENERATED ALWAYS AS (pending IS NOT NULL) VIRTUAL,
                    program_id ANY, day_id ANY,
                    history_at ANY AS (CASE kind
                        WHEN 'workouts' THEN json_extract(payload, '$.startedAt')
                        WHEN 'setLogs' THEN json_extract(payload, '$.date') END),
                    CHECK (pending IS NULL OR refused IS NULL),
                    CHECK ((record_set = 'account' AND space IS NULL) OR
                           (record_set = 'space' AND space IS NOT NULL AND space <> ''))
                ) STRICT
                """)
            // Derive references from the original JSON, including escaped
            // surrogates and embedded NULs that json_extract may repair.
            let _: [Void] = try db.rows("SELECT rowid, kind, payload FROM records_v2", []) { row in
                guard let kind = row.text(1), let text = row.text(2) else { throw StoreError.invalidRecord }
                let payload = try Payload(text)
                try db.execute("""
                    INSERT INTO records(owner, record_set, space, kind, id, payload, updated_at, deleted_at,
                                        pending, refused, program_id, day_id)
                    SELECT owner, record_set, space, kind, id, payload, updated_at, deleted_at, pending, refused, ?, ?
                    FROM records_v2 WHERE rowid = ?
                    """, [kind == "programs" ? payload.id.binding : payload.reference("programId"),
                          payload.reference("dayId"), .integer(row.integer(0))])
            }
            try db.execute("DROP TABLE records_v2")
            try db.execute("CREATE UNIQUE INDEX record_key ON records(owner, record_set, ifnull(space, ''), kind, id)")
            try db.execute("CREATE INDEX program_records ON records(owner, space, program_id, kind)")
            try db.execute("CREATE INDEX day_records ON records(owner, space, day_id, kind)")
            try db.execute("CREATE INDEX history ON records(owner, space, kind, history_at)")
            try db.execute("ALTER TABLE staged RENAME TO staged_v2")
            try db.execute("""
                CREATE TABLE staged (
                    owner TEXT NOT NULL, space TEXT NOT NULL, kind TEXT NOT NULL,
                    id ANY NOT NULL CHECK (typeof(id) IN ('text','blob')),
                    payload TEXT NOT NULL CHECK (json_valid(payload)),
                    PRIMARY KEY(owner, space, kind, id),
                    FOREIGN KEY(owner, space) REFERENCES loading(owner, space) ON DELETE CASCADE
                ) STRICT
                """)
            try db.execute("INSERT INTO staged SELECT * FROM staged_v2")
            try db.execute("DROP TABLE staged_v2")
        },
        { db, _ in
            try db.execute("""
                CREATE TABLE sync_regeneration (
                    owner TEXT NOT NULL, space TEXT NOT NULL,
                    program_id ANY NOT NULL CHECK (typeof(program_id) IN ('text','blob')),
                    PRIMARY KEY(owner, space, program_id)
                ) STRICT
                """)
            // v3 did not record which programs a failed ordinary round
            // touched. Reconcile loaded account spaces after their next
            // complete pull, never while upgrading an offline database.
            try db.execute("""
                INSERT INTO sync_regeneration
                SELECT p.owner, p.space, p.id FROM records p
                WHERE p.owner <> 'anonymous' AND p.kind = 'programs' AND p.deleted_at IS NULL
                    AND EXISTS (SELECT 1 FROM cursors c WHERE c.owner = p.owner AND c.space = p.space)
                """)
        }
    ]

    func migrate(url: URL, initialSpace: ShownSpace) throws {
        try transaction {
            let version = try schemaVersion()
            if version > 0, version < Self.migrations.count {
                try keepRecoveryCopy(of: url, version: version)
            }
            for index in version..<Self.migrations.count {
                try Self.migrations[index](self, initialSpace)
                try execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
            }
            guard try integer("""
                SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name IN
                ('shown_space', 'records', 'active_session', 'undo', 'loading', 'staged', 'cursors', 'sync_regeneration')
                """) == 8, try integer("SELECT count(*) FROM shown_space WHERE singleton = 1") == 1 else {
                throw StoreError.unrecognizedDatabase
            }
        }
    }

    /// BEGIN IMMEDIATE serializes attempts. Even a failed upgrade may be followed
    /// by more writes from the old app before the next attempt.
    private func keepRecoveryCopy(of url: URL, version: Int) throws {
        let recovery = url.appendingPathExtension("v\(version).recovery")
        let temporary = recovery.appendingPathExtension("partial")

        // A killed backup may leave SQLite sidecars. Unlink only these names:
        // never follow a symlink or recursively remove a directory.
        func removeTemporaryFiles() throws {
            for suffix in ["", "-journal", "-wal", "-shm"] {
                if unlink(temporary.path + suffix) != 0, errno != ENOENT {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }

        try removeTemporaryFiles()
        defer { try? removeTemporaryFiles() }
        try Database(url: url, readOnly: true).backup(to: temporary)
        // A same-directory rename publishes the complete standalone file atomically.
        guard rename(temporary.path, recovery.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func schemaVersion() throws -> Int {
        if try integer("SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name = 'migrations'") == 0 {
            guard try integer("SELECT count(*) FROM sqlite_schema") == 0 else {
                throw StoreError.unrecognizedDatabase
            }
            return 0
        }
        guard try integer("SELECT count(*) FROM migrations") > 0 else {
            throw StoreError.unrecognizedDatabase
        }
        let version = try integer("SELECT max(version) FROM migrations")
        guard (1...Int64(Self.migrations.count)).contains(version) else {
            throw StoreError.unsupportedVersion(version)
        }
        guard try integer("SELECT count(*) FROM migrations") == version,
              try integer("SELECT min(version) FROM migrations") == 1 else {
            throw StoreError.unrecognizedDatabase
        }
        return Int(version)
    }
}
