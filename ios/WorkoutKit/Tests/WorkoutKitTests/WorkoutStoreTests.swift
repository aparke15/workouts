import Foundation
import SQLite3
import XCTest
@testable import WorkoutStore

final class WorkoutStoreTests: XCTestCase {
    private func temporaryStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appending(path: "workout.sqlite")
    }

    func testMigratesEmptyStoreToVersionOneExactlyOnce() async throws {
        let url = try temporaryStoreURL()
        _ = try WorkoutStore(url: url)
        let reopened = try WorkoutStore(url: url)
        try await reopened.transaction { db in
            XCTAssertEqual(try db.integer("SELECT COUNT(*) FROM migrations"), 1)
            XCTAssertEqual(try db.integer("SELECT MAX(version) FROM migrations"), 1)
        }
    }

    func testRejectsUnversionedDatabaseWithoutAddingLedger() throws {
        let url = try temporaryStoreURL()
        do {
            let db = try Database(url: url)
            try db.execute("CREATE TABLE unrelated (value INTEGER)")
            try db.execute("INSERT INTO unrelated VALUES (42)")
        }
        XCTAssertThrowsError(try WorkoutStore(url: url)) { error in
            XCTAssertEqual(error as? StoreError, .unrecognizedDatabase)
        }
        let db = try Database(url: url)
        XCTAssertEqual(try db.integer("SELECT value FROM unrelated"), 42)
        XCTAssertEqual(try db.integer("SELECT COUNT(*) FROM sqlite_schema WHERE name = 'migrations'"), 0)
    }

    func testAutomaticRollbackPreservesSQLiteErrorAndReleasesWriter() throws {
        let db = try Database(url: temporaryStoreURL())
        try db.execute("CREATE TABLE sample (value INTEGER PRIMARY KEY)")
        XCTAssertThrowsError(try db.transaction {
            try db.execute("INSERT OR ROLLBACK INTO sample VALUES (1), (1)")
        }) { error in
            guard case StoreError.sqlite(let code, let extendedCode, let message) = error else {
                return XCTFail("Unexpected error \(error)")
            }
            XCTAssertEqual(code, SQLITE_CONSTRAINT)
            XCTAssertNotEqual(extendedCode, code)
            XCTAssertTrue(message.contains("sample.value"))
        }
        try db.transaction {
            XCTAssertEqual(try db.integer("SELECT COUNT(*) FROM sample"), 0)
        }
    }

    func testThrownErrorRollsBackAndReleasesWriter() async throws {
        enum Failure: Error { case injected }
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.transaction { db in
            try db.execute("CREATE TABLE sample (value INTEGER)")
        }
        do {
            try await store.transaction { db in
                try db.execute("INSERT INTO sample VALUES (42)")
                throw Failure.injected
            }
            XCTFail("Expected the injected error")
        } catch Failure.injected {}
        let count = try await store.transaction { db in
            try db.integer("SELECT COUNT(*) FROM sample")
        }
        XCTAssertEqual(count, 0)
    }

    func testCommitPersistsAfterReopen() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url)
            try await store.transaction { db in
                try db.execute("CREATE TABLE sample (value INTEGER)")
                try db.execute("INSERT INTO sample VALUES (42)")
            }
        }
        let reopened = try WorkoutStore(url: url)
        let value = try await reopened.transaction { db in
            try db.integer("SELECT value FROM sample")
        }
        XCTAssertEqual(value, 42)
    }

    func testRejectsNewerStoreWithoutChangingIt() throws {
        let url = try temporaryStoreURL()
        do {
            let db = try Database(url: url)
            try db.execute("CREATE TABLE migrations (version INTEGER PRIMARY KEY)")
            try db.execute("INSERT INTO migrations VALUES (2)")
        }
        XCTAssertThrowsError(try WorkoutStore(url: url)) { error in
            XCTAssertEqual(error as? StoreError, .unsupportedVersion(2))
        }
        let db = try Database(url: url)
        XCTAssertEqual(try db.integer("SELECT COUNT(*) FROM migrations"), 1)
        XCTAssertEqual(try db.integer("SELECT MAX(version) FROM migrations"), 2)
    }
}
