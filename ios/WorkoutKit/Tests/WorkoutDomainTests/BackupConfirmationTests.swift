import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

extension PhoneBackupTests {
    private func review(_ rows: [RecordKind: [JSON]], in store: WorkoutStore, at: Int64 = 100) async throws -> PhoneRestorePreview {
        let data = try BackupRules.phoneSnapshot(rows, at: at).jsonData()
        let preview = try await store.previewPhoneRestore(data, in: .local, includeAccount: true, now: at)
        XCTAssertNil(BackupRules.describeSkipped(preview.skipped))
        return preview
    }

    func testCombinedAccountLimitAndGeneratedSpaceOverflowRollBackBothSets() async throws {
        for set in [RecordSet.account, .space] {
            let url = try temporaryURL()
            let store = try WorkoutStore(url: url)
            let account = set == .account
            // Three incoming space rows fit exactly. The fourth is a generated slot.
            let count = account ? BackupRules.accountRows : BackupRules.spaceRows - 3
            try await store.command(in: .local) { tx in
                try tx.seedTombstones(account ? .accountSettings : .programs, count: count)
                try tx.db.execute("UPDATE records SET pending = 1 WHERE id = '1'")
                try tx.db.execute("UPDATE records SET refused = 'keep' WHERE id = '2'")
            }
            var rows = slotRows("e")
            rows[.setPlans] = []
            rows[.accountSettings] = [["id": "added", "updatedAt": 3]]
            let preview = try await review(rows, in: store)
            XCTAssertEqual(preview.changes, 4)
            do {
                _ = try await store.confirmPhoneRestoreWithSnapshot(preview, TrainingWrite(at: 100, ids: Counter(offset: 0)))
                XCTFail("Committed an over-limit merge")
            } catch PhoneBackupError.tooManyRows(let failed) {
                XCTAssertEqual(failed, set)
            }
            let db = try Database(url: url, readOnly: true)
            XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), 1)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), Int64(count))
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE deleted_at = 1"), Int64(count))
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE pending IS NOT NULL"), 1)
            XCTAssertEqual(try db.integer("SELECT pending FROM records WHERE id = '1'"), 1)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE id = '2' AND refused = 'keep'"), 1)
        }
    }

    func testSkippedAccountStillChecksExistingAccountForExport() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "local", "updatedAt": 3_600_001])
        }
        let bytes = try BackupRules.phoneSnapshot([
            .programs: [["id": "p", "updatedAt": 1, "deletedAt": 1]],
            .accountSettings: [["id": "incoming", "updatedAt": 2]],
        ], at: 100).jsonData()
        let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: false, now: 0)
        XCTAssertEqual(preview.changes, 1)
        do {
            _ = try await store.confirmPhoneRestore(preview, TrainingWrite(at: 0, ids: Counter(offset: 0)))
            XCTFail("Ignored the local account during the export check")
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) {
            XCTAssertEqual(skipped["future"], 1)
        }
        let merged = try await store.confirmPhoneRestore(preview, TrainingWrite(at: 1, ids: Counter(offset: 0)))
        XCTAssertEqual(merged, 1)
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.record(.accountSettings, id: "local")?.pending, 1)
            XCTAssertNil(try tx.record(.accountSettings, id: "incoming"))
            XCTAssertEqual(try tx.record(.programs, id: "p")?.pending, 2)
        }
    }

    func testRegeneratedPlanGrowingPastByteLimitRollsBack() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        var rows = slotRows("e")
        var plan = try XCTUnwrap(rows[.setPlans]?.first?.fields)
        plan["deletedAt"] = nil
        plan["future"] = ""
        let overhead = try JSON.object(plan).jsonData().count
        plan["future"] = .string(String(repeating: "x", count: BackupRules.spaceBytes - overhead))
        rows[.setPlans] = [.object(plan)]
        rows[.accountSettings] = [["id": "a", "updatedAt": 1]]
        let preview = try await review(rows, in: store)
        do {
            _ = try await store.confirmPhoneRestore(preview, TrainingWrite(at: 100, ids: Counter(offset: 0)))
            XCTFail("Goal regeneration exceeded the row limit")
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) {
            XCTAssertEqual(skipped["tooLarge"], 1)
        }
        try await store.command(in: .local) { tx in
            XCTAssertEqual(tx.version, 1)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
        }
    }

    func testClockRewindAtConfirmationRejectsFutureRowsAndAllowsRetry() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let rows: [RecordKind: [JSON]] = [.accountSettings: [["id": "a", "updatedAt": 3600001]]]
        let preview = try await review(rows, in: store)
        do {
            _ = try await store.confirmPhoneRestore(preview, TrainingWrite(at: 0, ids: Counter(offset: 0)))
            XCTFail("The file clock moved outside the export window")
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) {
            XCTAssertEqual(skipped["future"], 1)
        }
        let retry = try await store.confirmPhoneRestore(preview, TrainingWrite(at: 1, ids: Counter(offset: 0)))
        XCTAssertEqual(retry, 1)
        _ = try await store.exportPhoneBackup(in: .local, at: 1)
    }

    func testValidExerciseWhoseGeneratedSlotIDIsTooLongRollsBack() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        var rows = slotRows(RecordKey(String(repeating: "e", count: 100)))
        rows[.setPlans] = []
        let preview = try await review(rows, in: store)
        XCTAssertEqual(preview.changes, 3)
        do {
            _ = try await store.confirmPhoneRestore(preview, TrainingWrite(at: 100, ids: Counter(offset: 0)))
            XCTFail("Generated slot exceeded 100 UTF-16 units")
        } catch StoreError.invalidRecord {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(tx.version, 1)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
        }
    }

    func testCancelDuringRegenerationAfterWritesThenRetrySamePreview() async throws {
        struct CancelOnDraw: IDSource {
            let counter: Counter
            func nextID() -> String {
                withUnsafeCurrentTask { $0?.cancel() }
                return counter.nextID()
            }
        }
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "a", "updatedAt": 1, "unit": "lb"])
        }
        var rows = slotRows("e")
        // A fresh ID is requested only after inserting the archived slot and
        // its live log, and after the account row has been updated.
        rows[.setLogs] = [log("e")]
        rows[.accountSettings] = [["id": "a", "updatedAt": 2, "unit": "kg"]]
        let preview = try await review(rows, in: store)
        let counter = Counter(offset: 0)
        let task = Task {
            try await store.confirmPhoneRestoreWithSnapshot(preview, TrainingWrite(at: 100, ids: CancelOnDraw(counter: counter)))
        }
        do {
            _ = try await task.value
            XCTFail("Committed a cancelled restore")
        } catch is CancellationError {}
        XCTAssertEqual(counter.drawn.count, 1)
        let db = try Database(url: url, readOnly: true)
        XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), 1)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 1)
        XCTAssertEqual(try db.integer("SELECT pending FROM records WHERE updated_at = 1 AND json_extract(payload, '$.unit') = 'lb'"), 1)
        let retry = try await store.confirmPhoneRestore(preview, TrainingWrite(at: 100, ids: counter))
        XCTAssertEqual(retry, 6)
        XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), 2)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE pending = 2"), 7)
        _ = try await store.exportPhoneBackup(in: .local, at: 100)
    }
}

extension PhoneBackupTests {
    func testCombinedFileLimitIncludesLocalRowsAndIncomingFile() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let padding = String(repeating: "x", count: 99_900)
        // 671 individually valid tombstones leave less than one row of
        // headroom. The new row also fits in its own file.
        try await store.command(in: .local) { tx in
            try tx.db.execute("""
                WITH RECURSIVE numbers(i) AS (
                    SELECT 1 UNION ALL SELECT i+1 FROM numbers WHERE i < 671
                )
                INSERT INTO records(owner, record_set, space, kind, id, payload, updated_at, deleted_at)
                SELECT ?, ?, ?, 'programs', CAST(i AS TEXT),
                    json_object('id', CAST(i AS TEXT), 'updatedAt', 1, 'deletedAt', 1, 'extra', ?), 1, 1 FROM numbers
                """, tx.space.scope(.space) + [.text(padding)])
            let size = try tx.db.integer("SELECT sum(length(payload)) FROM records")
            let envelope = try BackupRules.phoneSnapshot([:], at: 100).jsonData().count
            XCTAssertLessThan(Int(size) + 670 + envelope, BackupRules.maxFileBytes)
            XCTAssertGreaterThan(Int(size) + padding.count, BackupRules.maxFileBytes)
        }
        let row: JSON = ["id": "one-more", "updatedAt": 1, "deletedAt": 1, "extra": .string(padding)]
        let preview = try await review([.programs: [row]], in: store)
        do {
            _ = try await store.confirmPhoneRestore(preview, TrainingWrite(at: 100, ids: Counter(offset: 0)))
            XCTFail("Accepted a merge over 64 MiB")
        } catch PhoneBackupError.fileTooLarge {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(tx.version, 2)
            XCTAssertNil(try tx.record(.programs, id: "one-more"))
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 671)
            XCTAssertEqual(try tx.db.integer("SELECT count(pending) FROM records"), 0)
        }
    }
}
