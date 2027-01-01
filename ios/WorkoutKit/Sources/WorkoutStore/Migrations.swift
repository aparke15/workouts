import Darwin
import Foundation
import WorkoutDomain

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
        },
        { db, _ in
            try db.execute("""
                ALTER TABLE sync_regeneration ADD COLUMN editing_week INTEGER CHECK (editing_week > 0)
                """)
            try db.backfillEditingWeeks()
            // A quick swap during reconciliation hides the open slots
            // locally until give-back or an authorized settlement.
            try db.execute("""
                CREATE TABLE sync_swapped_plans (
                    owner TEXT NOT NULL, space TEXT NOT NULL, program_id ANY NOT NULL,
                    replacement ANY NOT NULL, plan_id ANY NOT NULL, giver ANY NOT NULL, week INTEGER NOT NULL,
                    PRIMARY KEY(owner, space, program_id, replacement, plan_id),
                    FOREIGN KEY(owner, space, program_id)
                        REFERENCES sync_regeneration(owner, space, program_id) ON DELETE CASCADE
                ) STRICT
                """)
        },
        { db, _ in
            // Only the exact live source of an interrupted swap may
            // be hidden again on a forced replay. Never infer identity
            // from a reused plan ID alone.
            try db.execute("ALTER TABLE sync_swapped_plans ADD COLUMN source TEXT")
            try db.execute("""
                UPDATE sync_swapped_plans AS s SET source = (
                    SELECT payload FROM records WHERE owner = s.owner AND space = s.space
                        AND program_id = s.program_id AND kind = 'setPlans'
                        AND id = s.plan_id AND deleted_at IS NULL
                )
                """)
            try db.execute("DELETE FROM sync_swapped_plans WHERE source IS NULL")
            try db.execute("CREATE INDEX swapped_slot ON sync_swapped_plans(owner, space, plan_id)")
            try db.execute("""
                CREATE TABLE sync_returned_plans (
                    owner TEXT NOT NULL, space TEXT NOT NULL, program_id ANY NOT NULL,
                    plan_id ANY NOT NULL, draft TEXT NOT NULL,
                    PRIMARY KEY(owner, space, program_id, plan_id),
                    FOREIGN KEY(owner, space, program_id)
                        REFERENCES sync_regeneration(owner, space, program_id) ON DELETE CASCADE
                ) STRICT
                """)
        },
        { db, _ in
            // A swap can start before any sync work exists. Its original
            // slots belong to the replacement, not to a replication pass.
            try db.execute("""
                CREATE TABLE workout_swap_slots (
                    owner TEXT NOT NULL, space TEXT NOT NULL, program_id ANY NOT NULL,
                    replacement ANY NOT NULL, created_at INTEGER NOT NULL, giver ANY NOT NULL,
                    week INTEGER NOT NULL, plan_id ANY NOT NULL, source TEXT NOT NULL, deletion TEXT,
                    PRIMARY KEY(owner, space, program_id, replacement, plan_id)
                ) STRICT
                """)
            try db.execute("CREATE INDEX swap_replacement ON workout_swap_slots(owner, space, replacement)")
            try db.execute("ALTER TABLE sync_returned_plans ADD COLUMN deletion TEXT")
            try db.execute("ALTER TABLE sync_returned_plans ADD COLUMN local_log TEXT")
            // A live v6 link still has the source. Completed deletions
            // with no link cannot safely be inferred from a set count.
            try db.execute("""
                INSERT INTO workout_swap_slots
                SELECT s.owner, s.space, s.program_id, s.replacement, json_extract(r.payload, '$.createdAt'),
                    s.giver, s.week, s.plan_id, s.source, NULL
                FROM sync_swapped_plans s JOIN records r ON r.owner = s.owner AND r.space = s.space
                    AND r.program_id = s.program_id AND r.id = s.replacement AND r.kind = 'exercises'
                WHERE s.source IS NOT NULL AND r.deleted_at IS NULL
                    AND json_type(r.payload, '$.createdAt') = 'integer'
                    AND typeof(json_extract(r.payload, '$.createdAt')) = 'integer'
                """)
        },
        { db, _ in
            // A plan decision can outlive the completed pull. Clearing
            // the regeneration queue must not release its dependent log.
            try db.execute("ALTER TABLE sync_returned_plans RENAME TO returned_v7")
            try db.execute("""
                CREATE TABLE sync_returned_plans (
                    owner TEXT NOT NULL, space TEXT NOT NULL, program_id ANY NOT NULL,
                    plan_id ANY NOT NULL, draft TEXT NOT NULL, deletion TEXT, local_log TEXT,
                    promote INTEGER NOT NULL CHECK (promote IN (0, 1)),
                    PRIMARY KEY(owner, space, program_id, plan_id)
                ) STRICT
                """)
            try db.execute("""
                INSERT INTO sync_returned_plans
                SELECT owner, space, program_id, plan_id, draft, deletion, local_log, 1 FROM returned_v7
                """)
            try db.execute("DROP TABLE returned_v7")
            try db.execute("CREATE INDEX returned_slot ON sync_returned_plans(owner, space, plan_id)")
            // A permission reset deletes pending exercises directly.
            // Remove only the corresponding swap relationships, atomically.
            try db.execute("""
                CREATE TRIGGER forget_removed_swap AFTER DELETE ON records WHEN OLD.kind = 'exercises'
                BEGIN
                    DELETE FROM workout_swap_slots
                    WHERE owner = OLD.owner AND space = OLD.space AND program_id = OLD.program_id
                        AND (replacement = OLD.id OR giver = OLD.id);
                    DELETE FROM sync_swapped_plans
                    WHERE owner = OLD.owner AND space = OLD.space AND program_id = OLD.program_id
                        AND (replacement = OLD.id OR giver = OLD.id);
                END
                """)
            try db.execute("""
                CREATE TRIGGER forget_removed_return_log AFTER DELETE ON records WHEN OLD.kind = 'setLogs'
                BEGIN
                    UPDATE sync_returned_plans SET local_log = NULL
                    WHERE owner = OLD.owner AND space = OLD.space AND program_id = OLD.program_id
                        AND local_log = OLD.payload;
                END
                """)
            try db.execute("""
                CREATE TRIGGER forget_superseded_return_log AFTER UPDATE OF payload ON records
                WHEN OLD.kind = 'setLogs' AND (NEW.deleted_at IS NOT NULL OR NEW.pending IS NULL)
                BEGIN
                    UPDATE sync_returned_plans SET local_log = NULL
                    WHERE owner = OLD.owner AND space = OLD.space AND program_id = OLD.program_id
                        AND local_log = OLD.payload;
                END
                """)
            try db.execute("""
                DELETE FROM workout_swap_slots AS s WHERE NOT EXISTS (
                    SELECT 1 FROM records r WHERE r.owner = s.owner AND r.space = s.space
                        AND r.program_id = s.program_id AND r.id = s.replacement
                        AND r.kind = 'exercises' AND r.deleted_at IS NULL)
                """)
        },
        { db, _ in
            // A sent destructive request can outlive both the task and
            // the app. Resume only that decision, under the same scope.
            try db.execute("""
                CREATE TABLE restored_programs (
                    owner TEXT NOT NULL, space TEXT NOT NULL, PRIMARY KEY(owner, space)
                ) STRICT
                """)
            try db.execute("""
                CREATE TABLE lifecycle_pending (
                    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                    owner TEXT NOT NULL, space TEXT NOT NULL, generation INTEGER NOT NULL,
                    action TEXT NOT NULL, request TEXT NOT NULL
                ) STRICT
                """)
        },
        { db, _ in
            // Local provenance only. Old generated timestamps cannot recover
            // the original choice, so never infer markers from pre-v10 rows.
            try db.execute("""
                CREATE TABLE restored_goals (
                    owner TEXT NOT NULL, space TEXT NOT NULL, plan_id ANY NOT NULL, value TEXT NOT NULL,
                    PRIMARY KEY(owner, space, plan_id)
                ) STRICT
                """)
            try db.execute("ALTER TABLE staged ADD COLUMN revision INTEGER")
        },
        { db, _ in
            // Non-secret correlation only. A row requires a live authorization
            // even while the matching credential remains in Keychain.
            try db.execute("""
                CREATE TABLE account_session (
                    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                    instance TEXT NOT NULL,
                    phase TEXT NOT NULL CHECK (phase IN ('active', 'denied', 'signOut', 'clearing'))
                ) STRICT
                """)
        },
        { db, _ in
            // One local stopwatch per owner. Saved prescriptions remain
            // ordinary account records. Neither space nor workout owns a run.
            try db.execute("""
                CREATE TABLE standalone_runs (
                    owner TEXT PRIMARY KEY, data BLOB NOT NULL
                ) STRICT
                """)
        },
        { db, _ in
            // About this phone's storage, so never a synced record. A saved
            // file and "Later" stay through a sign-out. The last sync goes
            // with its account (web LAST_EXPORT, SNOOZED_UNTIL, LAST_SYNCED).
            try db.execute("""
                CREATE TABLE backup_times (
                    singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                    exported_at INTEGER, snoozed_until INTEGER, synced_owner TEXT, synced_at INTEGER,
                    CHECK ((synced_owner IS NULL) = (synced_at IS NULL))
                ) STRICT
                """)
            try db.execute("INSERT INTO backup_times(singleton) VALUES (1)")
        },
        { db, _ in
            // The shown space as the server last described it. Without it an
            // offline launch stays closed, so older stores need one connection.
            try db.execute("ALTER TABLE account_session ADD COLUMN membership TEXT")
        },
        { db, _ in
            // The shared exercise library (SharedLibraryStore.swift). Keyed by
            // account, not space: a waiting suggestion belongs to who made it.
            try db.execute("""
                CREATE TABLE shared_library (
                    owner TEXT PRIMARY KEY CHECK (owner <> 'anonymous'),
                    entries TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(entries)),
                    outbox TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(outbox)),
                    fetched_at INTEGER
                ) STRICT
                """)
        }
    ]

    // V4 could lose the week when a discard removed a replacement.
    // Require a matching giver edit and missing sets to avoid thawing
    // previously settled history. Compare IDs in the domain, since SQLite
    // JSON extraction may normalize unpaired surrogates.
    private func backfillEditingWeeks() throws {
        let candidates = try rows("""
            SELECT q.rowid, r.payload FROM sync_regeneration q JOIN records r
                ON r.owner = q.owner AND r.space = q.space AND r.program_id = q.program_id
                AND r.kind = 'exercises' AND r.deleted_at IS NOT NULL
            WHERE json_type(r.payload, '$.swapOf') = 'text'
            """, []) { ($0.integer(0), $0.blob(1)) }
        for (key, bytes) in candidates {
            let swap = try RecordValue(json: bytes)
            guard let giver = swap["swapOf"].key, let week = swap["activeFromWeek"].int,
                  week > 0, swap["activeUntilWeek"].int == week,
                  let row = try first("""
                    SELECT r.payload FROM sync_regeneration q JOIN records r
                        ON r.owner = q.owner AND r.space = q.space AND r.program_id = q.program_id
                    WHERE q.rowid = ? AND r.kind = 'exercises' AND r.id = ? AND r.deleted_at IS NULL
                    """, [.integer(key), giver.binding], read: { $0.blob(0) })
            else { continue }
            let exercise = try RecordValue(json: row)
            guard exercise["updatedAt"] == swap["deletedAt"], exercise["dayId"] == swap["dayId"] else { continue }
            let live = try rows("""
                SELECT p.payload FROM sync_regeneration q JOIN records p
                    ON p.owner = q.owner AND p.space = q.space AND p.program_id = q.program_id
                WHERE q.rowid = ? AND p.kind = 'setPlans' AND p.deleted_at IS NULL
                    AND json_extract(p.payload, '$.week') = ?
                """, [.integer(key), .integer(Int64(week))]) { row in
                    try RecordValue(json: row.blob(0))["exerciseId"].key == giver
                }.filter { $0 }.count
            if live < exercise.setCount(week: week) {
                try execute("""
                    UPDATE sync_regeneration SET editing_week = ?
                    WHERE rowid = ? AND (editing_week IS NULL OR editing_week > ?)
                    """, [.integer(Int64(week)), .integer(key), .integer(Int64(week))])
            }
        }
    }

    func migrate(initialSpace: ShownSpace) throws {
        try transaction {
            let version = try schemaVersion()
            if version > 0, version < Self.migrations.count {
                try keepRecoveryCopy(version: version)
            }
            for index in version..<Self.migrations.count {
                try Self.migrations[index](self, initialSpace)
                try execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
            }
            guard try integer("""
                SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name IN
                ('shown_space', 'records', 'active_session', 'undo', 'loading', 'staged', 'cursors', 'sync_regeneration', 'sync_swapped_plans', 'sync_returned_plans',
                 'workout_swap_slots', 'lifecycle_pending', 'restored_programs', 'restored_goals', 'account_session', 'standalone_runs', 'backup_times', 'shared_library')
                """) == 18, try integer("SELECT count(*) FROM shown_space WHERE singleton = 1") == 1 else {
                throw StoreError.unrecognizedDatabase
            }
        }
    }

    private func recoveryURL(version: Int) -> URL {
        url.appendingPathExtension("v\(version).recovery")
    }

    // A killed backup may leave SQLite sidecars. Unlink only these names:
    // never follow a symlink or recursively remove a directory.
    private func unlinkRecoveryFiles(at copy: URL) throws {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            if unlink(copy.path + suffix) != 0, errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    /// Every version since v2 can hold account rows. Include the current
    /// version in case a newer build attempted an upgrade and rolled back.
    /// The writer holds BEGIN IMMEDIATE until the removal marker is cleared.
    func discardAccountRecoveryCopies() throws {
        for version in 2...Self.migrations.count {
            let copy = recoveryURL(version: version)
            try unlinkRecoveryFiles(at: copy)
            try unlinkRecoveryFiles(at: copy.appendingPathExtension("partial"))
        }
    }

    /// BEGIN IMMEDIATE serializes attempts. Even a failed upgrade may be followed
    /// by more writes from the old app before the next attempt.
    private func keepRecoveryCopy(version: Int) throws {
        let recovery = recoveryURL(version: version)
        let temporary = recovery.appendingPathExtension("partial")
        try unlinkRecoveryFiles(at: temporary)
        defer { try? unlinkRecoveryFiles(at: temporary) }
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
