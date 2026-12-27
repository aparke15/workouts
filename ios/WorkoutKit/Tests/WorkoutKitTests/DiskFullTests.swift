import Foundation
import SQLite3
import XCTest
@testable import WorkoutStore

extension WorkoutStoreTests {
    func testDiskFullRollsBackRoundAndRetryCommitsOnce() async throws {
        let url = try temporaryStoreURL()
        let original = #"{"id":"next","goalReps":8,"updatedAt":1}"#
        let revised = #"{"id":"next","goalReps":9,"updatedAt":2}"#
        let first = #"{"id":"a","setPlanId":"one","done":true,"actualReps":9,"updatedAt":2}"#
        let before = Data("before round".utf8)
        let after = Data("resting".utf8)

        let overflowBytes: Int
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: .local) { command in
                try command.put(.setPlans, payload: original)
                try command.settle(.setPlans, id: "next", pending: 1)
                try command.setActiveSession(before)
                try command.saveUndo(Data([1]))
            }
            // A table rebuild can leave reusable pages even at max_page_count.
            overflowBytes = try await store.withWriter { db in
                Int(try db.integer("PRAGMA page_size") * (db.integer("PRAGMA freelist_count") + 2))
            }
        }

        let note = String(repeating: "x", count: overflowBytes)
        let second = #"{"id":"b","setPlanId":"two","done":true,"note":"\#(note)","updatedAt":2}"#

        @Sendable func logRound(_ command: borrowing StoreCommand) throws {
            do {
                try command.put(.setLogs, payload: first)
                try command.put(.setPlans, payload: revised)
                try command.setActiveSession(after)
                try command.saveUndo(before)
                XCTAssertEqual(try command.record(.setLogs, id: "a")?.pending, 2)
                XCTAssertEqual(try command.record(.setPlans, id: "next")?.pending, 2)
                XCTAssertEqual(try command.activeSession(), after)
            } catch {
                XCTFail("Round failed before the write requiring overflow pages: \(error)")
                throw error
            }
            try command.put(.setLogs, payload: second)
        }

        func assertBeforeRound(_ store: WorkoutStore) async throws {
            try await store.command(in: .local) { command in
                XCTAssertNil(try command.record(.setLogs, id: "a"))
                XCTAssertNil(try command.record(.setLogs, id: "b"))
                let plan = try XCTUnwrap(command.record(.setPlans, id: "next"))
                XCTAssertEqual(plan.payload, original)
                XCTAssertNil(plan.pending)
                XCTAssertFalse(plan.dirty)
                XCTAssertEqual(try command.activeSession(), before)
            }
            try await store.withWriter { db in
                XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), 1)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 1)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM undo"), 1)
                XCTAssertEqual(try db.first("SELECT data FROM undo WHERE sequence = 1") { $0.blob(0) }, Data([1]))
            }
        }

        do {
            let store = try WorkoutStore(url: url) { _ in XCTFail("Failed round published a commit") }
            try await assertBeforeRound(store)
            try await store.withWriter { db in
                // SQLite clamps a smaller limit to the current size of this connection's database.
                let pages = try db.integer("PRAGMA page_count")
                XCTAssertEqual(try db.integer("PRAGMA max_page_count = 1"), pages)
            }
            do {
                try await store.command(in: .local) { command in
                    try logRound(command)
                    XCTFail("The second logged set should require overflow pages")
                }
                XCTFail("Expected SQLITE_FULL")
            } catch StoreError.sqlite(let code, let extended, _) {
                XCTAssertEqual(code, SQLITE_FULL)
                XCTAssertEqual(extended, SQLITE_FULL)
            }
            try await assertBeforeRound(store)
        }

        // Reopening drops the connection-local page limit. Retry the identical command.
        let published = expectation(description: "Only the retry publishes version 2")
        published.assertForOverFulfill = true
        do {
            let store = try WorkoutStore(url: url) { version in
                XCTAssertEqual(version, 2)
                published.fulfill()
            }
            try await assertBeforeRound(store)
            try await store.command(in: .local, logRound)
        }
        await fulfillment(of: [published], timeout: 1)

        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { command in
            XCTAssertEqual(try command.record(.setLogs, id: "a")?.payload, first)
            XCTAssertEqual(try command.record(.setLogs, id: "b")?.payload, second)
            XCTAssertEqual(try command.record(.setPlans, id: "next")?.payload, revised)
            XCTAssertEqual(try command.activeSession(), after)
        }
        try await reopened.withWriter { db in
            XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), 2)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 3)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE dirty AND pending = 2"), 3)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM undo"), 2)
            XCTAssertEqual(try db.first("SELECT data FROM undo WHERE sequence = 2") { $0.blob(0) }, before)
        }
    }
}
