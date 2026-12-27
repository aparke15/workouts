import SQLite3
import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

final class PhoneBackupTests: XCTestCase {
    func temporaryURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir.appending(path: "phone.sqlite")
    }

    private func seed(_ store: WorkoutStore, _ initial: JSON) async throws {
        try await store.command(in: .local) { tx in
            for kind in RecordKind.allCases {
                let rows = initial[kind.set.rawValue][kind.rawValue]
                for row in try XCTUnwrap(rows.elements).reversed() { try tx.write(kind, row) }
            }
        }
    }

    func testPhoneSnapshotFromSQLiteMatchesWeb() async throws {
        for name in ["backup-phone-v1", "backup-merge-restore"] {
            let fixture = try Fixture.load(name)
            let step = fixture.actions[0]
            let store = try WorkoutStore(url: temporaryURL())
            try await seed(store, fixture.initial)
            try await store.command(in: .local) { tx in
                let id = try XCTUnwrap(fixture.initial["space"]["programs"].elements?.first?.id.string)
                try tx.settle(.programs, id: id, pending: 1, refused: "synthetic")
                try tx.setCursor(.space, revision: 42, knownKinds: [.programs])
            }
            let bytes = try await store.exportPhoneBackup(in: .local, at: step.ms("at"))
            XCTAssertEqual(try JSON(json: bytes), step["result"])
        }
    }
}

extension PhoneBackupTests {
    private func saveForReplay(_ bytes: Data, name: String) throws {
        #if os(macOS)
        if let path = ProcessInfo.processInfo.environment["B1_REPLAY_DIR"] {
            try bytes.write(to: URL(fileURLWithPath: path).appending(path: name + ".json"), options: .withoutOverwriting)
        }
        #endif
    }

    func testWebPhoneRoundTripTwice() async throws {
        let step = try Fixture.load("backup-phone-v1").actions[0]
        let at = try step.ms("at")
        var bytes = try step["result"].jsonData()
        for pass in 1...2 {
            let store = try WorkoutStore(url: temporaryURL())
            let stamp = TrainingWrite(at: at, ids: Counter(offset: 100))
            let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: at)
            XCTAssertNil(BackupRules.describeSkipped(preview.skipped))
            XCTAssertEqual(preview.summary, ["this phone: 1 program, 1 set", "1 weigh-in, 0 timers"])
            let count = try await store.confirmPhoneRestore(preview, stamp)
            XCTAssertEqual(count, 58)
            let again = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: at)
            let repeated = try await store.confirmPhoneRestore(again, stamp)
            XCTAssertEqual(repeated, 0)
            bytes = try await store.exportPhoneBackup(in: .local, at: at)
            XCTAssertEqual(try JSON(json: bytes), step["result"])
            if pass == 2 { try saveForReplay(bytes, name: "backup-phone-v1") }
        }
        #if os(macOS)
        if let directory = ProcessInfo.processInfo.environment["WORKOUT_CUTOVER_DIR"] {
            try await rehearseCutover(URL(fileURLWithPath: directory))
        }
        #endif
    }

    func testWebMergeCheckpointAndRepeat() async throws {
        let fixture = try Fixture.load("backup-merge-restore")
        let actions = fixture.actions
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        try await seed(store, fixture.initial)
        let rename = actions[1]
        try await store.command(in: .local) { tx in
            var local = try XCTUnwrap(fixture.initial["space"]["programs"].elements?.first?.fields)
            local["name"] = rename["args"]["patch"]["name"]
            local["updatedAt"] = rename["at"]
            try tx.write(.programs, .object(local))
        }
        let bytes = try actions[2]["args"]["raw"].jsonData()
        for (plan, apply) in [(24, 26), (27, 28)] {
            let stamp = try TrainingWrite(at: actions[apply].ms("at"), ids: Counter(offset: 100))
            let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: stamp.at)
            XCTAssertEqual(preview.spaceCounts, actions[plan]["result"]["space"])
            XCTAssertEqual(preview.accountCounts, actions[plan]["result"]["account"])
            let count = try await store.confirmPhoneRestore(preview, stamp)
            XCTAssertEqual(count, try actions[apply].requiredInt("result"))
        }
        let reopened = try WorkoutStore(url: url)
        let data = try await reopened.exportPhoneBackup(in: .local, at: actions[28].ms("at"))
        let file = try JSON(json: data)
        let expected = try XCTUnwrap(fixture.checkpoints.first?.rows)
        XCTAssertEqual(file["spaces"].elements?.first?["records"], expected["space"])
        XCTAssertEqual(file["account"], expected["account"])
        try await reopened.withWriter { db in
            let pending = try db.rows("SELECT kind || ':' || id FROM records WHERE dirty ORDER BY 1", []) {
                JSON.string(try XCTUnwrap($0.text(0)))
            }
            XCTAssertEqual(JSON.array(pending), expected["pending"])
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE pending = 3"), 4)
            XCTAssertEqual(try db.integer("SELECT version FROM shown_space"), 3)
        }
        try saveForReplay(data, name: "backup-merge-restore")
    }

    func testAllKindsAndTombstones() async throws {
        for name in ["every-kind-written-by-the-app", "tombstones-and-deletions"] {
            let fixture = try Fixture.load(name)
            let source = try WorkoutStore(url: temporaryURL())
            try await seed(source, fixture.expected)
            let stamp = TrainingWrite(at: 2_000_000_000_000, ids: Counter(offset: 100))
            let bytes = try await source.exportPhoneBackup(in: .local, at: stamp.at)
            let store = try WorkoutStore(url: temporaryURL())
            let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: stamp.at)
            XCTAssertNil(BackupRules.describeSkipped(preview.skipped))
            _ = try await store.confirmPhoneRestore(preview, stamp)
            let after = try await store.exportPhoneBackup(in: .local, at: stamp.at)
            XCTAssertEqual(after, bytes, name)
        }
    }

    func testPortableIDsReferencesAndFractionalConflicts() async throws {
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        let bytes = Data(#"""
        {"format":"liftlog-backup","version":1,"source":"phone","spaces":[
          {"name":"this phone","role":"trainer","id":null,"personal":true,"records":{
            "programs":[
              {"id":"\ud800","name":"first","weeks":1,"isTemplate":false,"createdAt":0.5,"updatedAt":1.5,
               "future":{"\ud800":"\udfff","\ufffd":null},"pending":99,"dirty":1,"refused":"ignored"},
              {"id":"\ufffd","name":"second","weeks":1,"isTemplate":false,"createdAt":1e20,"updatedAt":1.5}],
            "days":[{"id":"d","programId":"\ud800","name":"a","order":0,"type":"strength","updatedAt":2}],
            "exercises":[{"id":"\udc00","programId":"\ud800","dayId":"d","name":"press","order":0,
                "activeFromWeek":1,"metric":"reps_only","repRange":"8","restSeconds":0,"defaultSets":1,
                "weekSetCounts":{},"progression":{"type":"none","unit":"kg","increment":0},"updatedAt":2}],
            "workouts":[{"id":"gone","updatedAt":3.5,"deletedAt":2.5}]
          }}],"account":{"accountSettings":[{"id":"a","updatedAt":2.25,"unit":"kg"}]}}
        """#.utf8)
        let stamp = TrainingWrite(at: 10, ids: Counter(offset: 0))
        let first = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: false, now: 10)
        XCTAssertEqual(first.accountCounts["added"], 0)
        let count = try await store.confirmPhoneRestore(first, stamp)
        XCTAssertEqual(count, 5)
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertNil(try tx.record(.accountSettings, id: "a"))
            let full = try tx.trainingProgram(RecordKey(utf16: [0xd800]))
            XCTAssertEqual(full.progress.days.count, 1)
            let slot = SlotID.plan(RecordKey(utf16: [0xdc00]), week: 1, set: 1)
            XCTAssertEqual(full.allPlans.map(\.id), [slot])
            XCTAssertEqual(try tx.record(.setPlans, key: slot)?.pending, 1)
            XCTAssertTrue(try tx.trainingProgram("�").progress.days.isEmpty)
            try tx.put(.accountSettings, payload: #"{"id":"a","updatedAt":2.125,"unit":"lb"}"#)
            try tx.settle(.accountSettings, id: "a", pending: 2, refused: "synthetic")
        }
        let preview = try await reopened.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: 10)
        XCTAssertEqual(preview.spaceCounts["same"], 5)
        XCTAssertEqual(preview.accountCounts["updated"], 1)
        _ = try await reopened.confirmPhoneRestore(preview, stamp)
        let data = try await reopened.exportPhoneBackup(in: .local, at: 10)
        let file = try JSON(json: data)
        let rows = try XCTUnwrap(file["spaces"].elements?.first?["records"])
        let programs = try XCTUnwrap(rows["programs"].elements)
        XCTAssertEqual(programs.map(\.id), [RecordKey(utf16: [0xd800]), "�"])
        XCTAssertEqual(programs[0]["future"], try JSON(json: Data(#"{"\ud800":"\udfff","\ufffd":null}"#.utf8)))
        for key in ["dirty", "pending", "refused"] { XCTAssertFalse(programs[0].has(key)) }
        XCTAssertEqual(programs[0]["createdAt"], .fraction(0.5))
        XCTAssertEqual(programs[1]["createdAt"], .fraction(1e20))
        XCTAssertEqual(rows["workouts"].elements?.first?["deletedAt"], .fraction(2.5))
        XCTAssertEqual(file["account"]["accountSettings"].elements?.first?["updatedAt"], .fraction(2.25))
        try await reopened.command(in: .local) { tx in
            let row = try XCTUnwrap(tx.record(.accountSettings, id: "a"))
            XCTAssertEqual(row.pending, 3)
            XCTAssertNil(row.refused)
        }
        try saveForReplay(data, name: "portable-ids")
    }
}

extension PhoneBackupTests {
    func testPreviewGuardsStoreRevisionGenerationOwnerLoadingAndSession() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let other = try WorkoutStore(url: temporaryURL())
        let step = try Fixture.load("backup-phone-v1").actions[0]
        let bytes = try step["result"].jsonData()
        let stamp = try TrainingWrite(at: step.ms("at"), ids: Counter(offset: 100))
        let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: stamp.at)
        do {
            _ = try await other.confirmPhoneRestore(preview, stamp)
            XCTFail("Accepted another database's preview")
        } catch PhoneBackupError.stalePreview {}
        try await store.command(in: .local) { tx in
            try tx.put(.accountSettings, payload: #"{"id":"unrelated","updatedAt":1}"#)
        }
        do {
            _ = try await store.confirmPhoneRestore(preview, stamp)
            XCTFail("Accepted a stale preview")
        } catch PhoneBackupError.stalePreview {}
        let fresh = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: stamp.at)
        let account = try await store.switchShownSpace(owner: .account("synthetic"), id: "local")
        do {
            _ = try await store.previewPhoneRestore(bytes, in: account, includeAccount: true, now: stamp.at)
            XCTFail("Accepted a signed-in destination")
        } catch PhoneBackupError.unsupportedDestination {}
        do {
            _ = try await store.exportPhoneBackup(in: account, at: stamp.at)
            XCTFail("Exported a signed-in space")
        } catch PhoneBackupError.unsupportedDestination {}
        let local = try await store.switchShownSpace(owner: .anonymous, id: "local")
        do {
            _ = try await store.confirmPhoneRestore(fresh, stamp)
            XCTFail("Accepted an earlier generation")
        } catch StoreError.wrongSpace {}
        try await store.command(in: local) { try $0.setLoadingMarker(Data([1])) }
        do {
            _ = try await store.exportPhoneBackup(in: local, at: stamp.at)
            XCTFail("Exported partial rows")
        } catch PhoneBackupError.loading {}
        do {
            _ = try await store.previewPhoneRestore(bytes, in: local, includeAccount: true, now: stamp.at)
            XCTFail("Previewed partial rows")
        } catch PhoneBackupError.loading {}
        try await store.command(in: local) { tx in
            try tx.setLoadingMarker(nil)
            try tx.setActiveSession(Data([1]))
        }
        do {
            _ = try await store.previewPhoneRestore(bytes, in: local, includeAccount: true, now: stamp.at)
            XCTFail("Accepted a running workout")
        } catch PhoneBackupError.workoutInProgress {}
        try await store.withWriter { db in
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 1)
        }
    }

    func testBadFilesSkipsAndLocalWinners() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let fixture = try Fixture.load("backup-phone-v1")
        let files = [
            Data("{".utf8), Data(#"{"format":"liftlog","version":1}"#.utf8),
            Data(#"{"format":"liftlog-backup","version":2}"#.utf8),
            try fixture.actions[10]["result"].jsonData(),
            try Fixture.load("backup-server-v1").actions[5]["result"].jsonData(),
        ]
        for bytes in files {
            do {
                _ = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: 100)
                XCTFail("Unexpected preview")
            } catch is DomainError {} catch is DecodingError {} catch PhoneBackupError.unsupportedSource {}
        }
        try await store.command(in: .local) { tx in
            try tx.put(.accountSettings, payload: #"{"id":"tie","updatedAt":2.5,"unit":"kg"}"#)
            try tx.settle(.accountSettings, id: "tie", pending: 1, refused: "keep")
            try tx.put(.accountSettings, payload: #"{"id":"gone","updatedAt":2.5,"deletedAt":2.5}"#)
        }
        let bytes = Data(#"""
        {"format":"liftlog-backup","version":1,"source":"phone","spaces":[
          {"name":"this phone","role":"trainer","id":null,"personal":true,"records":{"unknown":[{}]}}],
         "account":{"accountSettings":[{"id":"tie","updatedAt":2.5,"unit":"lb"},
             {"id":"gone","updatedAt":2.25,"unit":"lb"},{"id":"bad","updatedAt":-1},
             {"id":"future","updatedAt":4000000}]}}
        """#.utf8)
        let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: 100)
        XCTAssertEqual(preview.skipped, ["unknownKind": 1, "invalid": 1, "future": 1, "tooLarge": 0])
        XCTAssertEqual(preview.accountCounts["same"], 1)
        XCTAssertEqual(preview.accountCounts["keptNewer"], 1)
        let merged = try await store.confirmPhoneRestore(preview, TrainingWrite(at: 100, ids: Counter(offset: 0)))
        XCTAssertEqual(merged, 0)
        try await store.command(in: .local) { tx in
            let row = try XCTUnwrap(tx.record(.accountSettings, id: "tie"))
            XCTAssertEqual(row.refused, "keep")
            XCTAssertEqual(try JSON(json: Data(row.payload.utf8))["unit"], "kg")
            XCTAssertEqual(try tx.record(.accountSettings, id: "gone")?.deletedAt, .real(2.5))
        }
    }

    func testCancelledAndFailedRegenerationRollBackBothSetsThenRetry() async throws {
        let url = try temporaryURL()
        let published = expectation(description: "Only successful retry commits")
        published.assertForOverFulfill = true
        let store = try WorkoutStore(url: url) { version in
            XCTAssertEqual(version, 1)
            published.fulfill()
        }
        let step = try Fixture.load("backup-phone-v1").actions[0]
        let stamp = try TrainingWrite(at: step.ms("at"), ids: Counter(offset: 100))
        let file = step["result"]
        var rows = try XCTUnwrap(file["spaces"].elements?.first?["records"].fields)
        let plans = try XCTUnwrap(rows["setPlans"]?.elements)
        let missing = try XCTUnwrap(plans.last)
        rows["setPlans"] = .array(Array(plans.dropLast()))
        var section = try XCTUnwrap(file["spaces"].elements?.first?.fields)
        section["records"] = .object(rows)
        var raw = try XCTUnwrap(file.fields)
        raw["spaces"] = .array([.object(section)])
        let bytes = try JSON.object(raw).jsonData()
        let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: stamp.at)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.confirmPhoneRestore(preview, stamp)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Committed a cancelled restore")
        } catch is CancellationError {}
        try await store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER fail_regeneration BEFORE INSERT ON records
                WHEN NEW.kind = 'setPlans' AND EXISTS (SELECT 1 FROM records WHERE record_set = 'account')
                BEGIN SELECT RAISE(ABORT, 'regeneration interrupted'); END
                """)
        }
        do {
            _ = try await store.confirmPhoneRestore(preview, stamp)
            XCTFail("Expected regeneration to fail")
        } catch StoreError.sqlite(let code, _, let message) {
            XCTAssertEqual(code, SQLITE_CONSTRAINT)
            XCTAssertEqual(message, "regeneration interrupted")
        }
        let reader = try Database(url: url, readOnly: true)
        XCTAssertEqual(try reader.integer("SELECT version FROM shown_space"), 0)
        XCTAssertEqual(try reader.integer("SELECT count(*) FROM records"), 0)
        try await store.withWriter { try $0.execute("DROP TRIGGER fail_regeneration") }
        let count = try await store.confirmPhoneRestore(preview, stamp)
        XCTAssertEqual(count, 57)
        await fulfillment(of: [published], timeout: 1)
        XCTAssertEqual(try reader.integer("SELECT count(*) FROM records WHERE pending = 1"), 58)
        try await store.command(in: .local) { tx in
            let row = try XCTUnwrap(tx.record(.setPlans, key: missing.id))
            var expected = try XCTUnwrap(missing.fields)
            expected["createdAt"] = step["at"]
            expected["updatedAt"] = step["at"]
            XCTAssertEqual(try JSON(json: Data(row.payload.utf8)), .object(expected))
        }
    }
}

extension PhoneBackupTests {
    func testDiskFullDuringRestoreLeavesNoPartialMerge() async throws {
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        let at: Int64 = 1234
        let stamp = TrainingWrite(at: at, ids: Counter(offset: 0))
        let rows: [JSON] = (0..<16).map { i in
            ["id": .string("p\(i)"), "updatedAt": 1, "name": "test", "isTemplate": false, "weeks": 1,
             "notes": .string(String(repeating: "x", count: i == 0 ? 0 : 32_000))]
        }
        let bytes = try BackupRules.phoneSnapshot([.programs: rows], at: at).jsonData()
        let preview = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: at)
        try await store.withWriter { db in
            _ = try db.integer("PRAGMA max_page_count = 1")
        }
        do {
            _ = try await store.confirmPhoneRestore(preview, stamp)
            XCTFail("Expected SQLITE_FULL")
        } catch StoreError.sqlite(let code, _, _) {
            XCTAssertEqual(code, SQLITE_FULL)
        }
        let reader = try Database(url: url, readOnly: true)
        XCTAssertEqual(try reader.integer("SELECT count(*) FROM records"), 0)
        XCTAssertEqual(try reader.integer("SELECT version FROM shown_space"), 0)
        try await store.withWriter { db in
            _ = try db.integer("PRAGMA max_page_count = 10000")
        }
        let count = try await store.confirmPhoneRestore(preview, stamp)
        XCTAssertEqual(count, 16)
        XCTAssertEqual(try reader.integer("SELECT count(*) FROM records WHERE pending = 1"), 16)
    }
}

extension PhoneBackupTests {
    func testRegenerationDoesNotReopenAConflictWithAFastFileClock() async throws {
        let step = try Fixture.load("backup-phone-v1").actions[0]
        let stamp = try TrainingWrite(at: step.ms("at"), ids: Counter(offset: 100))
        let store = try WorkoutStore(url: temporaryURL())
        var file = try XCTUnwrap(step["result"].fields)
        var section = try XCTUnwrap(file["spaces"]?.elements?.first?.fields)
        var rows = try XCTUnwrap(section["records"]?.fields)
        var plans = try XCTUnwrap(rows["setPlans"]?.elements)
        var plan = try XCTUnwrap(plans.removeLast().fields)
        let original = plan["goalTime"]
        plan["goalTime"] = 123
        plan["updatedAt"] = .fraction(Double(stamp.at) + 0.5)
        plan["future"] = "preserved"
        rows["setPlans"] = .array(plans + [.object(plan)])
        section["records"] = .object(rows)
        file["spaces"] = .array([.object(section)])
        let data = try JSON.object(file).jsonData()
        for expected in [58, 0] {
            let preview = try await store.previewPhoneRestore(data, in: .local, includeAccount: true, now: stamp.at)
            let count = try await store.confirmPhoneRestore(preview, stamp)
            XCTAssertEqual(count, expected)
        }
        let exported = try await store.exportPhoneBackup(in: .local, at: stamp.at)
        let last = try XCTUnwrap(JSON(json: exported)["spaces"].elements?.first?["records"]["setPlans"].elements?.last)
        XCTAssertEqual(last["goalTime"], original)
        XCTAssertEqual(last["updatedAt"], plan["updatedAt"])
        XCTAssertEqual(last["future"], "preserved")
    }
}
