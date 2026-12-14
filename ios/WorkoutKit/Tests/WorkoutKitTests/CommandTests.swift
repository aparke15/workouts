import Foundation
import XCTest
@testable import WorkoutStore

private let program = #"{"id":"p","name":"Pull","weeks":2,"isTemplate":false,"updatedAt":1}"#

extension WorkoutStoreTests {
    func testThrownErrorRollsBackAndReleasesWriter() async throws {
        enum Failure: Error { case injected }
        let url = try temporaryStoreURL()
        let observed = expectation(description: "Only the retry publishes a version")
        observed.assertForOverFulfill = true
        let store = try WorkoutStore(url: url) { version in
            defer { observed.fulfill() }
            // Another connection must already see the complete commit.
            do {
                let db = try Database(url: url, readOnly: true)
                XCTAssertEqual(version, 1)
                XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), version)
                XCTAssertEqual(try db.integer("SELECT pending FROM records"), version)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM undo"), 1)
            } catch { XCTFail("Cannot read committed snapshot: \(error)") }
        }
        do {
            try await store.command(in: .local) { command in
                try command.put(.programs, payload: program)
                try command.saveUndo(Data([1]))
                throw Failure.injected
            }
            XCTFail("Expected the injected error")
        } catch Failure.injected {}
        try await store.command(in: .local) { command in
            XCTAssertNil(try command.record(.programs, id: "p"))
            try command.put(.programs, payload: program)
            try command.saveUndo(Data([1]))
        }
        await fulfillment(of: [observed], timeout: 1)
    }

    func testCancellationBeforeCommitRollsBackRecordSessionAndMarks() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL()) { _ in XCTFail("Unexpected commit") }
        let task = Task {
            try await store.command(in: .local) { command in
                try command.put(.programs, payload: program)
                try command.setActiveSession(Data([7]))
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        try await store.command(in: .local) { command in
            XCTAssertNil(try command.record(.programs, id: "p"))
            XCTAssertNil(try command.activeSession())
        }
    }

    func testWrongSpaceOrOwnerNeverRunsCommandEvenAfterReopen() async throws {
        let url = try temporaryStoreURL()
        _ = try WorkoutStore(url: url)
        let other = ShownSpace(owner: .account("anonymous"), id: "local")
        let store = try WorkoutStore(url: url, initialSpace: other)
        for wrong in [other, ShownSpace(owner: .anonymous, id: "other")] {
            do {
                try await store.command(in: wrong) { command in
                    XCTFail("Wrong space entered")
                    try command.put(.programs, payload: program)
                }
                XCTFail("Expected a space error")
            } catch StoreError.wrongSpace {}
        }
        let db = try Database(url: url)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 0)
        XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), 0)
    }

    func testReorderedKeysLeaveCleanAccountRowAndVersionAlone() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let original = #"{"id":"p","updatedAt":1,"future":{"a":true,"b":[1,null]}}"#
        try await store.command(in: .local) { command in
            try command.put(.accountSettings, payload: original)
            try command.put(.programs, payload: program)
        }
        try await store.command(in: .local) { command in
            try command.settle(.accountSettings, id: "p", pending: 1)
        }
        try await store.command(in: .local) { command in
            let reordered = #"{"future":{"b":[1,null],"a":true},"updatedAt":1,"id":"p"}"#
            XCTAssertFalse(try command.put(.accountSettings, payload: reordered))
            let clean = try XCTUnwrap(command.record(.accountSettings, id: "p"))
            XCTAssertFalse(clean.dirty)
            XCTAssertEqual(clean.payload, original)
            XCTAssertEqual(try command.record(.programs, id: "p")?.dirty, true)
        }
        let db = try Database(url: url)
        XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), 2)
        try await store.command(in: .local) { command in
            let changed = #"{"id":"p","updatedAt":1,"future":{"a":1,"b":[1,null]}}"#
            XCTAssertTrue(try command.put(.accountSettings, payload: changed))
        }
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE space IS NULL"), 1)
    }

    func testUnknownFieldsBoundTextAndInt64SurviveReopen() async throws {
        let url = try temporaryStoreURL()
        let payload = #"{"id":"a' OR 1=1;--","updatedAt":9007199254740993,"future":[null,{"x":"🦊\u0000"}]}"#
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: .local) { command in
                try command.put(.accountSettings, payload: payload)
                try command.setActiveSession(Data([0, 1, 255, 0]))
            }
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { command in
            let id = "a' OR 1=1;--"
            let row = try XCTUnwrap(command.record(.accountSettings, id: id))
            XCTAssertEqual(row.updatedAt, 9_007_199_254_740_993)
            XCTAssertEqual(row.payload, payload)
            XCTAssertNil(row.deletedAt)
            XCTAssertEqual(try command.activeSession(), Data([0, 1, 255, 0]))
            let adjacent = payload.replacingOccurrences(of: "0993", with: "0992")
            XCTAssertTrue(try command.put(.accountSettings, payload: adjacent))
        }
    }

    func testTombstoneAndRefusalPersistUntilEdited() async throws {
        let url = try temporaryStoreURL()
        let tombstone = #"{"id":"p","updatedAt":9007199254740991,"deletedAt":9007199254740991}"#
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: .local) { try $0.put(.programs, payload: program) }
            try await store.command(in: .local) { try $0.put(.programs, payload: tombstone) }
            try await store.command(in: .local) { command in
                try command.settle(.programs, id: "p", pending: 1)
                XCTAssertEqual(try command.record(.programs, id: "p")?.pending, 2)
                try command.settle(.programs, id: "p", pending: 2, refused: "synthetic")
            }
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { command in
            XCTAssertFalse(try command.put(.programs, payload: tombstone))
            let row = try XCTUnwrap(command.record(.programs, id: "p"))
            XCTAssertEqual(row.payload, tombstone)
            XCTAssertEqual(row.deletedAt, 9_007_199_254_740_991)
            XCTAssertEqual(row.refused, "synthetic")
            XCTAssertFalse(row.dirty)
            try command.put(.programs, payload: program)
            let edited = try XCTUnwrap(command.record(.programs, id: "p"))
            XCTAssertNil(edited.refused)
            XCTAssertNil(edited.deletedAt)
            XCTAssertTrue(edited.dirty)
        }
    }

    func testRejectsInvalidEnvelopeAndEmbeddedReplicationState() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL()) { _ in XCTFail("Unexpected commit") }
        try await store.command(in: .local) { command in
            for bad in [
                "{", "[]", "{}", #"{"id":"","updatedAt":1}"#, #"{"id":"a","updatedAt":true}"#,
                #"{"id":"a","updatedAt":1.2}"#, #"{"id":"a","updatedAt":-1}"#,
                #"{"id":"a","updatedAt":1,"deletedAt":"yesterday"}"#,
                #"{"id":"a","updatedAt":1,"dirty":1}"#, #"{"id":"a","updatedAt":1,"refused":"x"}"#,
                #"{"id":"a","updatedAt":1,"pending":false}"#
            ] {
                XCTAssertThrowsError(try command.put(.accountSettings, payload: bad)) { error in
                    XCTAssertEqual(error as? StoreError, .invalidRecord)
                }
            }
        }
    }

    func testStagingIsHiddenAndCursorsAreScoped() async throws {
        let url = try temporaryStoreURL()
        let shown = ShownSpace(owner: .account("u"), id: "s")
        let store = try WorkoutStore(url: url, initialSpace: shown)
        try await store.command(in: shown) { command in
            XCTAssertThrowsError(try command.stage(.programs, payload: program))
            try command.setLoadingMarker(Data([1]))
            try command.stage(.programs, payload: program)
            try command.setCursor(.space, revision: 7, knownKinds: [.programs])
            try command.setCursor(.account, revision: 3, knownKinds: [.bodyEntries])
            try command.setCursor(.account, revision: 4, knownKinds: [.bodyEntries, .timers])
        }
        let db = try Database(url: url)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM staged"), 1)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM cursors"), 2)
        XCTAssertEqual(try db.integer("SELECT revision FROM cursors WHERE space IS NULL"), 4)
        XCTAssertEqual(try db.integer("SELECT revision FROM cursors WHERE space = 's'"), 7)
        try await store.command(in: shown) { command in
            XCTAssertNil(try command.record(.programs, id: "p"))
            try command.setLoadingMarker(nil)
        }
        XCTAssertEqual(try db.integer("SELECT count(*) FROM staged"), 0)
    }
}
