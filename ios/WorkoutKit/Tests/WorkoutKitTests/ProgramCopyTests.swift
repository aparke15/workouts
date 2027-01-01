import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct CopyIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}

private func copyStamp(_ at: Int64) -> TrainingWrite { TrainingWrite(at: at, ids: CopyIDs()) }

private let rowInput: RecordValue = [
    "name": "Row", "metric": "weight_reps", "repRange": "8-12", "defaultSets": 1,
    "startWeight": 20, "restSeconds": 90, "bar": "none", "perSide": ["weight": true],
    "progression": ["type": "double_progression", "increment": .numeric(2.5), "unit": "kg"],
]

private func trainSource(_ tx: borrowing StoreCommand) throws {
    _ = try tx.createProgram(name: "Original", weeks: 3, stamp("p"))
    try tx.activate("p", stamp())
    try tx.addDay(program: "p", name: "Gym", stamp("d"))
    try tx.addExercise(program: "p", day: "d", input: rowInput, stamp("row"))
    try tx.startWorkout(program: "p", day: "d", week: 1, stamp("session", 200))
    try tx.setWorkoutNote(XCTUnwrap(tx.trainingSnapshot().target), exercise: "row", text: "History", stamp("note", 210))
    try tx.logSet(plan: "row:w1:s1", weight: 22, reps: 12, stamp("log", 300))
    try tx.finishWorkout(stamp("work", 400))
    XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 2)
}

// Add a permanent replacement, temporary additions and a fully swapped
// giver to a trained program. Include every metric and later-week goals.
private func extendSource(_ tx: borrowing StoreCommand) throws {
    try tx.revise(.programs, payload(tx, .programs, "p"), stamp()) {
        $0["tags"] = .array(["gym", "winter"])
        $0["notes"] = "Block notes"
        $0["cycleWeeks"] = 1
    }
    try tx.revise(.exercises, payload(tx, .exercises, "row"), stamp()) {
        $0["weekSetCounts"] = ["2": 0, "02": 0, "3": 2]
        $0["supersetId"] = "pair"
    }
    func add(_ id: RecordKey, _ order: Int64, _ name: String, _ metric: String, _ range: String,
             _ extra: RecordValue.Fields = [:]) throws {
        var fields: RecordValue.Fields = [
            "programId": "p", "dayId": "d", "name": .string(name), "metric": .string(metric),
            "order": .integer(order), "repRange": .string(range), "defaultSets": 1,
            "activeFromWeek": 2, "weekSetCounts": [:], "restSeconds": 15,
            "progression": ["type": "none", "increment": 0, "unit": "kg"],
        ]
        fields.merge(extra) { _, new in new }
        try tx.insert(.exercises, stamp().newRow(fields, id: id))
    }
    try add("quick", 1, "Cable row", "weight_reps", "8-12", ["swapOf": "row", "activeUntilWeek": 2])
    try add("once", 2, "One time", "reps_only", "10", ["activeUntilWeek": 2])
    try add("old", 3, "Old", "weight_reps", "5", ["activeFromWeek": 1, "replacedById": "new", "activeUntilWeek": 1])
    try add("new", 3, "Press", "weight_reps", "5", ["startWeight": 60, "supersetId": "pair", "notes": "Slow"])
    try add("reps", 4, "Push up", "reps_only", "8", ["perSide": ["amount": true]])
    try add("hold", 5, "Hold", "time", "30s")
    try add("timer", 6, "Sprint", "interval", "tabata 20/10 × 2", ["timer": [
        "repeat": 1, "restBetween": 0, "blocks": .array([["kind": "tabata", "work": 20, "rest": 10, "rounds": 2]])]])
    try tx.regenerate("p", stamp())
    try tx.setGoal(program: "p", plan: "row:w3:s2", weight: 55, reps: 10, future: false, stamp())
    try tx.setGoal(program: "p", plan: "hold:w2:s1", seconds: 45, future: true, stamp())
    try tx.changeProgram("p", action: .end, reviewing: tx.programLineup(), confirmed: true, stamp("end", 500))
}

extension WorkoutStoreTests {
    func testProgramCopyTrainedMixedMetricsLineupBackupAndWeb() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try trainSource(tx)
            try extendSource(tx)
            _ = try tx.createProgram(name: "Current", weeks: 2, stamp("current"))
            try tx.activate("current", stamp())
            _ = try tx.createProgram(name: "Queued", weeks: 2, stamp("next"))
            try tx.changeProgram("next", action: .queue, reviewing: tx.programLineup(), stamp())
            _ = try tx.beginDraft(name: "Waiting", from: .scratch(weeks: 4, type: .strength),
                                  reviewing: tx.programLineup(), stamp("waiting"))
        }
        let source = try await store.command(in: .local) { tx in
            try RecordKind.allCases.filter { $0.set == .space }.flatMap { kind in
                try tx.programRows(kind, program: "p", includeDeleted: true)
            }
        }
        let ids = try await store.command(in: .local) { tx in
            let winter = try tx.copyProgram("p", name: " Winter ", asTemplate: false,
                                            reviewing: tx.programLineup(), copyStamp(600))
            let saved = try tx.copyProgram("p", name: "Routine", asTemplate: true,
                                           reviewing: tx.programLineup(), copyStamp(610))
            return (winter, saved)
        }
        let reopened = try WorkoutStore(url: url)
        let summer = try await reopened.command(in: .local) { tx in
            let review = try tx.programLineup()
            XCTAssertEqual(review.schedule.entry(ids.0)?.status, .inactive)
            XCTAssertEqual(review.templates.map(\.id), [ids.1])
            XCTAssertNil(review.schedule.entry(ids.1))
            XCTAssertThrowsError(try tx.copyProgram(ids.1, name: "Bad", asTemplate: false, reviewing: review, stamp()))
            XCTAssertThrowsError(try tx.copyProgram("waiting", name: "Bad", asTemplate: true, reviewing: review, stamp()))
            return try tx.beginDraft(name: "Summer", from: .template(ids.1), reviewing: review, copyStamp(620))
        }
        let file = try await reopened.exportPhoneBackup(in: .local, at: 700)
        if let dir = ProcessInfo.processInfo.environment["DRAFT_REPLAY_DIR"] {
            try file.write(to: URL(fileURLWithPath: dir).appendingPathComponent("copies.json"))
        }
        let restored = try WorkoutStore(url: temporaryStoreURL())
        let preview = try await restored.previewPhoneRestore(file, in: .local, includeAccount: false, now: 710)
        _ = try await restored.confirmPhoneRestore(preview, copyStamp(720))
        for writer in [reopened, restored] {
            try await writer.command(in: .local) { tx in
                let lineup = try tx.programLineup()
                XCTAssertEqual(lineup.schedule.current(.strength)?.id, "current")
                XCTAssertEqual(lineup.schedule.next(after: "current")?.id, "next")
                XCTAssertEqual(lineup.schedule.entry("p")?.status, .ended)
                XCTAssertEqual(lineup.schedule.entry(ids.0)?.status, .inactive)
                XCTAssertEqual(lineup.templates.map(\.id), [ids.1])
                XCTAssertEqual(lineup.drafts.map(\.id), [summer, "waiting"])
                let after = try RecordKind.allCases.filter { $0.set == .space }.flatMap { kind in
                    try tx.programRows(kind, program: "p", includeDeleted: true)
                }
                XCTAssertEqual(after, source)
                XCTAssertEqual(try tx.liveRows(.workouts, program: "p").count, 1)
                XCTAssertEqual(try tx.liveRows(.exerciseNotes, program: "p").count, 1)
                var seen = Set<RecordKey>(["row", "new", "reps", "hold", "timer"])
                for id in [ids.0, ids.1, summer] {
                    let full = try tx.trainingProgram(id)
                    let progress = full.progress
                    XCTAssertEqual(progress.currentWeek, 1)
                    XCTAssertEqual(full.program["tags"], .array(["gym", "winter"]))
                    XCTAssertFalse(full.program.has("endedAt"))
                    for kind: RecordKind in [.setLogs, .workouts, .exerciseNotes, .noteReplies, .programStates] {
                        XCTAssertTrue(try tx.liveRows(kind, program: id).isEmpty)
                    }
                    XCTAssertEqual(progress.exercises.compactMap { $0["name"].text }.sorted(),
                                   ["Hold", "Press", "Push up", "Row", "Sprint"])
                    XCTAssertEqual(progress.plans.count, 16)
                    for ex in progress.exercises {
                        XCTAssertTrue(seen.insert(ex.id).inserted)
                        XCTAssertEqual(ex["activeFromWeek"], 1)
                        XCTAssertEqual(ex["dayId"].key, progress.days.first?.id)
                    }
                    let row = try XCTUnwrap(progress.exercises.first { $0["name"] == "Row" })
                    XCTAssertEqual(row["startWeight"], 20)
                    XCTAssertEqual(row["weekSetCounts"], ["3": 2])
                    let key = SlotID.plan(row.id, week: 3, set: 2)
                    XCTAssertEqual(try payload(tx, .setPlans, key)["override"]["weight"], 55)
                    let version = try XCTUnwrap(tx.record(.programs, key: id)?.pending)
                    XCTAssertEqual(try tx.record(.setPlans, key: key)?.pending, version)
                }
            }
        }
    }

    /// Two live plans with a goal set by hand for the same set: every copy has
    /// one plan for it, with the goal chosen last, and the source keeps both.
    func testProgramCopyKeepsTheGoalChosenLastForEachSet() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try trainSource(tx)
            try tx.changeProgram("p", action: .end, reviewing: tx.programLineup(), confirmed: true, stamp("end", 500))
            _ = try tx.copyProgram("p", name: "Saved", asTemplate: true, reviewing: tx.programLineup(), stamp("saved", 510))
            for (id, extra) in [("row:w2:s1", "a-extra"), ("saved:w2:s1", "z-extra")] as [(RecordKey, String)] {
                let plan = try payload(tx, .setPlans, id)
                // The goal chosen first is on the row written last.
                try tx.revise(.setPlans, plan, stamp("first", 900)) {
                    $0["override"] = ["weight": 30, "reps": 9, "propagate": false]
                    $0["overrideAt"] = 520
                }
                var other = try XCTUnwrap(plan.fields)
                other["override"] = ["weight": 40, "reps": 8, "propagate": true]
                other["overrideAt"] = 530
                try tx.insert(.setPlans, stamp(extra, 530).newRow(other))
            }
        }
        let names = ["duplicate", "template", "draft"]
        for key in names {
            try await store.command(in: .local) { tx in
                let current = try tx.programLineup()
                let id = key == "draft"
                    ? try tx.beginDraft(name: "draft", from: .template("saved"), reviewing: current, stamp(key, 1000))
                    : try tx.copyProgram("p", name: key, asTemplate: key == "template",
                                         reviewing: current, stamp(key, 1000))
                XCTAssertEqual(id, RecordKey(key))
            }
        }
        let peer = try WorkoutStore(url: url)
        try await peer.command(in: .local) { tx in
            for id in names.map({ RecordKey($0) }) {
                let plans = try tx.trainingProgram(id).allPlans.sorted { ($0["week"].int ?? 0) < ($1["week"].int ?? 0) }
                XCTAssertEqual(plans.map { $0["week"] }, [1, 2, 3])
                XCTAssertEqual(plans.map { $0["override"]["weight"] }, [.null, 40, .null])
                XCTAssertEqual(plans[1]["override"], ["weight": 40, "reps": 8, "propagate": true])
                XCTAssertEqual(plans[1]["overrideAt"], 530)
                XCTAssertEqual(plans[2]["goalWeight"], 40) // It carries on into later weeks.
            }
            for id: RecordKey in ["p", "saved"] {
                XCTAssertEqual(try tx.trainingProgram(id).allPlans.filter { $0["week"] == 2 }.count, 2)
            }
        }
    }

    func testProgramCopyCollisionLimitsRollbackAndRetry() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try trainSource(tx)
            try tx.write(.setPlans, ["id": "taken:w2:s1", "updatedAt": 100, "deletedAt": 100])
            try tx.write(.programs, ["id": "big", "name": "T", "isTemplate": false, "weeks": 1,
                                    "updatedAt": 200, "notes": .string(String(repeating: "a", count: 99800))])
        }
        let review = try await store.command(in: .local) { try $0.programLineup() }
        for key in ["p", "taken", "retry", "large"] {
            do {
                try await store.command(in: .local) { tx in
                    let big = key == "large"
                    _ = try tx.copyProgram(big ? "big" : "p", name: big ? String(repeating: "a", count: 200) : "Copy",
                                           asTemplate: big, reviewing: review, stamp(key, 600))
                    if key == "retry" { throw CocoaError(.fileWriteOutOfSpace) }
                }
                XCTFail("Unexpected copy")
            } catch StoreError.invalidRecord { XCTAssertTrue(["taken", "p"].contains(key)) }
            catch PhoneBackupError.rowsWouldBeSkipped { XCTAssertEqual(key, "large") }
            catch CocoaError.fileWriteOutOfSpace { XCTAssertEqual(key, "retry") }
        }
        let peer = try WorkoutStore(url: url)
        try await peer.command(in: .local) { tx in
            XCTAssertEqual(try tx.pendingKeys(.programs).count, 2)
            XCTAssertEqual(try tx.pendingKeys(.setPlans).count, 4)
            XCTAssertNotNil(try tx.record(.setPlans, id: "taken:w2:s1")?.deletedAt)
            XCTAssertNil(try tx.record(.days, id: "taken"))
            XCTAssertNil(try tx.record(.exercises, id: "retry"))
        }
        try await store.command(in: .local) { tx in
            let name = String(repeating: "x", count: 205)
            let id = try tx.copyProgram("p", name: name, asTemplate: false, reviewing: review, stamp("retry", 610))
            XCTAssertEqual(try payload(tx, .programs, id)["name"].text, String(name.prefix(200)))
            XCTAssertEqual(try tx.trainingProgram(id).allPlans.count, 3)
        }
    }

    func testProgramCopyNameMatchesWebWhitespaceAndCodeUnits() throws {
        XCTAssertNil(ProgramCopyName("\u{feff}\n \u{a0}"))
        XCTAssertEqual(ProgramCopyName(" \u{feff}Summer \n")?.stored.string, "Summer")
        XCTAssertEqual(ProgramCopyName("\u{85}Winter")?.stored.string, "\u{85}Winter")
        let prefix = String(repeating: "a", count: 199)
        let name = try XCTUnwrap(ProgramCopyName(prefix + "🍎"))
        XCTAssertEqual(name.stored.units.count, Limits.name)
        XCTAssertNil(name.stored.string)
    }

    func testProgramCopyCancelAfterWritesAndEditIndependently() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try trainSource(tx)
            try tx.write(.setLogs, ["id": "orphan", "programId": "other", "exerciseId": "absent",
                                    "setPlanId": "linked:w2:s1", "week": 2, "done": false, "date": 500, "updatedAt": 500])
        }
        let review = try await store.command(in: .local) { try $0.programLineup() }
        do {
            try await store.command(in: .local) { tx in
                _ = try tx.copyProgram("p", name: "Unsafe", asTemplate: false, reviewing: review, stamp("linked", 600))
            }
            XCTFail("A copy must not adopt an existing log")
        } catch StoreError.invalidRecord {}
        let attempt = Task {
            try await store.command(in: .local) { tx in
                _ = try tx.copyProgram("p", name: "Stopped", asTemplate: true, reviewing: review, stamp("stop", 610))
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { try await attempt.value; XCTFail() } catch is CancellationError {}
        let peer = try WorkoutStore(url: url)
        try await peer.command(in: .local) { tx in
            XCTAssertNil(try tx.record(.programs, id: "stop"))
            XCTAssertNil(try tx.record(.setPlans, id: "linked:w1:s1"))
            XCTAssertEqual(try tx.pendingKeys(.programs).count, 1)
        }
        try await store.command(in: .local) { tx in
            let original = try tx.record(.programs, id: "p")
            let plan = try tx.record(.setPlans, id: "row:w2:s1")
            let id = try tx.copyProgram("p", name: "Another", asTemplate: false, reviewing: review, stamp("again", 620))
            try tx.setGoal(program: id, plan: "again:w2:s1", weight: 100, reps: 4, future: true, stamp("edit", 630))
            XCTAssertEqual(try payload(tx, .setPlans, "again:w2:s1")["override"]["weight"], 100)
            XCTAssertEqual(try tx.record(.programs, id: "p"), original)
            XCTAssertEqual(try tx.record(.setPlans, id: "row:w2:s1"), plan)
            XCTAssertEqual(try tx.programLineup().schedule.current(.strength)?.id, "p")
            XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 2)
        }
    }

    func testProgramCopyStaleReviewActiveWorkoutAndIsolation() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let peer = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in try trainSource(tx) }
        let review = try await store.command(in: .local) { try $0.programLineup() }
        try await peer.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.copyProgram("p", name: "Old", asTemplate: false, reviewing: review, stamp()))
            try tx.setGoal(program: "p", plan: "row:w2:s1", weight: 100, reps: nil, future: true, stamp())
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.copyProgram("p", name: "Old", asTemplate: true, reviewing: review, stamp()))
            XCTAssertThrowsError(try tx.copyProgram("p", name: "  ", asTemplate: false, reviewing: tx.programLineup(), stamp()))
            try tx.startWorkout(program: "p", day: "d", week: 2, stamp("busy", 700))
            XCTAssertThrowsError(try tx.copyProgram("p", name: "Busy", asTemplate: true, reviewing: tx.programLineup(), stamp()))
            try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), stamp("stop", 710))
        }
        let fresh = try await store.command(in: .local) { try $0.programLineup() }
        let other = try await store.switchShownSpace(owner: .account("a"), id: "other")
        try await store.command(in: other) { tx in
            _ = try tx.createProgram(name: "Other", weeks: 1, stamp("p"))
            XCTAssertThrowsError(try tx.copyProgram("p", name: "Leak", asTemplate: false, reviewing: fresh, stamp()))
            XCTAssertEqual(try tx.programLineup().schedule.entries.count, 1)
        }
        // An account's space copies its own programs.
        try await store.command(in: other) { tx in
            _ = try tx.copyProgram("p", name: "Signed in", asTemplate: false, reviewing: tx.programLineup(), stamp("signed-in"))
            XCTAssertEqual(try tx.programLineup().schedule.entries.count, 2)
        }
        let back = try await store.switchShownSpace(owner: .anonymous, id: ShownSpace.local.id)
        try await store.command(in: back) { tx in
            XCTAssertThrowsError(try tx.copyProgram("p", name: "Stale", asTemplate: false, reviewing: fresh, stamp()))
            XCTAssertEqual(try tx.programLineup().schedule.entries.count, 1)
        }
    }
}
