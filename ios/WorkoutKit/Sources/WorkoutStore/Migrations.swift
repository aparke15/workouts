import Foundation

extension Database {
    // Version n is the result of applying the first n steps. Append in release order.
    private static let migrations: [@Sendable (Database, ShownSpace) throws -> Void] = [
        { db, _ in
            try db.execute("CREATE TABLE migrations (version INTEGER PRIMARY KEY)")
        },
        { db, initialSpace in
            try db.execute("""
                CREATE TABLE shown_space (
                    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                    owner TEXT NOT NULL, space TEXT NOT NULL CHECK (space <> ''),
                    version INTEGER NOT NULL DEFAULT 0 CHECK (version >= 0)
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
                    CHECK ((record_set = 'account' AND space IS NULL) OR
                           (record_set = 'space' AND space IS NOT NULL AND space <> ''))
                ) STRICT
                """)
            try db.execute("CREATE UNIQUE INDEX cursor_key ON cursors(owner, record_set, ifnull(space, ''))")
        }
    ]

    func migrate(url: URL, initialSpace: ShownSpace) throws {
        try transaction {
            let version = try schemaVersion()
            if version > 0, version < Self.migrations.count {
                let recovery = url.appendingPathExtension("v\(version)-\(UUID().uuidString).recovery")
                let temporary = recovery.appendingPathExtension("partial")
                try Database(url: url, readOnly: true).backup(to: temporary)
                try FileManager.default.moveItem(at: temporary, to: recovery)
            }
            for index in version..<Self.migrations.count {
                try Self.migrations[index](self, initialSpace)
                try execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
            }
            guard try integer("""
                SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name IN
                ('shown_space', 'records', 'active_session', 'undo', 'loading', 'staged', 'cursors')
                """) == 7, try integer("SELECT count(*) FROM shown_space WHERE singleton = 1") == 1 else {
                throw StoreError.unrecognizedDatabase
            }
        }
    }

    private func schemaVersion() throws -> Int {
        if try integer("SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name = 'migrations'") == 0 {
            guard try integer("SELECT count(*) FROM sqlite_schema") == 0 else {
                throw StoreError.unrecognizedDatabase
            }
            return 0
        }
        let version = try integer("SELECT coalesce(max(version), 0) FROM migrations")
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
