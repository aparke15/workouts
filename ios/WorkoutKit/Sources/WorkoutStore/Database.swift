import Foundation
import SQLite3

public enum StoreError: Error, Equatable {
    case sqlite(code: Int32, extendedCode: Int32, message: String)
    case unusable
    case unrecognizedDatabase
    case unsupportedVersion(Int64)
    case wrongSpace
    case invalidRecord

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

enum Value {
    case text(String), integer(Int64), real(Double), blob(Data), null
}

struct Row: ~Copyable {
    fileprivate let statement: OpaquePointer

    func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }

    func timestamp(_ column: Int32) -> StoreTimestamp? {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER: .integer(integer(column))
        case SQLITE_FLOAT: .real(sqlite3_column_double(statement, column))
        default: nil
        }
    }

    func optionalInteger(_ column: Int32) -> Int64? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : integer(column)
    }

    func text(_ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    func blob(_ column: Int32) -> Data {
        // column_blob can convert the value, so ask for its length afterwards.
        guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
}

/// Confined to the writer actor after startup. Only literal SQL reaches prepare.
final class Database {
    let connectionID = UUID()
    let url: URL
    private let handle: OpaquePointer
    #if DEBUG
    // XCTest installs SQLite commit/update hooks on the writer connection
    // to interrupt the exact transaction boundary without polling.
    var testHandle: OpaquePointer { handle }
    #endif
    private var isUsable = true
    private var inTransaction = false
    private var apart: Int64 = 0

    init(url: URL, readOnly: Bool = false) throws {
        self.url = url
        var connection: OpaquePointer?
        var flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE
        #if os(iOS)
        // Apple's SQLite protects the database and the sidecar files it creates.
        flags |= SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
        #endif
        let code = sqlite3_open_v2(url.path, &connection, flags, nil)
        guard code == SQLITE_OK, let connection else {
            let error = StoreError.failure(connection, code: code)
            sqlite3_close(connection)
            throw error
        }
        handle = connection
        try execute("PRAGMA busy_timeout = 5000")
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA synchronous = FULL")
        try execute("PRAGMA fullfsync = ON")
    }

    deinit { sqlite3_close_v2(handle) }

    /// Rows written so far, without those written apart.
    var changes: Int64 { sqlite3_total_changes64(handle) - apart }

    /// Writes that are no part of the shown space. They leave `changes`, and
    /// so the space's version, as they were: an open page stays up to date.
    func apart(_ body: () throws -> Void) rethrows {
        let before = changes
        defer { apart += changes - before }
        try body()
    }

    func enableWAL() throws {
        guard try first("PRAGMA journal_mode = WAL", read: { $0.text(0) }) == "wal" else {
            throw StoreError.unusable
        }
    }

    /// Read from a second connection while BEGIN IMMEDIATE excludes concurrent writers.
    /// SQLite's backup API includes committed pages still in the WAL.
    func backup(to url: URL) throws {
        let copy = try Database(url: url)
        guard let backup = sqlite3_backup_init(copy.handle, "main", handle, "main") else {
            throw StoreError.failure(copy.handle, code: sqlite3_errcode(copy.handle))
        }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else {
            throw StoreError.failure(copy.handle, code: finish == SQLITE_OK ? step : finish)
        }
        // A standalone recovery file must open read-only without WAL sidecars.
        guard try copy.first("PRAGMA journal_mode = DELETE", read: { $0.text(0) }) == "delete" else {
            throw StoreError.unusable
        }
    }

    func transaction<T>(persistRemoval: Bool = false, _ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        inTransaction = true
        defer { inTransaction = false }
        do {
            let result = try body()
            // Once the server has revoked access, cancellation may delay
            // cleanup but cannot retract that decision.
            if !persistRemoval { try Task.checkCancellation() }
            try execute("COMMIT")
            return result
        } catch {
            if sqlite3_get_autocommit(handle) == 0 {
                do { try execute("ROLLBACK") }
                catch { isUsable = false }
            }
            throw error
        }
    }

    func execute(_ sql: StaticString, _ values: [Value] = []) throws {
        try prepared(sql, values) { statement in
            var code = sqlite3_step(statement)
            while code == SQLITE_ROW { code = sqlite3_step(statement) }
            guard code == SQLITE_DONE else { throw StoreError.failure(handle, code: code) }
        }
    }

    func integer(_ sql: StaticString, _ values: [Value] = []) throws -> Int64 {
        guard let value = try first(sql, values, read: { $0.integer(0) }) else {
            throw StoreError.unrecognizedDatabase
        }
        return value
    }

    func rows<T>(_ sql: StaticString, _ values: [Value], read: (borrowing Row) throws -> T) throws -> [T] {
        try prepared(sql, values) { statement in
            var result = [T]()
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { return result }
                guard code == SQLITE_ROW else { throw StoreError.failure(handle, code: code) }
                result.append(try read(Row(statement: statement)))
            }
        }
    }

    func first<T>(_ sql: StaticString, _ values: [Value] = [], read: (borrowing Row) throws -> T) throws -> T? {
        try prepared(sql, values) { statement in
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return nil }
            guard code == SQLITE_ROW else { throw StoreError.failure(handle, code: code) }
            return try read(Row(statement: statement))
        }
    }

    private func prepared<T>(
        _ sql: StaticString, _ values: [Value], perform: (OpaquePointer) throws -> T
    ) throws -> T {
        guard isUsable else { throw StoreError.unusable }
        // A disk error can roll back the whole transaction. Even if the caller
        // catches it, never let later statements run in autocommit mode.
        if inTransaction && sqlite3_get_autocommit(handle) != 0 { throw StoreError.unusable }
        var pointer: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql.description, -1, &pointer, nil)
        guard code == SQLITE_OK, let statement = pointer else {
            throw StoreError.failure(handle, code: code)
        }
        defer { sqlite3_finalize(statement) }
        precondition(sqlite3_bind_parameter_count(statement) == values.count, "Wrong number of bound values")

        // SQLITE_TRANSIENT asks SQLite to copy bytes before Swift ends the buffer's lifetime.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let text):
                result = text.withCString {
                    sqlite3_bind_text64(statement, index, $0, UInt64(text.utf8.count), transient, UInt8(SQLITE_UTF8))
                }
            case .integer(let number):
                result = sqlite3_bind_int64(statement, index, number)
            case .real(let number):
                result = sqlite3_bind_double(statement, index, number)
            case .blob(let data) where data.isEmpty:
                result = sqlite3_bind_zeroblob(statement, index, 0)
            case .blob(let data):
                result = data.withUnsafeBytes {
                    sqlite3_bind_blob64(statement, index, $0.baseAddress, UInt64($0.count), transient)
                }
            case .null:
                result = sqlite3_bind_null(statement, index)
            }
            guard result == SQLITE_OK else { throw StoreError.failure(handle, code: result) }
        }
        return try perform(statement)
    }
}
