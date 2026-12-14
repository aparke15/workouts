import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

extension PhoneBackupTests {
    private func restore(_ rows: [RecordKind: [JSON]], to store: WorkoutStore,
                         in space: ShownSpace = .local, ids: Counter = Counter(offset: 0)) async throws -> Int {
        let data = try BackupRules.phoneSnapshot(rows, at: 100).jsonData()
        let preview = try await store.previewPhoneRestore(data, in: space, includeAccount: true, now: 100)
        XCTAssertNil(BackupRules.describeSkipped(preview.skipped))
        return try await store.confirmPhoneRestore(preview, TrainingWrite(at: 100, ids: ids))
    }

    private func program(_ id: RecordKey, template: Bool = false, draft: Bool = false) -> JSON {
        ["id": .stringUnits(id), "name": "test", "weeks": 1, "updatedAt": 1,
         "isTemplate": .bool(template), "draft": .bool(draft)]
    }

    private func active(_ id: RecordKey, at: JSON = 5) -> JSON {
        ["id": .stringUnits(id), "programId": .stringUnits(id), "status": "active", "updatedAt": at]
    }

    func testRestoredActiveStatesRequireVisibleLiveProgramsAcrossReopen() async throws {
        for fallback in [false, true] {
            let url = try temporaryURL()
            let expected: RecordKey? = fallback ? "visible" : nil
            do {
                let store = try WorkoutStore(url: url)
                _ = try await restore([.programs: [program("gone")], .programStates: [active("gone", at: 9)]], to: store)
                // Web deleteProgram leaves the active state in place.
                var programs: [JSON] = [
                    ["id": "gone", "updatedAt": 10, "deletedAt": 10], program("template", template: true),
                    program("draft", draft: true), program(SlotID.oneOffs),
                ]
                var states = [active("missing"), active("template"), active("draft"), active(SlotID.oneOffs)]
                if fallback {
                    programs.append(program("visible"))
                    states.append(active("visible", at: 2))
                }
                _ = try await restore([.programs: programs, .programStates: states], to: store)
                try await store.command(in: .local) { tx in
                    XCTAssertEqual(try tx.trainingSnapshot().program?.program.id, expected)
                    XCTAssertNotNil(try tx.record(.programStates, id: "gone"))
                }
            }
            let reopened = try WorkoutStore(url: url)
            try await reopened.command(in: .local) { tx in
                XCTAssertEqual(try tx.trainingSnapshot().program?.program.id, expected)
                // An in-progress one-off still takes precedence over the program list.
                try tx.startOneOff(name: "today", TrainingWrite(at: 101, ids: Counter(offset: 0)))
                XCTAssertEqual(try tx.trainingSnapshot().program?.program.id, SlotID.oneOffs)
            }
        }
    }

    func testRestoredActiveStateTiesUseProgramUTF16Order() async throws {
        let lone = RecordKey(utf16: [0xd800])
        let replacement: RecordKey = "�"
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        _ = try await restore([
            .programs: [program(lone), program(replacement)],
            .programStates: [active(lone, at: .fraction(2.5)), active(replacement, at: .fraction(2.5))],
        ], to: store)
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.trainingSnapshot().program?.program.id, replacement)
        }
        _ = try await restore([.programStates: [active(lone, at: .fraction(2.75))]], to: reopened)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.trainingSnapshot().program?.program.id, lone)
        }
    }

    private func slotRows(_ exercise: RecordKey) -> [RecordKind: [JSON]] {
        let slot = SlotID.plan(exercise, week: 1, set: 1)
        return [
            .programs: [program("p")],
            .days: [["id": "d", "programId": "p", "name": "day", "order": 0, "type": "strength", "updatedAt": 1]],
            .exercises: [[
                "id": .stringUnits(exercise), "programId": "p", "dayId": "d", "name": "press", "order": 0,
                "activeFromWeek": 1, "metric": "reps_only", "repRange": "8", "restSeconds": 0, "defaultSets": 1,
                "weekSetCounts": [:], "progression": ["type": "none", "unit": "kg", "increment": 0], "updatedAt": 1,
            ]],
            .setPlans: [["id": .stringUnits(slot), "programId": "p", "exerciseId": .stringUnits(exercise),
                         "week": 1, "setNumber": 1, "updatedAt": 2, "deletedAt": 2, "future": "archived"]],
        ]
    }

    private func log(_ exercise: RecordKey, program: JSON = "p", deleted: Bool = false) -> JSON {
        var fields: JSON.Fields = [
            "id": "log", "programId": program, "exerciseId": "absent", "date": 2, "week": 1, "done": true,
            "setPlanId": .stringUnits(SlotID.plan(exercise, week: 1, set: 1)), "updatedAt": 3,
        ]
        if deleted { fields["deletedAt"] = 3 }
        return .object(fields)
    }

    func testArchivedSlotSurvivesReferencesOutsideTrainingProgressAndRepeat() async throws {
        for (exercise, source) in [(RecordKey("e"), JSON.string("p")), (RecordKey(utf16: [0xd800]), "other")] {
            let store = try WorkoutStore(url: temporaryURL())
            let ids = Counter(offset: 0)
            var rows = slotRows(exercise)
            rows[.setLogs] = [log(exercise, program: source)]
            let archived = try XCTUnwrap(rows[.setPlans]?.first)
            for expected in [5, 0] {
                let merged = try await restore(rows, to: store, ids: ids)
                XCTAssertEqual(merged, expected)
                XCTAssertEqual(ids.drawn.count, 1)
                try await store.command(in: .local) { tx in
                    let old = try XCTUnwrap(tx.record(.setPlans, key: archived.id))
                    XCTAssertEqual(try JSON(json: Data(old.payload.utf8)), archived)
                    let fresh = try XCTUnwrap(ids.drawn.first)
                    XCTAssertEqual(try tx.trainingProgram("p").allPlans.map(\.id), [RecordKey(fresh)])
                    XCTAssertEqual(try tx.record(.setPlans, id: fresh)?.pending, 1)
                }
            }
        }
    }

    func testLiveReferenceWithoutAnExistingPlanUsesTheSlot() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        var rows = slotRows("e")
        rows[.setPlans] = []
        rows[.setLogs] = [log("e")]
        let ids = Counter(offset: 0)
        _ = try await restore(rows, to: store, ids: ids)
        XCTAssertTrue(ids.drawn.isEmpty)
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.trainingProgram("p").allPlans.map(\.id), ["e:w1:s1"])
        }
    }

    func testSlotReuseIgnoresDeletedLogsOtherScopesAndDistinctUTF16Keys() async throws {
        let store = try WorkoutStore(url: temporaryURL())
        let lone = RecordKey(utf16: [0xd800])
        let foreignLog = log(lone)
        for other in [ShownSpace(owner: .anonymous, id: "elsewhere"), ShownSpace(owner: .account("u"), id: "local")] {
            let space = try await store.switchShownSpace(owner: other.owner, id: other.id)
            try await store.command(in: space) { try $0.write(.setLogs, foreignLog) }
        }
        let local = try await store.switchShownSpace(owner: .anonymous, id: "local")
        var rows = slotRows(lone)
        var distinct = try XCTUnwrap(log("�").fields)
        distinct["id"] = "distinct"
        rows[.setLogs] = [log(lone, deleted: true), .object(distinct)]
        let ids = Counter(offset: 0)
        _ = try await restore(rows, to: store, in: local, ids: ids)
        XCTAssertTrue(ids.drawn.isEmpty)
        try await store.command(in: local) { tx in
            XCTAssertEqual(try tx.trainingProgram("p").allPlans.map(\.id), [SlotID.plan(lone, week: 1, set: 1)])
        }
    }
}
