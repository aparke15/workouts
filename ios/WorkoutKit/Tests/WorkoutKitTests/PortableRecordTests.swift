import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

extension WorkoutStoreTests {
    func testPortableIDsAndDatesThroughPutStageAndReopen() async throws {
        let url = try temporaryStoreURL()
        let lone = RecordKey(utf16: [0xd800])
        let first = #"{"id":"\ud800","createdAt":0.5,"updatedAt":1.5,"deletedAt":2.5}"#
        let second = #"{"id":"\ufffd","createdAt":1e20,"updatedAt":1e21,"deletedAt":1e22}"#
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: .local) { tx in
                try tx.setLoadingMarker(Data([1]))
                for text in [first, second] {
                    try tx.stage(.programs, payload: text)
                    XCTAssertTrue(try tx.put(.programs, payload: text))
                    XCTAssertFalse(try tx.put(.programs, payload: text))
                }
                try tx.settle(.programs, key: lone, pending: 1)
            }
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            let a = try XCTUnwrap(tx.record(.programs, key: lone))
            let b = try XCTUnwrap(tx.record(.programs, id: "�"))
            XCTAssertEqual(a.payload, first)
            XCTAssertEqual(a.updatedAt, .real(1.5))
            XCTAssertEqual(a.deletedAt, .real(2.5))
            XCTAssertFalse(a.dirty)
            XCTAssertEqual(b.payload, second)
            XCTAssertEqual(b.updatedAt, .real(1e21))
            XCTAssertEqual(b.deletedAt, .real(1e22))
            XCTAssertTrue(b.dirty)
            let staged = try tx.db.rows("SELECT payload FROM staged", []) { $0.text(0) }
            XCTAssertEqual(Set(staged), [first, second])
        }
    }

    func testVersionTwoMigrationRecoveryAndRetry() async throws {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        for (index, step) in Database.migrations.prefix(2).enumerated() {
            try step(db, .local)
            try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
        }
        try db.enableWAL()
        let text = #"{"id":"p","updatedAt":9007199254740993,"future":42}"#
        try db.execute("""
            INSERT INTO records(owner, record_set, space, kind, id, payload, updated_at, refused)
            VALUES ('anonymous','space','local','programs','p',?,9007199254740993,'old')
            """, [.text(text)])
        try db.execute("INSERT INTO loading VALUES ('anonymous','local',x'00')")
        try db.execute("INSERT INTO staged VALUES ('anonymous','local','programs','p',?)", [.text(text)])
        // Fail the last table rebuild, after the original records table was dropped.
        try db.execute("CREATE TABLE staged_v2 (sentinel INTEGER)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 2)
        XCTAssertEqual(try db.integer("SELECT updated_at FROM records"), 9_007_199_254_740_993)
        try db.execute("DROP TABLE staged_v2")
        try db.execute("UPDATE shown_space SET version = 7")
        let store = try WorkoutStore(url: url)
        let original = try Database(url: url.appendingPathExtension("v2.recovery"), readOnly: true)
        XCTAssertEqual(try original.integer("SELECT version FROM shown_space"), 7)
        XCTAssertEqual(try original.integer("SELECT max(version) FROM migrations"), 2)
        XCTAssertEqual(try original.first("SELECT payload FROM records") { $0.text(0) }, text)
        try await store.command(in: .local) { tx in
            let row = try XCTUnwrap(tx.record(.programs, id: "p"))
            XCTAssertEqual(row.payload, text)
            XCTAssertEqual(row.refused, "old")
            XCTAssertEqual(row.updatedAt, 9_007_199_254_740_993)
            XCTAssertEqual(try tx.db.first("SELECT payload FROM staged") { $0.text(0) }, text)
            try tx.setLoadingMarker(nil)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 0)
            XCTAssertTrue(try tx.put(.programs, payload: #"{"id":"p","updatedAt":2.5}"#))
            XCTAssertEqual(try tx.record(.programs, id: "p")?.pending, 8)
        }
    }
}
