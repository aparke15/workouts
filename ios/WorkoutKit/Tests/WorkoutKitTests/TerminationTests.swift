#if os(macOS)
import Foundation
import XCTest
@testable import WorkoutStore

/// Ends a child process exactly here. `kill` can return before the process
/// dies, and without the wait a child sometimes went on to commit first.
func killThisProcess() -> Never {
    kill(getpid(), SIGKILL)
    while true { sleep(1) }
}

extension WorkoutStoreTests {
    func testKillBeforeCommit() async throws {
        try await checkTermination(afterCommit: false)
    }

    func testKillAfterCommit() async throws {
        try await checkTermination(afterCommit: true)
    }

    private func checkTermination(afterCommit: Bool) async throws {
        let environmentKey = "WORKOUTKIT_CHILD_STORE"
        // Far more pages than the child's cache holds, so SQLite spills them into the WAL.
        let session = Data(repeating: 2, count: 1 << 20)
        if let path = ProcessInfo.processInfo.environment[environmentKey] {
            let store = try WorkoutStore(url: URL(fileURLWithPath: path)) { _ in
                if afterCommit { killThisProcess() }
            }
            try await store.withWriter { db in
                try db.execute("PRAGMA cache_size = 1")
                // Apple's SQLite otherwise holds pages back until the cache has 20,000.
                try db.execute("PRAGMA cache_spill = 1")
            }
            try await store.command(in: .local) { command in
                try command.put(.programs, payload: #"{"id":"p","updatedAt":1,"deletedAt":1}"#)
                try command.put(.accountSettings, payload: #"{"id":"a","updatedAt":2}"#)
                try command.saveUndo(Data([1]))
                try command.setActiveSession(session)
                if !afterCommit { killThisProcess() }
            }
            return XCTFail("Child survived SIGKILL")
        }

        // Re-enter just this XCTest in a fresh process. The child signals itself
        // at the exact boundary and goes no further, so the parent needs no timer.
        let url = try temporaryStoreURL()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        let test = afterCommit ? "testKillAfterCommit" : "testKillBeforeCommit"
        child.arguments = ["xctest", "-XCTest", "WorkoutKitTests.WorkoutStoreTests/" + test,
                           Bundle(for: WorkoutStoreTests.self).bundlePath]
        // Under xcodebuild or Xcode these would attach the child to the parent's test session.
        var environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("XCTest") && $0.key != "DYLD_INSERT_LIBRARIES"
        }
        environment[environmentKey] = url.path
        child.environment = environment
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGKILL)

        if !afterCommit {
            // Uncommitted frames reached the file, so reopening has something to discard.
            let wal = try FileManager.default.attributesOfItem(atPath: url.path + "-wal")
            XCTAssertGreaterThan(try XCTUnwrap(wal[.size] as? Int), session.count / 2)
        }

        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { command in
            XCTAssertEqual(try command.activeSession(), afterCommit ? session : nil)
            XCTAssertEqual(try command.record(.programs, id: "p")?.deletedAt, afterCommit ? 1 : nil)
            XCTAssertEqual(try command.record(.accountSettings, id: "a")?.updatedAt, afterCommit ? 2 : nil)
        }
        let db = try Database(url: url)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), afterCommit ? 2 : 0)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE dirty AND pending = 1"), afterCommit ? 2 : 0)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM undo"), afterCommit ? 1 : 0)
        XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), afterCommit ? 1 : 0)
    }
}
#endif
