import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

extension PhoneBackupTests {
    func testReaderHonorsExactLimitAcrossChunksAndCancellation() async throws {
        let url = try temporaryURL()
        let limit = 65_537
        let data = Data(repeating: 42, count: limit)
        try data.write(to: url)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        XCTAssertEqual(try BackupReader.read(file, limit: limit), data)
        try file.seek(toOffset: 0)
        XCTAssertThrowsError(try BackupReader.read(file, limit: limit - 2)) {
            XCTAssertEqual($0 as? PhoneBackupError, .fileTooLarge)
        }
        XCTAssertEqual(try file.offset(), UInt64(limit - 1))
        try file.seek(toOffset: 0)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try BackupReader.read(file)
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(try file.offset(), 0)
    }

    func testDamagedFilesAndWrongVersionsCannotChangeTheStore() async throws {
        let store = try WorkoutStore(url: temporaryURL()) { _ in XCTFail("Unexpected commit") }
        let original = try await store.exportPhoneBackup(in: .local, at: 100)
        var raw = try XCTUnwrap(JSON(json: original).fields)
        for (format, version) in [("liftlog", 1), ("other", 1), ("liftlog-backup", 0), ("liftlog-backup", 2)] {
            raw["format"] = .string(format)
            raw["version"] = .integer(Int64(version))
            do {
                _ = try await store.previewPhoneRestore(JSON.object(raw).jsonData(), in: .local, includeAccount: true, now: 100)
                XCTFail("Accepted \(format) v\(version)")
            } catch let error as DomainError {
                if version == 2 { XCTAssertTrue(error.message.contains("newer version")) }
            }
        }
        for bad in [Data(original.dropLast()), Data([0xFF, 0xFE]), Data()] {
            do {
                _ = try await store.previewPhoneRestore(bad, in: .local, includeAccount: false, now: 100)
                XCTFail("Expected damaged file")
            } catch is DecodingError {}
        }
        let after = try await store.exportPhoneBackup(in: .local, at: 100)
        XCTAssertEqual(original, after)
    }

    func testWebReferenceRulesAndAllSkipReasonsBeforeConfirmation() async throws {
        // Web validates ID shape. It does not require the parent to be in the file.
        let orphan: JSON = ["id": "day", "programId": "absent", "type": "strength", "name": "Pull",
                            "updatedAt": 1, "order": 0]
        var malformed = try XCTUnwrap(orphan.fields)
        malformed["id"] = "bad"
        malformed["programId"] = ""
        let tooLong: JSON = ["id": "long", "updatedAt": 1, "name": .string(String(repeating: "a", count: 201)),
                             "weeks": 1, "isTemplate": false]
        let tooLarge: JSON = ["id": "big", "updatedAt": 1, "extra": .string(String(repeating: "z", count: 10_000))]
        let file: JSON = [
            "format": "liftlog-backup", "version": 1, "source": "phone", "exportedAt": "2026-01-01T12:00:00Z",
            "spaces": .array([["id": .null, "name": "this phone", "role": "trainer", "personal": true,
                "records": ["days": .array([orphan, .object(malformed)]), "programs": .array([tooLong]),
                            "futureKind": .array([["id": "x"]])]]]),
            "account": ["accountSettings": .array([tooLarge, ["id": "future", "updatedAt": 4000000],
                                                   ["id": "ok", "updatedAt": 2]])],
        ]
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        let bytes = try file.jsonData()
        let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: 100)
        XCTAssertEqual(preview.skipped, ["unknownKind": 1, "tooLarge": 1, "future": 1, "invalid": 2])
        XCTAssertEqual(preview.availableAccountRows, 1)
        XCTAssertEqual(preview.changes, 2)
        let before = try await store.phoneBackupStatus(in: .local)
        XCTAssertEqual(before.pending, 0)
        let stamp = TrainingWrite(at: 100, ids: Counter(offset: 0))
        let result = try await store.confirmPhoneRestoreWithSnapshot(preview, stamp)
        XCTAssertEqual(result.merged, 2)
        XCTAssertNil(result.snapshot.program)
        let reopened = try WorkoutStore(url: url)
        let again = try await reopened.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: 100)
        XCTAssertEqual(again.changes, 0)
        let status = try await reopened.phoneBackupStatus(in: .local)
        XCTAssertEqual(status.pending, 2)
        XCTAssertEqual(status.refused, 0)
        try await reopened.command(in: .local) { tx in
            let day = try XCTUnwrap(tx.record(.days, id: "day"))
            XCTAssertEqual(try JSON(json: Data(day.payload.utf8)), orphan)
        }
    }

    func testLoadingAndRunningWorkoutBlockFilesAndConfirmation() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let bytes = try Fixture.load("backup-phone-v1").actions[0]["result"].jsonData()
        let stamp = TrainingWrite(at: 2_000_000_000_000, ids: Counter(offset: 0))
        for loading in [true, false] {
            let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: stamp.at)
            try await store.command(in: .local) { tx in
                if loading { try tx.setLoadingMarker(Data([1])) }
                else { try tx.setActiveSession(Data([1])) }
            }
            let expected: PhoneBackupError = loading ? .loading : .workoutInProgress
            do {
                _ = try await store.phoneBackupStatus(in: .local)
                XCTFail("Unexpected access")
            } catch { XCTAssertEqual(error as? PhoneBackupError, expected) }
            do {
                _ = try await store.exportPhoneBackup(in: .local, at: stamp.at)
                XCTFail("Unexpected export")
            } catch { XCTAssertEqual(error as? PhoneBackupError, expected) }
            do {
                _ = try await store.confirmPhoneRestoreWithSnapshot(preview, stamp)
                XCTFail("Unexpected restore")
            } catch { XCTAssertEqual(error as? PhoneBackupError, expected) }
            try await store.command(in: .local) { tx in
                try tx.setActiveSession(nil)
                try tx.setLoadingMarker(nil)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
            }
        }
    }
}
