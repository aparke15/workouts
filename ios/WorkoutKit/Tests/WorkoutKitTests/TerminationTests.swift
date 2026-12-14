#if os(macOS)
import Foundation
import XCTest
@testable import WorkoutStore

extension WorkoutStoreTests {
    func testKillBeforeCommit() async throws {
        try await checkTermination(afterCommit: false)
    }

    func testKillAfterCommit() async throws {
        try await checkTermination(afterCommit: true)
    }

    private func checkTermination(afterCommit: Bool) async throws {
        let environmentKey = "WORKOUTKIT_CHILD_STORE"
        if let path = ProcessInfo.processInfo.environment[environmentKey] {
            let store = try WorkoutStore(url: URL(fileURLWithPath: path)) { _ in
                if afterCommit { kill(getpid(), SIGKILL) }
            }
            try await store.command(in: .local) { command in
                try command.put(.programs, payload: #"{"id":"p","updatedAt":1,"deletedAt":1}"#)
                try command.put(.accountSettings, payload: #"{"id":"a","updatedAt":2}"#)
                try command.saveUndo(Data([1]))
                try command.setActiveSession(Data([2]))
                if !afterCommit { kill(getpid(), SIGKILL) }
            }
            return XCTFail("Child survived SIGKILL")
        }

        // Re-enter just this XCTest in a fresh process. The child signals itself
        // at the exact boundary, without timers or a race with the parent.
        let url = try temporaryStoreURL()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        let test = afterCommit ? "testKillAfterCommit" : "testKillBeforeCommit"
        child.arguments = ["xctest", "-XCTest", "WorkoutKitTests.WorkoutStoreTests/" + test,
                           Bundle(for: WorkoutStoreTests.self).bundlePath]
        var environment = ProcessInfo.processInfo.environment
        environment[environmentKey] = url.path
        child.environment = environment
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGKILL)

        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { command in
            XCTAssertEqual(try command.activeSession(), afterCommit ? Data([2]) : nil)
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
