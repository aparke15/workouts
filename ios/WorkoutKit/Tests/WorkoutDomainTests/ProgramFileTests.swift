import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

extension PhoneBackupTests {
    private func programFile() throws -> JSON {
        try Fixture.load("program-export-import").actions[0]["result"]
    }

    private func seedProgram(_ file: JSON, in store: WorkoutStore) async throws {
        try await store.command(in: .local) { tx in
            for kind in ProgramImport.exported {
                let rows = kind == .programs ? [file["program"]] : file[kind.rawValue].elements ?? []
                for row in rows.reversed() { try tx.write(kind, row) }
            }
            let id = file["program"]["id"]
            try tx.write(.programStates, ["id": id, "programId": id, "status": "active", "updatedAt": 1])
            try tx.write(.accountSettings, ["id": "private", "updatedAt": 1])
            try tx.settle(.programs, key: file["program"].id, pending: 1, refused: "keep")
        }
    }

    private func expectProgramError<E: Error & Equatable>(_ expected: E, line: UInt = #line,
                                                         _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("Expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? E, expected, line: line)
        }
    }

    func testProgramFileV2ExportTwoImportsLegacyAndReopen() async throws {
        let fixture = try Fixture.load("program-export-import")
        let source = fixture.actions[0], file = source["result"], at = try source.ms("at")
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        try await seedProgram(file, in: store)
        let list = try await store.programFiles(in: .local)
        XCTAssertEqual(list.map(\.active), [true])
        let original = try XCTUnwrap(list.first)
        let bytes = try await store.exportProgram(original, at: at)
        XCTAssertEqual(try JSON(json: bytes), file)
        let ids = Counter(offset: 17)
        for (index, action) in [2, 3, 8].enumerated() {
            let step = fixture.actions[action]
            let data = action == 8 ? try fixture.actions[7]["result"].jsonData() : bytes
            let review = try await store.previewProgramImport(data, in: .local)
            XCTAssertEqual(review.name, "to export")
            XCTAssertEqual(review.count, action == 8 ? 55 : 58)
            let before = ids.drawn.count
            let result = try await store.confirmProgramImport(review, TrainingWrite(at: step.ms("at"), ids: ids))
            XCTAssertEqual(result.id, step["result"].key)
            XCTAssertEqual(JSON.strings(Array(ids.drawn.dropFirst(before))), step["ids"])
            XCTAssertEqual(result.entries.count, index + 2)
            XCTAssertEqual(result.entries.filter(\.active).map(\.id), [original.id])
            XCTAssertEqual(result.snapshot.program?.program.id, original.id)
            let entry = try XCTUnwrap(result.entries.first { $0.id == result.id })
            let exported = try await store.exportProgram(entry, at: at)
            let imported = try JSON(json: exported)
            for kind in ProgramImport.exported {
                let expected = try XCTUnwrap(fixture.expected["space"][kind.rawValue].elements)
                    .filter { kind.program(of: $0) == entry.id }.sorted { $0.id < $1.id }
                let actual = kind == .programs ? [imported["program"]] : imported[kind.rawValue].elements ?? []
                XCTAssertEqual(actual, expected, kind.rawValue)
            }
            try await store.command(in: .local) { tx in
                XCTAssertNil(try tx.record(.programStates, key: entry.id))
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE pending = ?", [.integer(tx.version - 1)]),
                               Int64(review.count))
            }
        }
        let reopened = try WorkoutStore(url: url)
        let entries = try await reopened.programFiles(in: .local)
        XCTAssertEqual(entries.count, 4)
        let active = try XCTUnwrap(entries.first(where: \.active))
        let retained = try await reopened.exportProgram(active, at: at)
        XCTAssertEqual(try JSON(json: retained), file)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.record(.programs, key: original.id)?.refused, "keep")
            XCTAssertEqual(try tx.record(.accountSettings, id: "private")?.pending, 1)
            XCTAssertEqual(try tx.trainingSnapshot().program?.program.id, original.id)
        }
    }

    func testProgramFileRejectsWrongShapeVersionKindsIDsAndDamagedRows() async throws {
        let file = try programFile()
        let store = try WorkoutStore(url: temporaryURL())
        for (key, value, expected) in [
            ("format", JSON.string("liftlog-backup"), ProgramFileError.fullBackup),
            ("format", "other", .wrongFormat), ("version", 2, .unsupportedVersion),
            ("futureThings", .array([[:]]), .unknownRecords), ("programStates", .array([]), .unknownRecords),
            ("program", ["id": "x", "updatedAt": 1, "deletedAt": 1], .deletedProgram),
        ] {
            var fields = try XCTUnwrap(file.fields)
            fields[key] = value
            let bytes = try JSON.object(fields).jsonData()
            await expectProgramError(expected) { _ = try await store.previewProgramImport(bytes, in: .local) }
        }
        for name in ["days", "exercises", "setPlans", "setLogs", "exerciseNotes", "noteReplies", "workouts"] {
            let row = try XCTUnwrap(file[name].elements?.first)
            for value: JSON in [.null, .array([row, row]), .array([["id": "bad"]])] {
                var fields = try XCTUnwrap(file.fields)
                fields[name] = value
                do {
                    _ = try await store.previewProgramImport(JSON.object(fields).jsonData(), in: .local)
                    XCTFail("Accepted malformed \(name)")
                } catch is DomainError {}
            }
        }
        var legacy = try XCTUnwrap(file.fields)
        legacy["setLogs"] = nil
        do {
            _ = try await store.previewProgramImport(JSON.object(legacy).jsonData(), in: .local)
            XCTFail("Missing mandatory array")
        } catch is DomainError {}
        do {
            _ = try await store.previewProgramImport(file.jsonData().dropLast(), in: .local)
            XCTFail("Accepted truncated JSON")
        } catch is DecodingError {}
        await expectProgramError(PhoneBackupError.fileTooLarge) {
            _ = try await store.previewProgramImport(Data(count: BackupRules.maxFileBytes + 1), in: .local)
        }
        try await store.command(in: .local) { tx in XCTAssertEqual(tx.version, 1) }
    }

    func testProgramFileGuardsStaleStoreSpaceRevisionWorkoutAndLoading() async throws {
        let file = try programFile(), data = try file.jsonData()
        let store = try WorkoutStore(url: temporaryURL())
        let other = try WorkoutStore(url: temporaryURL())
        try await seedProgram(file, in: store)
        let list = try await store.programFiles(in: .local)
        let entry = try XCTUnwrap(list.first)
        let preview = try await store.previewProgramImport(data, in: .local)
        let stamp = TrainingWrite(at: 1_800_000_000_000, ids: Counter(offset: 100))
        await expectProgramError(PhoneBackupError.stalePreview) { _ = try await other.exportProgram(entry, at: stamp.at) }
        await expectProgramError(PhoneBackupError.stalePreview) { _ = try await other.confirmProgramImport(preview, stamp) }
        for loading in [true, false] {
            try await store.command(in: .local) { tx in
                if loading { try tx.setLoadingMarker(Data([1])) } else { try tx.setActiveSession(Data([1])) }
            }
            let error: PhoneBackupError = loading ? .loading : .workoutInProgress
            await expectProgramError(error) { _ = try await store.programFiles(in: .local) }
            await expectProgramError(error) { _ = try await store.previewProgramImport(data, in: .local) }
            await expectProgramError(error) { _ = try await store.confirmProgramImport(preview, stamp) }
            await expectProgramError(error) { _ = try await store.exportProgram(entry, at: stamp.at) }
            try await store.command(in: .local) { tx in
                try tx.setLoadingMarker(nil)
                try tx.setActiveSession(nil)
            }
        }
        await expectProgramError(PhoneBackupError.stalePreview) { _ = try await store.exportProgram(entry, at: stamp.at) }
        await expectProgramError(PhoneBackupError.stalePreview) { _ = try await store.confirmProgramImport(preview, stamp) }
        let current = try await store.programFiles(in: .local)
        let recent = try XCTUnwrap(current.first)
        let latest = try await store.previewProgramImport(data, in: .local)
        for owner in [ShownSpace.Owner.account("other"), .anonymous] {
            let shown = try await store.switchShownSpace(owner: owner, id: owner == .anonymous ? "other" : "local")
            try await store.command(in: shown) { tx in
                try tx.write(.days, ["id": "foreign", "programId": file["program"]["id"], "deletedAt": 2, "updatedAt": 2])
            }
            await expectProgramError(PhoneBackupError.unsupportedDestination) { _ = try await store.programFiles(in: shown) }
            await expectProgramError(PhoneBackupError.unsupportedDestination) {
                _ = try await store.previewProgramImport(data, in: shown)
            }
        }
        let back = try await store.switchShownSpace(owner: .anonymous, id: "local")
        await expectProgramError(StoreError.wrongSpace) { _ = try await store.exportProgram(recent, at: stamp.at) }
        await expectProgramError(StoreError.wrongSpace) { _ = try await store.confirmProgramImport(latest, stamp) }
        let returned = try await store.programFiles(in: back)
        let bytes = try await store.exportProgram(XCTUnwrap(returned.first), at: fileExportTime())
        XCTAssertEqual(try JSON(json: bytes), file)
    }

    private func fileExportTime() throws -> Int64 { try Fixture.load("program-export-import").actions[0].ms("at") }
}
