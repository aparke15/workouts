import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct RepsIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

private let pushUp: RecordValue = [
    "name": "Push-up", "metric": "reps_only", "defaultSets": 3, "repRange": "8-15",
    "restSeconds": 90, "progression": ["type": "double_progression", "unit": "kg", "increment": .numeric(2.5)],
]

private func mixed(_ tx: borrowing StoreCommand, linked: Bool = false) throws {
    _ = try tx.createProgram(name: "Mixed", weeks: 2, stamp("p"))
    try tx.activate("p", stamp())
    try tx.addDay(program: "p", name: "Day", stamp("d"))
    var fields = try XCTUnwrap(pushUp.fields)
    fields["startWeight"] = 42
    fields["bar"] = 20
    try tx.addExercise(program: "p", day: "d", input: .object(fields), stamp("r"))
    var row = try XCTUnwrap(exercise.fields)
    row["defaultSets"] = linked ? 2 : 1
    try tx.addExercise(program: "p", day: "d", input: .object(row), stamp("w"))
    if linked {
        try tx.linkToNext(program: "p", day: "d", week: 1, exercise: "r", next: "w", link: true, stamp("pair"))
    }
}

extension WorkoutStoreTests {
    // Normal package runs create their own file. The optional two-way replay
    // instead starts with an actual Dexie export, never expected log/plan data.
    func testRepsOnlyImportedProgramAndWebReplay() async throws {
        let directory = ProcessInfo.processInfo.environment["REPS_REPLAY_DIR"].map { URL(fileURLWithPath: $0) }
        let data: Data
        if let directory {
            data = try Data(contentsOf: directory.appendingPathComponent("web.json"))
        } else {
            let source = try WorkoutStore(url: temporaryStoreURL())
            try await source.command(in: .local) { try mixed($0) }
            let entries = try await source.programFiles(in: .local)
            data = try await source.exportProgram(XCTUnwrap(entries.first), at: 190)
        }
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let preview = try await store.previewProgramImport(data, in: .local)
        let id = try await store.confirmProgramImport(preview, TrainingWrite(at: 200, ids: RepsIDs())).id
        try await store.command(in: .local) { tx in
            try tx.activate(id, stamp("activate", 210))
            let full = try tx.trainingProgram(id)
            let day = try XCTUnwrap(full.progress.days.first).id
            let reps = try XCTUnwrap(full.progress.exercises.first { $0.phoneMetric == .repsOnly })
            let row = try XCTUnwrap(full.progress.exercises.first { $0.phoneMetric == .weighted })
            XCTAssertFalse(reps.has("startWeight") || reps.has("bar"))
            func slot(_ set: Int, _ week: Int = 1) -> RecordKey { SlotID.plan(reps.id, week: week, set: set) }
            XCTAssertEqual(try payload(tx, .setPlans, slot(1))["goalReps"], 15)
            try tx.setGoal(program: id, plan: slot(1, 2), reps: 7, future: false, stamp("later", 220))
            try tx.setGoal(program: id, plan: slot(1), reps: 0, future: true, stamp("zero", 230))
            XCTAssertEqual(try payload(tx, .setPlans, slot(1, 2))["goalReps"], 0)
            XCTAssertFalse(try payload(tx, .setPlans, slot(1, 2)).has("override"))
            try tx.clearGoal(program: id, plan: slot(1), metric: .repsOnly, stamp("reset", 240))
            XCTAssertEqual(try payload(tx, .setPlans, slot(1, 2))["goalReps"], 15)
            try tx.setGoal(program: id, plan: slot(1), reps: 10, future: true, stamp("goal", 250))
            try tx.startWorkout(program: id, day: day, week: 1, stamp("start", 260))
            try tx.logSet(plan: slot(1), reps: 0, stamp("zero", 270))
            try tx.logSet(plan: slot(2), reps: 17, stamp("best", 280))
            try tx.skipSet(plan: slot(3), stamp("skip", 290))
            try tx.logSet(plan: SlotID.plan(row.id, week: 1, set: 1), weight: 20, reps: 12, stamp("weight", 300))
            try tx.finishWorkout(stamp("work", 310))
            XCTAssertThrowsError(try tx.setGoal(program: id, plan: slot(1), reps: 11, future: false, stamp()))
            let next = try tx.trainingProgram(id).progress
            XCTAssertEqual(next.currentWeek, 2)
            XCTAssertEqual(try payload(tx, .setPlans, slot(1, 2))["goalReps"], 10)
            for plan in next.plans where plan["exerciseId"] == reps["id"] {
                XCTAssertFalse(plan.has("goalWeight") || plan["override"].has("weight"))
            }
            for key: RecordKey in ["zero", "best", "skip"] {
                let log = try payload(tx, .setLogs, key)
                XCTAssertFalse(log.has("actualWeight") || log.has("actualRounds") || log.has("actualTime"))
                XCTAssertEqual(log["done"] == true, key != "skip")
                XCTAssertEqual(log.has("actualReps"), key != "skip")
            }
            XCTAssertEqual(try tx.pendingKeys(.setLogs).count, 4)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let history = try tx.workoutHistory(LocalDates(calendar: .current))
            XCTAssertEqual(history.repsOnly.count, 1)
            let item = try XCTUnwrap(history.repsOnly.first)
            XCTAssertEqual(item.sessions.first?.logs.map { $0["actualReps"] }, [0, 17])
            XCTAssertEqual(item.best, 17)
        }
        let entries = try await reopened.programFiles(in: .local)
        let output = try await reopened.exportProgram(XCTUnwrap(entries.first), at: 320)
        if let directory { try output.write(to: directory.appendingPathComponent("swift.json")) }
    }

    func testRepsOnlyMixedSupersetRollbackRestUndoAndSelection() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let target = try await store.command(in: .local) { tx in
            try mixed(tx, linked: true)
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp())
            return try XCTUnwrap(tx.trainingSnapshot().target)
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.logSet(target: target, plan: "r:w1:s1", reps: 0, stamp("log", 200))
                throw Interrupted.offline
            }
            XCTFail("Expected rollback")
        } catch Interrupted.offline {}
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.trainingSnapshot().target, target)
            XCTAssertNil(try tx.session()?.undoSequence)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            for invalid in [-1.0, 100001, .infinity, .nan] {
                XCTAssertThrowsError(try tx.logSet(plan: "r:w1:s1", reps: invalid, stamp("bad")))
            }
            try tx.logSet(target: target, plan: "r:w1:s1", reps: 0, stamp("log", 200))
            XCTAssertNil(try tx.session()?.rest)
            try tx.logSet(plan: "w:w1:s1", weight: 20, reps: 9, stamp("weighted", 210))
            XCTAssertNotNil(try tx.session()?.runningRest)
            let current = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.logSelectedSet(current, plan: "r:w1:s3", reps: 9.5, stamp("out-of-order", 220))
        }
        let again = try WorkoutStore(url: url)
        try await again.command(in: .local) { tx in
            XCTAssertEqual(try payload(tx, .setLogs, "out-of-order")["actualReps"].number, 9.5)
            try tx.undoLastSet(sequence: XCTUnwrap(tx.session()?.undoSequence), stamp("undo", 230))
            let logs = try tx.trainingProgram("p").progress.logs
            XCTAssertEqual(logs.count, 2)
            XCTAssertEqual(try payload(tx, .setLogs, "weighted")["actualWeight"], 20)
            try tx.skipSet(plan: "r:w1:s2", stamp("skip", 240))
            XCTAssertFalse(try payload(tx, .setLogs, "skip").has("actualReps"))
            try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), stamp("discard", 250))
            XCTAssertNil(try tx.session())
        }
    }
}

extension WorkoutStoreTests {
    func testRepsOnlyPulledMetricChangeBothDirectionsRejectsStaleNextSelectedAndSwap() async throws {
        for wasWeighted in [true, false] {
            var weighted = try XCTUnwrap(exercise.fields)
            // Legacy exports can retain a starting weight even on a reps-only exercise.
            weighted["metric"] = wasWeighted ? "weight_reps" : "reps_only"
            let seed = RecordValue.object(weighted)
            let url = try temporaryStoreURL()
            let store = try WorkoutStore(url: url, initialSpace: home)
            let before = try await store.command(in: home) { tx in
                try tx.acceptRemote(.programs, data: block("p"))
                try tx.acceptRemote(.days, data: day("d", "p"))
                try tx.acceptRemote(.programStates, data: ["id": "p", "programId": "p", "status": "active", "updatedAt": 1])
                try tx.acceptRemote(.exercises, data: seed)
                try tx.regenerate("p", stamp())
                for id in try tx.pendingKeys(.setPlans) { try tx.settle(.setPlans, key: id, pending: tx.version) }
                try tx.setCursor(.space, revision: 5, knownKinds: RecordSet.space.kinds)
                try tx.startWorkout(program: "p", day: "d", week: 1, stamp())
                return try XCTUnwrap(tx.trainingSnapshot().target)
            }
            weighted["metric"] = wasWeighted ? "reps_only" : "weight_reps"
            weighted["updatedAt"] = 150
            try await LoadTransport([
                .pull(5, [arrival(6, .exercises, .object(weighted))]), .pull(6, []),
                .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(6, []),
            ]).run(store)
            let resumed = try WorkoutStore(url: url)
            try await resumed.command(in: home) { tx in
                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                XCTAssertEqual(target.revision, before.revision)
                XCTAssertNotEqual(target, before)
                let first: RecordKey = "e:w1:s1", second: RecordKey = "e:w1:s2"
                // Even resubmitting with the new shape needs a refreshed target.
                XCTAssertThrowsError(try tx.logSet(target: before, plan: first, weight: 10, reps: 8, stamp()))
                XCTAssertThrowsError(try tx.logSet(target: before, plan: first, reps: 8, stamp()))
                XCTAssertThrowsError(try tx.logSelectedSet(before, plan: second, weight: 10, reps: 8, stamp()))
                XCTAssertThrowsError(try tx.logSelectedSet(before, plan: second, reps: 8, stamp()))
                XCTAssertThrowsError(try tx.skipSet(target: before, plan: first, stamp()))
                XCTAssertThrowsError(try tx.quickSwap(before, exercise: "e", name: "Dip", startWeight: nil, stamp()))
                if wasWeighted {
                    XCTAssertThrowsError(try tx.logSet(plan: first, weight: 0, reps: 8, stamp()))
                    XCTAssertThrowsError(try tx.logSelectedSet(target, plan: second, weight: 0, reps: 8, stamp()))
                } else {
                    XCTAssertThrowsError(try tx.logSet(plan: first, reps: 8, stamp()))
                    XCTAssertThrowsError(try tx.logSelectedSet(target, plan: second, reps: 8, stamp()))
                }
                XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
                XCTAssertNil(try tx.session()?.undoSequence)
                if wasWeighted {
                    try tx.logSelectedSet(target, plan: second, reps: 0, stamp("ok", 200))
                } else {
                    try tx.logSelectedSet(target, plan: second, weight: 0, reps: 8, stamp("ok", 200))
                }
                XCTAssertEqual(try payload(tx, .setLogs, "ok").has("actualWeight"), !wasWeighted)
                let exit = try XCTUnwrap(tx.trainingSnapshot().target)
                if wasWeighted {
                    try tx.finishWorkout(TrainingWrite(at: 250, ids: RepsIDs()), target: exit, skippingOpen: true)
                } else {
                    try tx.discardWorkout(exit, stamp("exit", 250))
                }
                XCTAssertNil(try tx.session())
            }
        }
    }

    func testRepsOnlyGoalShapeBoundsAndUndoAfterMetricChange() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try mixed(tx)
            let reps: RecordKey = "r:w1:s1", weight: RecordKey = "w:w1:s1"
            XCTAssertThrowsError(try tx.setGoal(program: "p", plan: reps, weight: nil, reps: 10, future: false, stamp()))
            XCTAssertThrowsError(try tx.setGoal(program: "p", plan: weight, reps: 10, future: true, stamp()))
            XCTAssertThrowsError(try tx.clearGoal(program: "p", plan: reps, metric: .weighted, stamp()))
            XCTAssertThrowsError(try tx.clearGoal(program: "p", plan: weight, metric: .repsOnly, stamp()))
            for invalid in [-1.0, 100001, .nan, .infinity] {
                XCTAssertThrowsError(try tx.setGoal(program: "p", plan: reps, reps: invalid, future: false, stamp()))
            }
            XCTAssertFalse(try payload(tx, .setPlans, reps).has("override"))
            try tx.setGoal(program: "p", plan: reps, reps: 100000, future: false, stamp())
            XCTAssertEqual(try payload(tx, .setPlans, reps)["override"]["reps"], 100000)
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp())
            try tx.logSet(plan: reps, reps: 100000, stamp("log", 150))
            let sequence = try XCTUnwrap(tx.session()?.undoSequence)
            try tx.revise(.exercises, payload(tx, .exercises, "r"), stamp("changed", 160)) {
                $0["metric"] = "weight_reps"
            }
            try tx.undoLastSet(sequence: sequence, stamp("undo", 170))
            XCTAssertNil(try tx.session()?.undoSequence)
            XCTAssertFalse(try payload(tx, .setLogs, "log").has("deletedAt"))
            XCTAssertEqual(try payload(tx, .setLogs, "log")["actualReps"], 100000)
        }
    }

    func testRepsOnlyOneOffSwapGiveBackRepeatAndLastSet() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Park", stamp("park"))
            var input = try XCTUnwrap(pushUp.fields)
            input["defaultSets"] = 2
            input["lastSet"] = "failure"
            input["perSide"] = ["amount": true]
            try tx.addWorkoutExercise(XCTUnwrap(tx.trainingSnapshot().target), input: .object(input), stamp("r"))
            try tx.logSet(plan: "r:w1:s1", reps: 0, stamp("attempt", 200))
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            XCTAssertThrowsError(try tx.quickSwap(target, exercise: "r", name: "Dip", startWeight: 1, stamp()))
            try tx.quickSwap(target, exercise: "r", name: "Dip", startWeight: nil, stamp("dip", 210))
            let replacement = try payload(tx, .exercises, "dip")
            XCTAssertEqual(replacement.phoneMetric, .repsOnly)
            XCTAssertFalse(replacement.has("startWeight"))
            try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "dip", TrainingWrite(at: 220, ids: RepsIDs()))
            let plan = try XCTUnwrap(tx.trainingSnapshot().workout?.next)
            try tx.logSet(plan: plan.id, reps: 11, stamp("final", 230))
            XCTAssertEqual(try payload(tx, .setLogs, "final")["type"], "failure")
            try tx.finishWorkout(stamp("work", 240))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let source = try XCTUnwrap(tx.pastOneOffs().first?["dayId"].key)
            try tx.startOneOff(name: "Encore", from: source, TrainingWrite(at: 250, ids: RepsIDs()))
            let today = try XCTUnwrap(tx.trainingSnapshot().workout)
            XCTAssertEqual(today.exercises.count, 1)
            XCTAssertEqual(today.exercises.first?.phoneMetric, .repsOnly)
            XCTAssertEqual(today.exercises.first?["perSide"]["amount"], true)
            XCTAssertEqual(today.plans.count, 2)
            XCTAssertTrue(today.plans.allSatisfy { !$0.has("goalWeight") && $0["goalReps"] == 15 })
            try tx.logSet(plan: XCTUnwrap(today.next).id, reps: 0, stamp("zero", 260))
            let item = try XCTUnwrap(tx.workoutHistory(LocalDates(calendar: .current)).repsOnly.first)
            XCTAssertEqual(item.sessions.count, 2)
            XCTAssertTrue(item.sessions.allSatisfy(\.perSide))
            XCTAssertNil(item.last)
            XCTAssertEqual(item.best, 11)
        }
    }
}

extension WorkoutStoreTests {
    func testRepsOnlyNoLoadMixedDayAndAliasHistory() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            _ = try tx.createProgram(name: "Bodyweight", weeks: 2, stamp("p"))
            try tx.activate("p", stamp())
            try tx.addDay(program: "p", name: "Push", stamp("d"))
            var movement = try XCTUnwrap(pushUp.fields)
            movement["metric"] = "weight_reps"
            try tx.addExercise(program: "p", day: "d", input: .object(movement), stamp("weighted"))
            try tx.addExercise(program: "p", day: "d", input: pushUp, stamp("reps"))
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp())
            XCTAssertNil(try tx.trainingProgram("p").lastWeight(for: "weighted"))
            XCTAssertFalse(try payload(tx, .setPlans, "weighted:w1:s1").has("goalWeight"))
            try tx.logSet(plan: "weighted:w1:s1", weight: 20, reps: 80, stamp("weighted-1", 110))
            try tx.logSet(plan: "weighted:w1:s2", weight: 25, reps: 70, stamp("weighted-2", 120))
            XCTAssertEqual(try tx.trainingProgram("p").lastWeight(for: "weighted"), 25)
            try tx.skipSet(plan: "weighted:w1:s3", stamp("skip", 130))
            try tx.logSet(plan: "reps:w1:s1", reps: 8, stamp("work", 140))
            try tx.logSet(plan: "reps:w1:s2", reps: 10, stamp("warm", 150))
            try tx.logSet(plan: "reps:w1:s3", reps: 12, stamp("old", 160))
            try tx.finishWorkout(stamp("workout", 170))
            try tx.revise(.setLogs, payload(tx, .setLogs, "warm"), stamp("warmup", 180)) { $0["type"] = "warmup" }
            // A later skip for the same plan supersedes the earlier actual.
            var skip = try XCTUnwrap(payload(tx, .setLogs, "old").fields)
            skip["id"] = "new"
            skip["actualReps"] = nil
            skip["done"] = false
            skip["updatedAt"] = 200
            try tx.insert(.setLogs, .object(skip))
            try tx.startOneOff(name: "Extra", stamp("outdoors", 210))
            movement["metric"] = "reps_only"
            movement["name"] = "PUSHUPS"
            movement["defaultSets"] = 1
            try tx.addWorkoutExercise(XCTUnwrap(tx.trainingSnapshot().target), input: .object(movement), stamp("alias", 220))
            try tx.logSet(plan: "alias:w1:s1", reps: 5, stamp("last", 230))
            try tx.finishWorkout(stamp("extra", 240))
            let list = try tx.workoutHistory(LocalDates(calendar: .current)).repsOnly
            XCTAssertEqual(list.count, 1)
            let history = try XCTUnwrap(list.first)
            XCTAssertEqual(history.name, "PUSHUPS")
            XCTAssertEqual(history.sessions.map { $0.logs.map(\.id) }, [["last"], ["work", "warm"], ["weighted-1", "weighted-2"]])
            XCTAssertEqual(history.last, 5)
            XCTAssertEqual(history.best, 80)
        }
    }
}

extension WorkoutStoreTests {
    func testRepsOnlyRepeatImportedLegacyOneOffPreservesLoadFieldsInBackup() async throws {
        var legacy = try XCTUnwrap(exercise.fields)
        legacy["programId"] = "one-offs"
        legacy["metric"] = "reps_only"
        legacy["name"] = "Legacy"
        legacy["bar"] = "ez"
        legacy["defaultSets"] = 1
        let file = BackupRules.phoneSnapshot([
            .programs: [block("one-offs")], .days: [day("d", "one-offs")], .exercises: [.object(legacy)]
        ], at: 100)
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let review = try await store.previewPhoneRestore(file.jsonData(), in: .local, includeAccount: false, now: 100)
        _ = try await store.confirmPhoneRestore(review, stamp("restore"))
        try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Repeat", from: "d", TrainingWrite(at: 200, ids: RepsIDs()))
            let workout = try XCTUnwrap(tx.trainingSnapshot().workout)
            let copy = try XCTUnwrap(workout.exercises.first)
            XCTAssertEqual(copy["startWeight"], 20)
            XCTAssertEqual(copy["bar"], "ez")
            let plan = try XCTUnwrap(workout.next)
            XCTAssertFalse(plan.has("goalWeight"))
            try tx.logSet(plan: plan.id, reps: 0, stamp("done", 210))
            try tx.finishWorkout(stamp("finished", 220))
        }
        let reopened = try WorkoutStore(url: url)
        let exported = try await reopened.exportPhoneBackup(in: .local, at: 300)
        let rows = try XCTUnwrap(RecordValue(json: exported)["spaces"].elements?.first?["records"])
        let copies = try XCTUnwrap(rows["exercises"].elements)
        XCTAssertEqual(copies.count, 2)
        XCTAssertTrue(copies.allSatisfy { $0["bar"] == "ez" && $0["startWeight"] == 20 })
        let log = try XCTUnwrap(rows["setLogs"].elements?.first)
        XCTAssertEqual(log["actualReps"], 0)
        XCTAssertFalse(log.has("actualWeight"))
        if let folder = ProcessInfo.processInfo.environment["REPS_REPLAY_DIR"] {
            try exported.write(to: URL(fileURLWithPath: folder).appendingPathComponent("legacy.json"))
        }
    }

    func testRepsOnlyNativeMixedHistoryAndExport() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            _ = try tx.createProgram(name: "From phone", weeks: 2, stamp("p"))
            try tx.activate("p", stamp())
            try tx.addDay(program: "p", name: "Mixed", stamp("d"))
            let weighted = PhoneMetric.weighted.exerciseInput(
                name: "Custom move", sets: 2, range: "8-12", restSeconds: 0, unit: "lb",
                increment: 5, progression: "fixed_increment", startWeight: 0, repsPerSide: nil, lastSet: "", notes: "")
            let reps = PhoneMetric.repsOnly.exerciseInput(
                name: "Custom move", sets: 2, range: "8-15", restSeconds: 75, unit: "kg",
                increment: 2.5, progression: "double_progression", startWeight: 42, repsPerSide: true,
                lastSet: "amrap", notes: "Steady")
            try tx.addExercise(program: "p", day: "d", input: weighted, stamp("w", 110))
            try tx.addExercise(program: "p", day: "d", input: reps, stamp("r", 120))
            try tx.linkToNext(program: "p", day: "d", week: 1, exercise: "w", next: "r", link: true, stamp("pair", 130))
            // This unlogged exercise decides the label and metric for the shared key.
            let head = PhoneMetric.repsOnly.exerciseInput(
                name: "CUSTOM  Move", sets: 1, range: "8-15", restSeconds: 90, unit: "lb",
                increment: 5, progression: "double_progression", startWeight: nil, repsPerSide: nil,
                lastSet: "", notes: "")
            try tx.addExercise(program: "p", day: "d", input: head, stamp("head", 140))
            try tx.setGoal(program: "p", plan: "r:w1:s2", reps: 0, future: true, stamp("goal", 150))
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 160))
            try tx.logSet(plan: "w:w1:s1", weight: 20, reps: 80, stamp("weighted", 170))
            try tx.logSet(plan: "r:w1:s1", reps: 8, stamp("reps", 180))
            try tx.skipSet(plan: "w:w1:s2", stamp("skip", 190))
            try tx.logSet(plan: "r:w1:s2", reps: 0, stamp("zero", 200))
            try tx.skipSet(plan: "head:w1:s1", stamp("skip-head", 210))
            try tx.finishWorkout(stamp("finish", 220))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let item = try XCTUnwrap(tx.workoutHistory(LocalDates(calendar: .current)).repsOnly.first)
            XCTAssertEqual(item.name, "CUSTOM  Move")
            XCTAssertEqual(item.metric, "reps_only")
            XCTAssertTrue(item.mixed)
            XCTAssertEqual(item.suggestions.last, 8)
            XCTAssertEqual(item.suggestions.best, 80)
            XCTAssertEqual(item.last, 8)
            XCTAssertEqual(item.best, 80)
            XCTAssertEqual(item.sessions.map { $0.logs.map(\.id) }, [["reps", "zero"], ["weighted"]])
        }
        let entries = try await reopened.programFiles(in: .local)
        let file = try await reopened.exportProgram(XCTUnwrap(entries.first), at: 300)
        if let folder = ProcessInfo.processInfo.environment["REPS_REPLAY_DIR"] {
            try file.write(to: URL(fileURLWithPath: folder).appendingPathComponent("native.json"))
        }
    }
}

extension WorkoutStoreTests {
    func testRepsOnlyHistoryHeadsAliasesAndLiveTraining() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let history = try await store.command(in: .local) { tx in
            try tx.insert(.programs, block("p"))
            try tx.insert(.programs, ["id": "gone", "name": "Gone", "weeks": 1, "isTemplate": false,
                                      "deletedAt": 10, "updatedAt": 10])
            try tx.insert(.programs, ["id": "template", "name": "Template", "weeks": 1,
                                      "isTemplate": true, "updatedAt": 10])
            try tx.insert(.days, day("d", "p"))
            // The most recent exercise may have no log. An alias for
            // a different metric stays under its literal normalized name.
            for (id, name, metric, at, program) in [
                ("a", "Push-up", "weight_reps", 1, "p"),
                ("b", "PUSHUPS", "reps_only", 2, "p"),
                ("c", "pushups", "weight_reps", 3, "p"),
                ("d", "  Push-up  ", "weight_reps", 4, "p"),
                ("x", "Push-up", "reps_only", 5, "template"),
                ("y", "Push-up", "reps_only", 6, "gone"),
                ("e", "Other", "reps_only", 7, "p"),
                ("f", "OTHER", "weight_reps", 8, "p"),
                ("g", "other", "reps_only", 8, "p"),
            ] {
                var fields = try XCTUnwrap(exercise.fields)
                fields["id"] = .string(id)
                fields["name"] = .string(name)
                fields["metric"] = .string(metric)
                fields["programId"] = .string(program)
                fields["updatedAt"] = .integer(Int64(at))
                if id == "a" { fields["deletedAt"] = 1 }
                if id == "d" { fields["progression"] = ["type": "none", "unit": "lb", "increment": 0] }
                try tx.insert(.exercises, .object(fields))
            }
            func log(_ id: String, _ ex: String, _ date: Int64, _ reps: Int64, weight: Int64? = nil,
                     plan: String? = nil, program: String = "p", done: Bool = true) -> RecordValue {
                var fields: RecordValue.Fields = [
                    "id": .string(id), "programId": .string(program), "exerciseId": .string(ex),
                    "setPlanId": .string(plan ?? id), "week": 1, "date": .integer(date),
                    "updatedAt": .integer(date), "done": .bool(done), "actualReps": .integer(reps),
                ]
                fields["actualWeight"] = weight.map(RecordValue.integer)
                return .object(fields)
            }
            for row in [
                log("a1", "a", 10, 80, weight: 5), log("a2", "a", 11, 4, weight: 25),
                log("b1", "b", 20, 8), log("c1", "c", 30, 95, weight: 40),
                log("e1", "e", 40, 7), log("f1", "f", 50, 12, weight: 15),
                log("f2", "f", 51, 3, weight: 20), log("f3", "f", 52, 4, weight: 20),
                log("old", "b", 60, 98), log("winner", "b", 60, 0, plan: "old", done: false),
                log("orphan", "b", 70, 99, plan: "b1", program: "missing"),
                log("deleted", "y", 80, 99, plan: "a1", program: "gone"),
                log("template", "x", 90, 99, program: "template"),
            ] { try tx.insert(.setLogs, row) }
            return try tx.workoutHistory(LocalDates(calendar: .current)).repsOnly
        }
        XCTAssertEqual(history.count, 2)
        let push = try XCTUnwrap(history.first { $0.id == "push-up" })
        XCTAssertEqual(push.name, "Push-up")
        XCTAssertEqual(push.metric, "weight_reps")
        XCTAssertEqual(push.sessions.map { $0.logs.map(\.id) }, [["b1"], ["a1", "a2"]])
        XCTAssertEqual(push.best, 80)
        XCTAssertNil(push.suggestions.last)
        XCTAssertEqual(push.suggestions.best, 4)
        let other = try XCTUnwrap(history.first { $0.id == "other" })
        XCTAssertEqual(other.name, "OTHER")
        XCTAssertEqual(other.metric, "weight_reps")
        XCTAssertEqual(other.suggestions.last, 4)
        XCTAssertNil(other.suggestions.best)
        if let folder = ProcessInfo.processInfo.environment["REPS_REPLAY_DIR"] {
            let dir = URL(fileURLWithPath: folder)
            try await store.exportPhoneBackup(in: .local, at: 100).write(to: dir.appendingPathComponent("history.json"))
            let results = history.map { item -> RecordValue in
                ["key": .stringUnits(item.id), "name": .string(item.name), "metric": .string(item.metric),
                 "sessions": .array(item.sessions.map { .array($0.logs.map { $0["actualReps"] }) }),
                 "record": item.best.map(RecordValue.numeric) ?? .null,
                 "last": item.suggestions.last.map(RecordValue.numeric) ?? .null,
                 "best": item.suggestions.best.map(RecordValue.numeric) ?? .null]
            }
            try RecordValue.array(results).jsonData().write(to: dir.appendingPathComponent("history-results.json"))
        }
    }
}
