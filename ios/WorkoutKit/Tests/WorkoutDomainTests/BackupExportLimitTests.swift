import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

extension PhoneBackupTests {
    private func requireSkipError(_ store: WorkoutStore, at: Int64, reason: String, count: JSON = 1) async throws {
        do {
            _ = try await store.exportPhoneBackup(in: .local, at: at)
            XCTFail("Returned a backup that would skip a row")
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) {
            XCTAssertEqual(skipped[reason], count)
        }
    }

    func testExportChecksWholeEncodedRowForEachSet() async throws {
        for kind in [RecordKind.programs, .accountSettings] {
            let store = try WorkoutStore(url: temporaryURL())
            let space = kind.set == .space
            let limit = space ? BackupRules.spaceBytes : BackupRules.accountBytes
            let key = space ? "notes" : "extra"
            var fields: JSON.Fields = ["id": "row", "updatedAt": 1, RecordKey(key): ""]
            if space {
                fields["name"] = "p"
                fields["weeks"] = 1
                fields["isTemplate"] = false
            }
            let overhead = try JSON.object(fields).jsonData().count
            for size in [limit - overhead, limit - overhead + 1, limit] {
                fields[key] = .string(String(repeating: "x", count: size))
                let row = JSON.object(fields)
                XCTAssertTrue(kind.isValid(row))
                try await store.command(in: .local) { try $0.write(kind, row) }
                if size == limit - overhead {
                    let data = try await store.exportPhoneBackup(in: .local, at: 100)
                    let preview = try await store.previewPhoneRestore(data, in: .local, includeAccount: true, now: 100)
                    XCTAssertNil(BackupRules.describeSkipped(preview.skipped))
                } else {
                    try await requireSkipError(store, at: 100, reason: "tooLarge")
                }
                try await store.command(in: .local) { tx in
                    let stored = try XCTUnwrap(tx.record(kind, id: "row"))
                    XCTAssertEqual(try JSON(json: Data(stored.payload.utf8)), row)
                    XCTAssertTrue(stored.dirty)
                }
            }
        }
    }

    func testExportFutureLimitIncludesExactHourAndCanRetry() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let hour = Double(BackupRules.maxAhead)
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "a", "updatedAt": .numeric(hour + 1)])
            try tx.write(.programs, ["id": "p", "updatedAt": .fraction(hour + 0.5), "deletedAt": 1])
        }
        try await requireSkipError(store, at: 0, reason: "future", count: 2)
        let data = try await store.exportPhoneBackup(in: .local, at: 1)
        let preview = try await store.previewPhoneRestore(data, in: .local, includeAccount: true, now: 1)
        XCTAssertNil(BackupRules.describeSkipped(preview.skipped))
    }

    func testExportCountsAllKindsAndTombstonesAtEachSetLimit() async throws {
        // Seed actual limits in one SQLite statement, avoiding 120,000 individual puts.
        for set in [RecordSet.space, .account] {
            let store = try WorkoutStore(url: temporaryURL())
            let limit = set == .space ? BackupRules.spaceRows : BackupRules.accountRows
            let first: RecordKind = set == .space ? .programs : .accountSettings
            let second: RecordKind = set == .space ? .days : .timers
            try await store.command(in: .local) { tx in
                try tx.seedTombstones(first, count: limit)
                try tx.checkBackupRowCounts()
                try tx.write(second, ["id": "extra", "updatedAt": 1, "deletedAt": 1])
            }
            do {
                _ = try await store.exportPhoneBackup(in: .local, at: 1)
                XCTFail("Export exceeded the aggregate limit")
            } catch PhoneBackupError.tooManyRows(let failed) {
                XCTAssertEqual(failed, set)
            }
        }
    }
}

extension PhoneBackupTests {
    func testWebByteLimitRoundsUnsafeIntegersOnlyForMeasurement() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let timestamp = JSON.integer(9_999_999_999_999_999)
        for length in [9_935, 9_936] {
            let row: JSON = ["id": "a", "updatedAt": 1, "createdAt": timestamp,
                             "extra": .string(String(repeating: "x", count: length))]
            XCTAssertEqual(try row.jsonData().count, length + 64)
            XCTAssertEqual(try row.webRowByteCount(), length + 65)
            try await store.command(in: .local) { try $0.write(.accountSettings, row) }
            if length == 9_935 {
                let data = try await store.exportPhoneBackup(in: .local, at: 1)
                XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("9999999999999999"))
            } else {
                try await requireSkipError(store, at: 1, reason: "tooLarge")
            }
        }
        let nested: JSON = ["extra": .array([timestamp, .integer(-9_999_999_999_999_999)])]
        XCTAssertEqual(try nested.webRowByteCount(), try nested.jsonData().count + 2)
    }

    func testWebByteLimitCountsExpandedLargeTimestamp() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let fixed = #"{"createdAt":100000000000000000000,"extra":"","id":"a","updatedAt":1}"#
        let row: JSON = ["id": "a", "updatedAt": 1, "createdAt": .fraction(1e20),
                         "extra": .string(String(repeating: "x", count: BackupRules.accountBytes - fixed.utf8.count + 1))]
        try await store.command(in: .local) { try $0.write(.accountSettings, row) }
        try await requireSkipError(store, at: 1, reason: "tooLarge")
        let numbers = JSON.array([.fraction(1e20), .fraction(1e-6), .fraction(1.2345678901234567e-5)])
        let encoded = try numbers.jsonData()
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self), "[100000000000000000000,0.000001,0.000012345678901234568]")
        XCTAssertEqual(try JSON(json: encoded), numbers)
    }
}

extension StoreCommand {
    func seedTombstones(_ kind: RecordKind, count: Int) throws {
        try db.execute("""
            WITH RECURSIVE numbers(i) AS (
                SELECT 1 UNION ALL SELECT i+1 FROM numbers WHERE i < ?
            )
            INSERT INTO records(owner, record_set, space, kind, id, payload, updated_at, deleted_at)
            SELECT ?, ?, ?, ?, CAST(i AS TEXT),
                json_object('id', CAST(i AS TEXT), 'updatedAt', 1, 'deletedAt', 1), 1, 1 FROM numbers
            """, [.integer(Int64(count))] + space.scope(kind.set) + [.text(kind.rawValue)])
    }
}
