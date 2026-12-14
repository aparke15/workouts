import Foundation
import SQLite3

public enum StoreError: Error, Equatable {
    case sqlite(Int32)
    case unsupportedVersion(Int64)
}

/// Keep one writer per store. A transaction cannot suspend between statements.
public actor WorkoutStore {
    private let database: Database

    public init(url: URL) throws {
        let database = try Database(url: url)
        try database.transaction {
            try database.execute("""
                CREATE TABLE IF NOT EXISTS migrations (version INTEGER PRIMARY KEY)
                """)
            let version = try database.integer("SELECT COALESCE(MAX(version), 0) FROM migrations")
            switch version {
            case 0:
                // v1 establishes only the migration ledger. #118 owns the workout schema.
                try database.execute("INSERT INTO migrations (version) VALUES (1)")
            case 1:
                break
            default:
                throw StoreError.unsupportedVersion(version)
            }
        }
        self.database = database
    }

    func transaction<T: Sendable>(_ body: @Sendable (Database) throws -> T) throws -> T {
        try database.transaction { try body(database) }
    }
}

final class Database {
    private let handle: OpaquePointer

    init(url: URL) throws {
        var connection: OpaquePointer?
        let code = sqlite3_open(url.path, &connection)
        guard code == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw StoreError.sqlite(code)
        }
        handle = connection
    }

    deinit {
        sqlite3_close(handle)
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func execute(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw StoreError.sqlite(code) }
    }

    func integer(_ sql: String) throws -> Int64 {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK else { throw StoreError.sqlite(code) }
        defer { sqlite3_finalize(statement) }
        let step = sqlite3_step(statement)
        guard step == SQLITE_ROW else { throw StoreError.sqlite(step) }
        return sqlite3_column_int64(statement, 0)
    }
}
