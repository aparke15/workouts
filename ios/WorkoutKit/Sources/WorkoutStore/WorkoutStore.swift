import Foundation
import SQLite3

public enum StoreError: Error, Equatable {
    case sqlite(code: Int32, extendedCode: Int32, message: String)
    case unusable
    case unrecognizedDatabase
    case unsupportedVersion(Int64)

    fileprivate static func failure(_ handle: OpaquePointer?, code: Int32) -> StoreError {
        guard let handle else {
            return .sqlite(code: code, extendedCode: code, message: String(cString: sqlite3_errstr(code)))
        }
        return .sqlite(
            code: code,
            extendedCode: sqlite3_extended_errcode(handle),
            message: String(cString: sqlite3_errmsg(handle))
        )
    }
}

/// Keep one writer per store. A transaction cannot suspend between statements.
public actor WorkoutStore {
    private let database: Database

    // Each step upgrades version n to n + 1. Append new steps in release order.
    private static let migrations: [@Sendable (Database) throws -> Void] = [
        { db in
            // v1 establishes only the ledger. Never claim an unrelated database.
            let otherTables = try db.integer("""
                SELECT COUNT(*) FROM sqlite_schema WHERE type = 'table' AND name != 'migrations'
                """)
            guard otherTables == 0 else { throw StoreError.unrecognizedDatabase }
        }
    ]

    public init(url: URL) throws {
        let database = try Database(url: url)
        try database.transaction {
            try database.execute("""
                CREATE TABLE IF NOT EXISTS migrations (version INTEGER PRIMARY KEY)
                """)
            var version = try database.integer("SELECT COALESCE(MAX(version), 0) FROM migrations")
            let target = Int64(Self.migrations.count)
            guard (0...target).contains(version) else {
                throw StoreError.unsupportedVersion(version)
            }
            while version < target {
                try Self.migrations[Int(version)](database)
                version += 1
                try database.execute("INSERT INTO migrations (version) VALUES (\(version))")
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
    private var isUsable = true

    init(url: URL) throws {
        var connection: OpaquePointer?
        let code = sqlite3_open(url.path, &connection)
        guard code == SQLITE_OK, let connection else {
            let error = StoreError.failure(connection, code: code)
            sqlite3_close(connection)
            throw error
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
            do {
                try execute("ROLLBACK")
            } catch {
                // SQLite may have already rolled back the failed statement's transaction.
                if sqlite3_get_autocommit(handle) == 0 {
                    isUsable = false
                    throw error
                }
            }
            throw error
        }
    }

    func execute(_ sql: String) throws {
        guard isUsable else { throw StoreError.unusable }
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw StoreError.failure(handle, code: code) }
    }

    func integer(_ sql: String) throws -> Int64 {
        guard isUsable else { throw StoreError.unusable }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK else { throw StoreError.failure(handle, code: code) }
        defer { sqlite3_finalize(statement) }
        let step = sqlite3_step(statement)
        guard step == SQLITE_ROW else { throw StoreError.failure(handle, code: step) }
        return sqlite3_column_int64(statement, 0)
    }
}
