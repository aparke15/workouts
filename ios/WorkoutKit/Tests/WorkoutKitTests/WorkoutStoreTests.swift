import Foundation
import SQLite3
import XCTest
@testable import WorkoutStore

final class WorkoutStoreTests: XCTestCase {
    func temporaryStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appending(path: "workout.sqlite")
    }

    func testMigratesEmptyStoreExactlyOnce() throws {
        let url = try temporaryStoreURL()
        _ = try WorkoutStore(url: url)
        _ = try WorkoutStore(url: url)
        let db = try Database(url: url)
        XCTAssertEqual(try db.integer("SELECT COUNT(*) FROM migrations"), 11)
        XCTAssertEqual(try db.integer("SELECT MAX(version) FROM migrations"), 11)
        XCTAssertTrue(try recoveryCopies(url).isEmpty)
    }

    private func files(_ url: URL, withExtension pathExtension: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == pathExtension }
    }

    private func recoveryCopies(_ url: URL) throws -> [URL] {
        try files(url, withExtension: "recovery")
    }

    private func fileNumber(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int)
    }

    // #116 shipped only the ledger. Add a sentinel table to detect data loss.
    private func versionOne(_ url: URL) throws -> Database {
        let db = try Database(url: url)
        try db.execute("CREATE TABLE migrations (version INTEGER PRIMARY KEY)")
        try db.execute("INSERT INTO migrations VALUES (1)")
        try db.execute("CREATE TABLE sentinel (value INTEGER)")
        try db.enableWAL()
        try db.execute("INSERT INTO sentinel VALUES (42)")
        return db
    }

    func testUpgradePreservesVersionOneDataIncludingUncheckpointedWAL() throws {
        let url = try temporaryStoreURL()
        let old = try versionOne(url)
        _ = try WorkoutStore(url: url)
        XCTAssertEqual(try old.integer("SELECT MAX(version) FROM migrations"), 11)
        XCTAssertEqual(try old.integer("SELECT value FROM sentinel"), 42)
        let copy = try Database(url: XCTUnwrap(recoveryCopies(url).first), readOnly: true)
        XCTAssertEqual(try copy.integer("SELECT MAX(version) FROM migrations"), 1)
        XCTAssertEqual(try copy.integer("SELECT value FROM sentinel"), 42)
    }

    func testFailedUpgradeRollsBackAndKeepsRecoverableOriginal() throws {
        let url = try temporaryStoreURL()
        let old = try versionOne(url)
        // Force a real DDL error partway through v2, after records was created.
        try old.execute("CREATE TABLE undo (original TEXT)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        let recovery = try XCTUnwrap(recoveryCopies(url).first)
        let first = try fileNumber(recovery)
        let previous = try FileHandle(forReadingFrom: recovery)
        defer { try? previous.close() }
        let original = try Data(contentsOf: recovery)
        try old.execute("UPDATE sentinel SET value = 73")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        let copies = try recoveryCopies(url)
        XCTAssertEqual(copies.map(\.lastPathComponent), ["workout.sqlite.v1.recovery"])
        XCTAssertNotEqual(try fileNumber(recovery), first)
        XCTAssertEqual(try previous.readToEnd(), original)
        XCTAssertTrue(try files(url, withExtension: "partial").isEmpty)
        for file in [url] + copies {
            let db = try Database(url: file, readOnly: true)
            XCTAssertEqual(try db.integer("SELECT MAX(version) FROM migrations"), 1)
            XCTAssertEqual(try db.integer("SELECT value FROM sentinel"), 73)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM sqlite_schema WHERE name = 'records'"), 0)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM undo"), 0)
        }
    }

    func testRetryReplacesCorruptRecoveryAndCleansOnlyStaleBackupFiles() throws {
        let url = try temporaryStoreURL()
        let old = try versionOne(url)
        let recovery = url.appendingPathExtension("v1.recovery")
        let partial = recovery.appendingPathExtension("partial")
        let unrelated = partial.appendingPathExtension("keep")
        let marker = Data("leave me alone".utf8)
        try marker.write(to: unrelated)
        try marker.write(to: recovery)
        try FileManager.default.createSymbolicLink(at: partial, withDestinationURL: unrelated)
        let sidecars = ["-wal", "-shm", "-journal"].map { URL(fileURLWithPath: partial.path + $0) }
        for file in sidecars { try marker.write(to: file) }

        _ = try WorkoutStore(url: url)
        XCTAssertEqual(try old.integer("SELECT MAX(version) FROM migrations"), 11)
        XCTAssertEqual(try Data(contentsOf: unrelated), marker)
        for file in [partial] + sidecars { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
        let copy = try Database(url: recovery, readOnly: true)
        XCTAssertEqual(try copy.integer("SELECT value FROM sentinel"), 42)
        XCTAssertEqual(try copy.integer("SELECT MAX(version) FROM migrations"), 1)
        XCTAssertEqual(try copy.first("PRAGMA journal_mode") { $0.text(0) }, "delete")
    }

    func testFailedRetryPreservesPreviousBackupAndDirectoryContents() throws {
        let url = try temporaryStoreURL()
        let old = try versionOne(url)
        try old.execute("CREATE TABLE undo (original TEXT)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        let recovery = try XCTUnwrap(recoveryCopies(url).first)
        let previous = try Data(contentsOf: recovery)
        try old.execute("DROP TABLE undo")
        try old.execute("UPDATE sentinel SET value = 99")

        let obstacle = recovery.appendingPathExtension("partial")
        let files = FileManager.default
        try files.createDirectory(at: obstacle, withIntermediateDirectories: false)
        let child = obstacle.appendingPathComponent("keep")
        try Data([1]).write(to: child)
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try Data(contentsOf: child), Data([1]))
        XCTAssertEqual(try Data(contentsOf: recovery), previous)
        XCTAssertEqual(try old.integer("SELECT MAX(version) FROM migrations"), 1)

        try files.removeItem(at: obstacle)
        _ = try WorkoutStore(url: url)
        let copy = try Database(url: recovery, readOnly: true)
        XCTAssertEqual(try copy.integer("SELECT value FROM sentinel"), 99)
        XCTAssertEqual(try copy.integer("SELECT MAX(version) FROM migrations"), 1)
    }

    func testFailedPublicationRemovesCompletedTemporaryBackup() throws {
        let url = try temporaryStoreURL()
        let old = try versionOne(url)
        let recovery = url.appendingPathExtension("v1.recovery")
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: false)
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertTrue(try files(url, withExtension: "partial").isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recovery.path))
        XCTAssertEqual(try old.integer("SELECT MAX(version) FROM migrations"), 1)
    }

    func testFailedBackupLeavesNoPartialFile() throws {
        let url = try temporaryStoreURL()
        let old = try versionOne(url)
        let partial = url.appendingPathExtension("v1.recovery.partial")
        // A directory at a sidecar path must stop the backup without being removed.
        let obstacle = URL(fileURLWithPath: partial.path + "-journal")
        try FileManager.default.createDirectory(at: obstacle, withIntermediateDirectories: false)
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: obstacle.path))
        XCTAssertTrue(try recoveryCopies(url).isEmpty)
        XCTAssertEqual(try old.integer("SELECT MAX(version) FROM migrations"), 1)

        // A killed process's leftover copy doesn't block the next attempt.
        try FileManager.default.removeItem(at: obstacle)
        try Data("not a database".utf8).write(to: partial)
        _ = try WorkoutStore(url: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        let copy = try Database(url: XCTUnwrap(recoveryCopies(url).first), readOnly: true)
        XCTAssertEqual(try copy.integer("SELECT value FROM sentinel"), 42)
    }

    func testWriterConfiguration() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.withWriter { db in
            XCTAssertEqual(try db.first("PRAGMA journal_mode") { $0.text(0) }, "wal")
            XCTAssertEqual(try db.integer("PRAGMA synchronous"), 2)
            XCTAssertEqual(try db.integer("PRAGMA fullfsync"), 1)
            XCTAssertEqual(try db.integer("PRAGMA foreign_keys"), 1)
            XCTAssertEqual(try db.integer("PRAGMA busy_timeout"), 5000)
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

    func testRejectsNewerStoreWithoutChangingIt() throws {
        let url = try temporaryStoreURL()
        do {
            let db = try Database(url: url)
            try db.execute("CREATE TABLE migrations (version INTEGER PRIMARY KEY)")
            try db.execute("INSERT INTO migrations VALUES (12)")
        }
        XCTAssertThrowsError(try WorkoutStore(url: url)) { error in
            XCTAssertEqual(error as? StoreError, .unsupportedVersion(12))
        }
        let db = try Database(url: url)
        XCTAssertEqual(try db.integer("SELECT COUNT(*) FROM migrations"), 1)
        XCTAssertEqual(try db.integer("SELECT MAX(version) FROM migrations"), 12)
    }

    func testRejectsIncompleteLedger() throws {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        try db.execute("CREATE TABLE migrations (version INTEGER PRIMARY KEY)")
        try db.execute("INSERT INTO migrations VALUES (2)")
        XCTAssertThrowsError(try WorkoutStore(url: url)) { error in
            XCTAssertEqual(error as? StoreError, .unrecognizedDatabase)
        }
        XCTAssertEqual(try db.integer("SELECT count(*) FROM migrations"), 1)
    }

    func testRejectsEmptyLedger() throws {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        try db.execute("CREATE TABLE migrations (version INTEGER PRIMARY KEY)")
        XCTAssertThrowsError(try WorkoutStore(url: url)) { error in
            XCTAssertEqual(error as? StoreError, .unrecognizedDatabase)
        }
        XCTAssertEqual(try db.integer("SELECT count(*) FROM sqlite_schema"), 1)
    }

    func testCaughtAutomaticRollbackCannotLeakAutocommitWrites() throws {
        let db = try Database(url: temporaryStoreURL())
        try db.execute("CREATE TABLE sample (value INTEGER PRIMARY KEY)")
        XCTAssertThrowsError(try db.transaction {
            XCTAssertThrowsError(try db.execute("INSERT OR ROLLBACK INTO sample VALUES (1), (1)"))
            try db.execute("INSERT INTO sample VALUES (2)")
        }) { error in
            XCTAssertEqual(error as? StoreError, .unusable)
        }
        XCTAssertEqual(try db.integer("SELECT count(*) FROM sample"), 0)
    }
}
