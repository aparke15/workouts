import SQLite3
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

    func testLineupImportedActivationPreservesBothCompleteFiles() async throws {
        let source = try programFile()
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        try await seedProgram(source, in: store)
        let time = try fileExportTime()
        let stamp = TrainingWrite(at: time, ids: Counter(offset: 100))
        let review = try await store.previewProgramImport(source.jsonData(), in: .local)
        let imported = try await store.confirmProgramImport(review, stamp)
        let entry = try XCTUnwrap(imported.entries.first { $0.id == imported.id })
        let before = try await store.exportProgram(entry, at: time)
        let lineup = try XCTUnwrap(imported.snapshot.lineup)
        XCTAssertEqual(lineup.schedule.entry(imported.id)?.status, .inactive)
        XCTAssertEqual(source["setLogs"].elements?.count, 7)
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.activate(imported.id, stamp)) {
                XCTAssertEqual($0 as? ProgramScheduleError, .needsConfirmation)
            }
            try tx.changeProgram(imported.id, action: .makeCurrent, reviewing: lineup, confirmed: true, stamp)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE pending = ?", [.integer(tx.version)]), 2)
        }
        let reopened = try WorkoutStore(url: url)
        let entries = try await reopened.programFiles(in: .local)
        XCTAssertEqual(entries.filter(\.active).map(\.id), [imported.id])
        for item in entries {
            let data = try await reopened.exportProgram(item, at: time)
            XCTAssertEqual(try JSON(json: data), item.active ? try JSON(json: before) : source)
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

extension PhoneBackupTests {
    // Run unconditionally with the v2 source. The optional desktop replay
    // adds a real web export with an archived and a live plan in one slot.
    func testProgramFileArchivedPlanReferencesAndWebReplay() async throws {
        let fixture = try programFile()
        var fields = try XCTUnwrap(fixture.fields)
        var archived = try XCTUnwrap(fixture["setPlans"].elements?.first?.fields)
        archived["id"] = "000-archived"
        archived["deletedAt"] = 10
        var log = try XCTUnwrap(fixture["setLogs"].elements?.first?.fields)
        log["id"] = "000-log"
        log["setPlanId"] = "000-archived"
        fields["setPlans"] = .array([.object(archived)] + (fixture["setPlans"].elements ?? []))
        fields["setLogs"] = .array([.object(log)] + (fixture["setLogs"].elements ?? []))
        try await compareProgramFile(.object(fields))
        #if os(macOS)
        if let path = ProcessInfo.processInfo.environment["B4_REPLAY_DIR"] {
            for name in ["complete", "legacy"] {
                let base = URL(fileURLWithPath: path).appending(path: name)
                let bytes = try Data(contentsOf: base.appendingPathExtension("json"))
                try await compareProgramFile(JSON(json: bytes), output: base)
            }
        }
        #endif
    }

    private func compareProgramFile(_ file: JSON, output: URL? = nil) async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let ids = Counter(offset: 100)
        let bytes = try file.jsonData()
        var seen = Set<RecordKey>()
        for pass in 1...2 {
            let at: Int64 = 1_800_000_000_000 + Int64(pass)
            let preview = try await store.previewProgramImport(bytes, in: .local)
            let result = try await store.confirmProgramImport(preview, TrainingWrite(at: at, ids: ids))
            XCTAssertNil(result.snapshot.program)
            XCTAssertEqual(result.entries.count, pass)
            let entry = try XCTUnwrap(result.entries.first { $0.id == result.id })
            XCTAssertFalse(entry.active)
            let exported = try await store.exportProgram(entry, at: at)
            let raw = try ProgramImport.parse(JSON(json: exported))
            XCTAssertFalse(raw["program"].has("draft"))
            XCTAssertEqual(raw["program"]["createdAt"], .integer(at))
            for kind in ProgramImport.exported {
                let rows = kind == .programs ? [raw["program"]] : try XCTUnwrap(raw[kind.rawValue].elements)
                for row in rows {
                    XCTAssertTrue(seen.insert(row.id).inserted)
                    XCTAssertEqual(kind.program(of: row), result.id)
                    XCTAssertEqual(row["updatedAt"], .integer(at))
                }
            }
            let plans = try XCTUnwrap(raw["setPlans"].elements)
            let logs = try XCTUnwrap(raw["setLogs"].elements)
            let archived = try XCTUnwrap(plans.first { $0["deletedAt"] == 10 })
            let slot = try XCTUnwrap(RecordKind.setPlans.slotID(of: archived))
            XCTAssertNotEqual(archived.id, slot)
            XCTAssertTrue(plans.contains { $0.id == slot && $0.live })
            for id in [archived.id, slot] { XCTAssertTrue(logs.contains { $0["setPlanId"].key == id }) }
            for kind in [RecordKind.exerciseNotes, .noteReplies] {
                for row in try XCTUnwrap(raw[kind.rawValue].elements) { XCTAssertEqual(row.id, kind.slotID(of: row)) }
            }
            if let output {
                let path = output.deletingLastPathComponent().appending(path: "\(output.lastPathComponent)-\(pass).json")
                try exported.write(to: path, options: .withoutOverwriting)
            }
        }
    }
}

extension PhoneBackupTests {
    func testProgramFilePreservesDanglingWorkoutDayOnCollisionAndRetry() async throws {
        let file = try programFile()
        let at: Int64 = 1_800_000_000_000
        let mapped = ProgramImport.remap(file, now: at, ids: Counter(offset: 400))
        let day = try XCTUnwrap(mapped["days"].elements?.first).id
        let store = try WorkoutStore(url: temporaryURL())
        let workout: JSON = ["id": "old", "programId": "previous", "dayId": .stringUnits(day),
                             "week": 1, "startedAt": 1, "endedAt": 2, "activeMs": 1, "updatedAt": 2]
        try await store.command(in: .local) { try $0.write(.workouts, workout) }
        let preview = try await store.previewProgramImport(file.jsonData(), in: .local)
        await expectProgramError(ProgramFileError.collision) {
            _ = try await store.confirmProgramImport(preview, TrainingWrite(at: at, ids: Counter(offset: 400)))
        }
        let result = try await store.confirmProgramImport(preview, TrainingWrite(at: at, ids: Counter(offset: 600)))
        XCTAssertEqual(result.entries.count, 1)
        try await store.command(in: .local) { tx in
            XCTAssertNil(try tx.record(.days, key: day))
            let retained = try XCTUnwrap(tx.record(.workouts, id: "old"))
            XCTAssertEqual(try JSON(json: Data(retained.payload.utf8)), workout)
            XCTAssertEqual(retained.pending, 1)
        }
    }

    func testProgramFileRejectsOccupiedIDsAndOrphanStatesThenRetries() async throws {
        struct SameID: IDSource { func nextID() -> String { "same" } }
        let file = try programFile()
        let store = try WorkoutStore(url: temporaryURL())
        try await seedProgram(file, in: store)
        let orphan = JSON.string(Counter(offset: 100).nextID())
        let slot = SlotID.plan(RecordKey(Counter(offset: 201).nextID()), week: 1, set: 1)
        try await store.command(in: .local) { tx in
            try tx.write(.programStates, ["id": orphan, "programId": orphan, "status": "active", "updatedAt": 8])
            try tx.write(.setPlans, ["id": .stringUnits(slot), "updatedAt": 6, "deletedAt": 6])
        }
        let at: Int64 = 1_800_000_000_000
        let original = try await store.exportPhoneBackup(in: .local, at: at)
        let preview = try await store.previewProgramImport(file.jsonData(), in: .local)
        // Existing program, orphan state, occupied deterministic slot, and
        // collisions within the import itself must each fail without updates.
        for ids: any IDSource in [Counter(offset: 0), Counter(offset: 100), Counter(offset: 200), SameID()] {
            await expectProgramError(ProgramFileError.collision) {
                _ = try await store.confirmProgramImport(preview, TrainingWrite(at: at, ids: ids))
            }
            let retained = try await store.exportPhoneBackup(in: .local, at: at)
            XCTAssertEqual(try JSON(json: retained), try JSON(json: original))
        }
        let result = try await store.confirmProgramImport(preview, TrainingWrite(at: at, ids: Counter(offset: 300)))
        XCTAssertEqual(result.entries.count, 2)
        XCTAssertEqual(result.snapshot.program?.program.id, file["program"].id)
        try await store.command(in: .local) { tx in
            XCTAssertEqual(tx.version - 1, 3)
            XCTAssertEqual(try tx.record(.setPlans, key: slot)?.pending, 2)
            XCTAssertEqual(try tx.record(.setPlans, key: slot)?.deletedAt, 6)
        }
    }

    func testProgramFileRollbackCancellationFullDiskAndRetry() async throws {
        struct CancelOnDraw: IDSource {
            let ids = Counter(offset: 100)
            func nextID() -> String {
                withUnsafeCurrentTask { $0?.cancel() }
                return ids.nextID()
            }
        }
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        let file = try programFile()
        try await seedProgram(file, in: store)
        let reader = try Database(url: url, readOnly: true)
        func unchanged() throws {
            XCTAssertEqual(try reader.integer("SELECT version FROM shown_space"), 1)
            XCTAssertEqual(try reader.integer("SELECT count(*) FROM records"), 60)
            XCTAssertEqual(try reader.integer("SELECT count(*) FROM records WHERE pending = 1"), 59)
            XCTAssertEqual(try reader.integer("SELECT count(*) FROM records WHERE refused = 'keep'"), 1)
        }
        var fields = try XCTUnwrap(file.fields)
        var workout = try XCTUnwrap(file["workouts"].elements?.first?.fields)
        workout["extra"] = .string(String(repeating: "x", count: 60_000))
        fields["workouts"] = .array([.object(workout)])
        let review = try await store.previewProgramImport(JSON.object(fields).jsonData(), in: .local)
        let at: Int64 = 1_800_000_000_000
        let cancel = Task {
            try await store.confirmProgramImport(review, TrainingWrite(at: at, ids: CancelOnDraw()))
        }
        do {
            _ = try await cancel.value
            XCTFail("Committed a cancelled import")
        } catch is CancellationError {}
        try unchanged()
        let stamp = TrainingWrite(at: at, ids: Counter(offset: 100))
        try await store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER interrupt_program AFTER INSERT ON records WHEN NEW.kind = 'workouts'
                BEGIN SELECT RAISE(ABORT, 'interrupted after the last row'); END
                """)
        }
        do {
            _ = try await store.confirmProgramImport(review, stamp)
            XCTFail("Expected rollback")
        } catch StoreError.sqlite(_, _, let detail) {
            XCTAssertEqual(detail, "interrupted after the last row")
        }
        try unchanged()
        try await store.withWriter { db in
            try db.execute("DROP TRIGGER interrupt_program")
            _ = try db.integer("PRAGMA max_page_count = 1")
        }
        do {
            _ = try await store.confirmProgramImport(review, stamp)
            XCTFail("Expected SQLITE_FULL")
        } catch StoreError.sqlite(let code, _, _) {
            XCTAssertEqual(code, SQLITE_FULL)
        }
        try unchanged()
        try await store.withWriter { _ = try $0.integer("PRAGMA max_page_count = 1000000") }
        let result = try await store.confirmProgramImport(review, stamp)
        XCTAssertEqual(result.entries.count, 2)
        XCTAssertEqual(try reader.integer("SELECT count(*) FROM records WHERE pending = 2"), 58)
        XCTAssertEqual(try reader.integer("SELECT version FROM shown_space"), 2)
        await expectProgramError(PhoneBackupError.stalePreview) { _ = try await store.confirmProgramImport(review, stamp) }
    }

    func testProgramFileLimitsAndMetadata() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        var fields = try XCTUnwrap(programFile().fields)
        var program = try XCTUnwrap(fields["program"]?.fields)
        program["notes"] = .string(String(repeating: "x", count: Limits.notes))
        fields["program"] = .object(program)
        let preview = try await store.previewProgramImport(JSON.object(fields).jsonData(), in: .local)
        let stamp = TrainingWrite(at: 1_800_000_000_000, ids: Counter(offset: 100))
        do {
            _ = try await store.confirmProgramImport(preview, stamp)
            XCTFail("Import would break phone backup")
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) {
            XCTAssertEqual(skipped["tooLarge"], 1)
        }
        program["notes"] = "short"
        program["dirty"] = 1
        program["pending"] = 99
        program["refused"] = "discard"
        program["extra"] = ["nested": .array([true, .null, 33])]
        fields["program"] = .object(program)
        let clean = try await store.previewProgramImport(JSON.object(fields).jsonData(), in: .local)
        let imported = try await store.confirmProgramImport(clean, stamp)
        let exported = try await store.exportProgram(XCTUnwrap(imported.entries.first), at: stamp.at)
        let value = try JSON(json: exported)["program"]
        for key in ["dirty", "pending", "refused"] { XCTAssertFalse(value.has(key)) }
        XCTAssertEqual(value["extra"], program["extra"])
        try await store.command(in: .local) { tx in
            XCTAssertEqual(tx.version - 1, 1)
            XCTAssertEqual(try tx.record(.programs, key: imported.id)?.pending, 1)
            XCTAssertNil(try tx.record(.programs, key: imported.id)?.refused)
            try tx.seedTombstones(.days, count: BackupRules.spaceRows - 58)
        }
        await expectProgramError(PhoneBackupError.tooManyRows(.space)) {
            _ = try await store.previewProgramImport(exported, in: .local)
        }
    }

    func testProgramFileUnscopedDeletionMarkersAndMissingTargetsRemainIndependent() async throws {
        let file: JSON = [
            "format": "liftlog", "version": 1,
            "program": ["id": "p", "name": "Partial", "weeks": 1, "updatedAt": 1, "isTemplate": false],
            "days": .array([]), "exercises": .array([]),
            "setPlans": .array([["id": "gone", "updatedAt": 2, "deletedAt": 2]]),
            "setLogs": .array([["id": "log", "programId": "p", "exerciseId": "absent",
                                "setPlanId": "gone", "updatedAt": 2, "date": 1, "week": 1, "done": true]]),
        ]
        let store = try WorkoutStore(url: temporaryURL())
        let ids = Counter(offset: 100)
        var all = Set<RecordKey>()
        for _ in 1...2 {
            let review = try await store.previewProgramImport(file.jsonData(), in: .local)
            let result = try await store.confirmProgramImport(review, TrainingWrite(at: 100, ids: ids))
            let entry = try XCTUnwrap(result.entries.first { $0.id == result.id })
            let bytes = try await store.exportProgram(entry, at: 100)
            let saved = try JSON(json: bytes)
            let plan = try XCTUnwrap(saved["setPlans"].elements?.first)
            let log = try XCTUnwrap(saved["setLogs"].elements?.first)
            XCTAssertEqual(plan["deletedAt"], 2)
            XCTAssertEqual(log["setPlanId"], plan["id"])
            XCTAssertTrue(all.insert(plan.id).inserted)
            XCTAssertTrue(all.insert(try XCTUnwrap(log["exerciseId"].key)).inserted)
        }
    }
}

extension PhoneBackupTests {
    func testProgramFileRejectsAmbiguousSlotAndKeepsDistinctUTF16References() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let file = try programFile()
        var fields = try XCTUnwrap(file.fields)
        var plan = try XCTUnwrap(file["setPlans"].elements?.first?.fields)
        plan["id"] = plan["exerciseId"]
        fields["setPlans"] = .array([.object(plan)])
        let ambiguous = try JSON.object(fields).jsonData()
        await expectProgramError(StoreError.invalidRecord) {
            _ = try await store.previewProgramImport(ambiguous, in: .local)
        }
        let days = try XCTUnwrap(file["days"].elements)
        let workouts = try XCTUnwrap(file["workouts"].elements)
        let raw = [RecordKey(utf16: [0xd800]), RecordKey("\u{fffd}")]
        var pairs = [(JSON, JSON)]()
        for (i, key) in raw.enumerated() {
            var day = try XCTUnwrap(days[i].fields)
            day["id"] = .stringUnits(key)
            var workout = try XCTUnwrap(workouts.first?.fields)
            workout["id"] = .string("workout-\(i)")
            workout["dayId"] = .stringUnits(key)
            pairs.append((.object(day), .object(workout)))
        }
        let minimal: JSON = [
            "format": "liftlog", "version": 1, "program": file["program"],
            "days": .array(pairs.map(\.0)), "workouts": .array(pairs.map(\.1)),
            "setPlans": .array([]), "exercises": .array([]), "setLogs": .array([]),
        ]
        try await seedProgram(minimal, in: store)
        let list = try await store.programFiles(in: .local)
        let data = try await store.exportProgram(XCTUnwrap(list.first), at: 1_800_000_000_000)
        XCTAssertEqual(try JSON(json: data)["days"].elements?.map(\.id), raw)
        let review = try await store.previewProgramImport(data, in: .local)
        let result = try await store.confirmProgramImport(review, TrainingWrite(at: 1_800_000_000_001, ids: Counter(offset: 100)))
        let entry = try XCTUnwrap(result.entries.first { $0.id == result.id })
        let exported = try await store.exportProgram(entry, at: 1_800_000_000_002)
        let imported = try JSON(json: exported)
        let newDays = try XCTUnwrap(imported["days"].elements?.map(\.id))
        XCTAssertEqual(Set(newDays).count, 2)
        XCTAssertEqual(imported["workouts"].elements?.compactMap { $0["dayId"].key }, newDays)
    }
}

extension PhoneBackupTests {
    func testLineupImportStripsDraftAndPreservesLegacyEndAndTemplate() async throws {
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        let source = try programFile()
        try await seedProgram(source, in: store)
        let stamp = TrainingWrite(at: try fileExportTime(), ids: Counter(offset: 100))
        for template in [false, true] {
            for ended in [false, true] {
                var fields = try XCTUnwrap(source.fields)
                var program = try XCTUnwrap(source["program"].fields)
                program["draft"] = true
                program["isTemplate"] = .bool(template)
                program["endedAt"] = ended ? 42 : nil
                fields["program"] = .object(program)
                let preview = try await store.previewProgramImport(JSON.object(fields).jsonData(), in: .local)
                XCTAssertEqual(preview.disposition, template ? .template : ended ? .ended : .inactive)
                let result = try await store.confirmProgramImport(preview, stamp)
                let id = result.id
                let reopened = try WorkoutStore(url: url)
                let entries = try await reopened.programFiles(in: .local)
                let entry = try XCTUnwrap(entries.first { $0.id == id })
                XCTAssertEqual(entry.status, template ? .template : .program(ended ? .ended : .inactive))
                XCTAssertEqual(entries.filter(\.active).map(\.id), [source["program"].id])
                let exported = try await reopened.exportProgram(entry, at: stamp.at)
                let copy = try JSON(json: exported)["program"]
                XCTAssertFalse(copy.has("draft"))
                XCTAssertEqual(copy["isTemplate"], .bool(template))
                XCTAssertEqual(copy["endedAt"], ended ? 42 : .null)
                try await reopened.command(in: .local) { tx in
                    XCTAssertNil(try tx.record(.programStates, key: id))
                    let lineup = try tx.programLineup()
                    if template {
                        XCTAssertNil(lineup.schedule.entry(id))
                        XCTAssertThrowsError(try tx.activate(id, stamp))
                    } else if ended {
                        XCTAssertEqual(lineup.schedule.entry(id)?.endedAt, 42)
                        XCTAssertThrowsError(try tx.activate(id, stamp))
                        try tx.changeProgram(id, action: .reopen, reviewing: lineup, stamp)
                        XCTAssertEqual(try tx.programSchedule().entry(id)?.status, .inactive)
                    } else {
                        XCTAssertEqual(lineup.schedule.entry(id)?.status, .inactive)
                    }
                }
            }
        }
    }
}
