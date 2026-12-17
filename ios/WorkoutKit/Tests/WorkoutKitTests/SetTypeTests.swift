import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct SetTypeIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

private func exercise(_ metric: PhoneMetric, _ last: String, sets: Int = 3) -> RecordValue {
    metric.exerciseInput(name: "Bench press", sets: sets, range: metric == .time ? "30s-45s" : "8-12",
                         restSeconds: 90, unit: "kg", increment: 2.5, progression: "double_progression",
                         startWeight: 100, repsPerSide: nil, lastSet: last, notes: "")
}

private func prepare(_ tx: borrowing StoreCommand, _ last: String, metric: PhoneMetric = .weighted, another: Bool = false) throws {
    _ = try tx.createProgram(name: "Volume", weeks: 2, stamp("p"))
    try tx.activate("p", stamp())
    try tx.addDay(program: "p", name: "Push", stamp("d"))
    try tx.addExercise(program: "p", day: "d", input: exercise(metric, last), stamp("e", 110))
    if another {
        let input = PhoneMetric.repsOnly.exerciseInput(name: "Chin-up", sets: 1, range: "8-12", restSeconds: 90,
            unit: "kg", increment: 2.5, progression: "double_progression", startWeight: nil,
            repsPerSide: nil, lastSet: "amrap", notes: "")
        try tx.addExercise(program: "p", day: "d", input: input, stamp("r", 115))
    }
    try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 120))
}

extension WorkoutStoreTests {
    func testSetTypesWorkProgressionReportDropAndJSONReplay() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let review = try await store.command(in: .local) { tx in
            try prepare(tx, "amrap", another: true)
            let input = try tx.trainingSnapshot()
            let ex = try XCTUnwrap(input.workout?.exercises.first)
            let plates = try XCTUnwrap(input.equipment.plates(for: ex))
            let ramp = try XCTUnwrap(input.program?.warmup(for: ex, in: XCTUnwrap(input.workout), using: plates))
            try tx.toggleWarmup(0, exercise: "e", steps: ramp, target: XCTUnwrap(input.target))
            XCTAssertEqual(try tx.pendingKeys(.setLogs).count, 0)
            try tx.logSet(plan: "e:w1:s1", weight: 150, reps: 2, type: .warmup, stamp("warm", 130))
            let first = try tx.trainingSnapshot()
            XCTAssertEqual(first.workout?.workCount, 0)
            XCTAssertEqual(first.session?.ticks(for: "e"), [0])
            XCTAssertNotNil(first.session?.runningRest)
            XCTAssertEqual(try first.program?.warmup(for: ex, in: XCTUnwrap(first.workout), using: plates), ramp)
            XCTAssertTrue(try tx.workoutHistory(LocalDates(calendar: .current)).days.isEmpty)
            try tx.logSet(plan: "e:w1:s2", weight: 100, reps: 12, type: .failure, stamp("work", 140))
            let second = try tx.trainingSnapshot()
            XCTAssertEqual(try second.program?.warmup(for: ex, in: XCTUnwrap(second.workout), using: plates), [])
            try tx.logSet(target: second.target, plan: "e:w1:s3", weight: 103, reps: 15, stamp("plus", 150))
            XCTAssertEqual(try payload(tx, .setLogs, "plus")["type"], "amrap")
            XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"].number, 102.5)
            XCTAssertNotNil(try tx.session()?.runningRest)
            return try XCTUnwrap(tx.trainingSnapshot().target)
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.appendDrop(review, exercise: payload(tx, .exercises, "e"), stamp("added", 160))
                XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "e:w1:s4")
                throw Interrupted.offline
            }
            XCTFail("Expected rollback")
        } catch Interrupted.offline {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.trainingSnapshot().target, review)
            XCTAssertNil(try tx.record(.setPlans, id: "e:w1:s4"))
            let ex = try payload(tx, .exercises, "e")
            try tx.appendDrop(review, exercise: ex, stamp("added", 160))
            XCTAssertThrowsError(try tx.appendDrop(review, exercise: ex, stamp("dup", 161)))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let snapshot = try tx.trainingSnapshot()
            let day = try XCTUnwrap(snapshot.workout)
            let ex = try XCTUnwrap(day.exercises.first)
            let plan = try XCTUnwrap(day.next)
            XCTAssertEqual(snapshot.session?.openingType(ex, plan: plan, in: day), "drop")
            XCTAssertNil(snapshot.session?.rest)
            XCTAssertEqual(day.previousWeight(for: plan), 103)
            let weight = SetRules.dropWeight(from: try XCTUnwrap(day.previousWeight(for: plan)), increment: 2.5, unit: "kg")
            XCTAssertEqual(weight, 80)
            try tx.logSet(target: snapshot.target, plan: plan.id, weight: weight, reps: 4, stamp("d1", 170))
            try tx.undoLastSet(sequence: XCTUnwrap(tx.session()?.undoSequence), stamp("undo", 180))
            XCTAssertEqual(try tx.trainingSnapshot().session?.openingType(ex, plan: plan, in: day), "drop")
            try tx.logSet(plan: plan.id, weight: weight, reps: 4, stamp("drop", 190))
            let full = try tx.trainingProgram("p")
            XCTAssertEqual(full.day("d", week: 1).workCount, 3)
            XCTAssertEqual(full.lastWeight(for: "e"), 103)
            XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"].number, 102.5)
            XCTAssertNil(try tx.record(.setPlans, id: "e:w2:s4"))
            let counts = ProgramResults(full).total
            XCTAssertEqual([counts.warmup, counts.drop, counts.above, counts.at, counts.below], [1, 1, 1, 1, 0])
            let history = try tx.workoutHistory(LocalDates(calendar: .current))
            XCTAssertEqual(history.days.first?.1.first?["sets"], 3)
            XCTAssertEqual(history.exerciseHistories.first?.topWeight?.weight, 103)
            XCTAssertEqual(history.exerciseHistories.first?.sessions.first?.logs.count, 4)
            XCTAssertEqual(history.exerciseHistories.first?.sessions.first?.volume, 3065)
            XCTAssertEqual(full.recommendations.first?["rec"]["weight"].number, 105.5)
            try tx.finishWorkout(TrainingWrite(at: 200, ids: SetTypeIDs()), skippingOpen: true)
        }
        let entries = try await reopened.programFiles(in: .local)
        let data = try await reopened.exportProgram(XCTUnwrap(entries.first), at: 210)
        if let dir = ProcessInfo.processInfo.environment["SET_TYPE_REPLAY_DIR"] {
            try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("native.json"))
        }
        let other = try WorkoutStore(url: temporaryStoreURL())
        let preview = try await other.previewProgramImport(data, in: .local)
        let copy = try await other.confirmProgramImport(preview, TrainingWrite(at: 220, ids: SetTypeIDs())).id
        let observations = try await other.command(in: .local) { tx -> RecordValue in
            let full = try tx.trainingProgram(copy)
            XCTAssertEqual(full.progress.exercises.map { $0["lastSet"] }, ["amrap", "amrap"])
            XCTAssertEqual(full.progress.logs.sorted { ($0["date"].int ?? 0) < ($1["date"].int ?? 0) }.map { $0["type"] },
                           ["warmup", "failure", "amrap", "drop", .null])
            let report = ProgramResults(full).total
            XCTAssertEqual(report.done, 2)
            let day = full.day(try XCTUnwrap(full.progress.days.first).id, week: 1)
            let rows = try day.plans.map { plan -> RecordValue in
                let ex = try XCTUnwrap(day.exercises.first { $0["id"] == plan["exerciseId"] })
                let log = day.logs[plan.id]
                let kind = SetRules.typeOf(ex, plan: plan, plans: day.plans, log: log)
                let status = Goals.status(metric: ex["metric"].text ?? "", goal: Goals.effective(plan), log: log)
                return ["name": ex["name"], "set": plan["setNumber"], "type": kind.map(RecordValue.string) ?? .null,
                        "status": .string(status)]
            }
            let history = try XCTUnwrap(tx.workoutHistory(LocalDates(calendar: .current)).exerciseHistories.first)
            let top = try XCTUnwrap(history.topWeight)
            return ["rows": .array(rows), "work": .integer(Int64(day.workCount)),
                    "volume": .numeric(try XCTUnwrap(history.sessions.first?.volume)),
                    "top": ["weight": .numeric(top.weight), "reps": .numeric(top.reps)],
                    "recommendation": try XCTUnwrap(full.recommendations.first)["rec"]["weight"],
                    "judged": .integer(Int64(report.done))]
        }
        if let dir = ProcessInfo.processInfo.environment["SET_TYPE_REPLAY_DIR"] {
            try observations.jsonData().write(to: URL(fileURLWithPath: dir).appendingPathComponent("history.json"))
        }
    }

    func testSetTypesDropRestNormalOverrideAndSkip() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try prepare(tx, "drop")
            try tx.logSet(plan: "e:w1:s1", weight: 100, reps: 12, stamp("one", 130))
            XCTAssertNotNil(try tx.session()?.rest)
            try tx.skipSet(plan: "e:w1:s2", stamp("skip", 140))
            XCTAssertNil(try tx.session()?.rest)
            let snapshot = try tx.trainingSnapshot()
            let day = try XCTUnwrap(snapshot.workout)
            XCTAssertEqual(try day.previousWeight(for: XCTUnwrap(day.next)), 100)
            let plan: RecordKey = "e:w1:s3"
            try tx.logSelectedSet(XCTUnwrap(snapshot.target), plan: plan, weight: 80, reps: 8,
                                  type: .normal, stamp("normal", 150))
            let log = try payload(tx, .setLogs, "normal")
            XCTAssertFalse(log.has("type"))
            let ex = try XCTUnwrap(day.exercises.first), row = try XCTUnwrap(day.next)
            XCTAssertNil(SetRules.typeOf(ex, plan: row, plans: day.plans, log: log))
            try tx.undoLastSet(sequence: XCTUnwrap(tx.session()?.undoSequence), stamp("undo", 160))
            try tx.skipSet(plan: plan, stamp("last", 170))
            let skip = try payload(tx, .setLogs, "last")
            XCTAssertFalse(skip.has("type") || skip.has("actualWeight"))
            XCTAssertEqual(SetRules.typeOf(ex, plan: row, plans: day.plans, log: skip), "drop")
            XCTAssertEqual(ProgramResults(try tx.trainingProgram("p")).total.drop, 1)
        }
    }

    func testSetTypesRestrictionsAndWeightedSiblingChange() async throws {
        for metric in [PhoneMetric.time, .repsOnly, .weighted] {
            let store = try WorkoutStore(url: temporaryStoreURL())
            try await store.command(in: .local) { tx in
                try prepare(tx, "failure", metric: metric)
                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                let id: RecordKey = "e:w1:s1"
                switch metric {
                case .time:
                    for choice in [SetChoice.amrap, .drop] {
                        XCTAssertThrowsError(try tx.logSet(target: target, plan: id, seconds: 32, type: choice, stamp()))
                    }
                    try tx.logSet(target: target, plan: id, seconds: 32, type: .warmup, stamp("test", 130))
                case .repsOnly:
                    XCTAssertThrowsError(try tx.logSelectedSet(target, plan: id, reps: 10, type: .drop, stamp()))
                    try tx.logSet(target: target, plan: id, reps: 10, type: .amrap, stamp("test", 130))
                case .weighted:
                    let sibling = try payload(tx, .setPlans, "e:w1:s3")
                    try tx.revise(.setPlans, sibling, stamp("delete", 130)) { $0["deletedAt"] = 130 }
                    XCTAssertThrowsError(try tx.logSelectedSet(target, plan: "e:w1:s2", weight: 90, reps: 5,
                                                              type: .normal, stamp("bad", 140)))
                    XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
                    try tx.logSelectedSet(XCTUnwrap(tx.trainingSnapshot().target), plan: "e:w1:s2",
                                          weight: 90, reps: 5, stamp("test", 150))
                case .interval: XCTFail()
                }
                let log = try payload(tx, .setLogs, "test")
                XCTAssertEqual(log["type"], metric == .weighted ? "failure" : metric == .time ? "warmup" : "amrap")
                XCTAssertEqual(log.has("actualWeight"), metric == .weighted)
                XCTAssertEqual(try tx.pendingKeys(.setLogs).count, 1)
            }
        }
    }
}

extension WorkoutStoreTests {
    func testSetTypesRetagCorrectsProgressionAndUndoRestoresPriorType() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let old = try await store.command(in: .local) { tx in
            try prepare(tx, "amrap", another: true)
            for n in 1...3 {
                try tx.logSet(plan: SlotID.plan("e", week: 1, set: n), weight: 100, reps: n == 1 ? 2 : 12,
                              stamp("s\(n)", 120 + Int64(n)))
            }
            let snapshot = try tx.trainingSnapshot()
            let target = try XCTUnwrap(snapshot.target)
            XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"], 100)
            try tx.changeSetType(target, plan: "e:w1:s1", to: .warmup, stamp("edit", 180))
            XCTAssertEqual(try tx.session()?.runningRest, snapshot.session?.runningRest)
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next, snapshot.workout?.next)
            XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"].number, 102.5)
            let log = try payload(tx, .setLogs, "s1")
            XCTAssertEqual(log["date"], 121)
            XCTAssertEqual(log["actualWeight"], 100)
            XCTAssertEqual(log["type"], "warmup")
            return target
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeSetType(old, plan: "e:w1:s1", to: .drop, stamp("late", 185)))
            let session = try XCTUnwrap(tx.session())
            XCTAssertTrue(session.undoingType)
            try tx.undoLastSet(sequence: XCTUnwrap(session.undoSequence), stamp("undo", 190))
            let log = try payload(tx, .setLogs, "s1")
            XCTAssertFalse(log.has("deletedAt") || log.has("type"))
            XCTAssertEqual(try tx.session()?.runningRest, session.runningRest)
            XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"], 100)
            let stale = try XCTUnwrap(tx.trainingSnapshot().target)
            let earlier = try payload(tx, .setLogs, "s3")
            try tx.revise(.setLogs, earlier, stamp("concurrent", 195)) { $0["actualReps"] = 14 }
            XCTAssertThrowsError(try tx.changeSetType(stale, plan: "e:w1:s3", to: .drop, stamp("bad", 198)))
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.changeSetType(target, plan: "e:w1:s3", to: .normal, stamp("normal", 200))
            XCTAssertEqual(try payload(tx, .setLogs, "s3")["actualReps"], 14)
            XCTAssertFalse(try payload(tx, .setLogs, "s3").has("type"))
            try tx.undoLastSet(sequence: XCTUnwrap(tx.session()?.undoSequence), stamp("undo", 220))
            XCTAssertEqual(try payload(tx, .setLogs, "s3")["type"], "amrap")
        }
    }

    func testSetTypesPlanEditAndStalePreviousWeight() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            _ = try tx.createProgram(name: "Volume", weeks: 2, stamp("p"))
            try tx.activate("p", stamp())
            try tx.addDay(program: "p", name: "Push", stamp("d"))
            try tx.addExercise(program: "p", day: "d", input: exercise(.weighted, "", sets: 2), stamp("e", 110))
            let original = try payload(tx, .exercises, "e")
            XCTAssertThrowsError(try tx.planLastSet(program: "p", exercise: original, type: .warmup, stamp()))
            try tx.planLastSet(program: "p", exercise: original, type: .drop, stamp("update", 115))
            XCTAssertThrowsError(try tx.planLastSet(program: "p", exercise: original, type: .normal, stamp()))
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 120))
            try tx.logSet(plan: "e:w1:s1", weight: 105, reps: 12, stamp("prior", 130))
            let snapshot = try tx.trainingSnapshot()
            XCTAssertNil(snapshot.session?.rest)
            let prior = try payload(tx, .setLogs, "prior")
            try tx.revise(.setLogs, prior, stamp("changed", 140)) { $0["actualWeight"] = 75 }
            XCTAssertThrowsError(try tx.logSet(target: snapshot.target, plan: "e:w1:s2", weight: 82.5,
                                               reps: 10, stamp("stale", 150)))
            let fresh = try tx.trainingSnapshot()
            XCTAssertEqual(try fresh.workout?.previousWeight(for: XCTUnwrap(fresh.workout?.next)), 75)
            try tx.logSet(target: fresh.target, plan: "e:w1:s2", weight: 60, reps: 10, stamp("last", 160))
            XCTAssertEqual(try payload(tx, .setLogs, "last")["type"], "drop")
            XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"].number, 102.5)
        }
    }
}

extension WorkoutStoreTests {
    func testSetTypesAppendProtectsForeignSlotAndRejectsChangedReview() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try prepare(tx, "")
            for n in 1...3 {
                try tx.logSet(plan: SlotID.plan("e", week: 1, set: n), weight: 100, reps: 12,
                              stamp("s\(n)", 120 + Int64(n)))
            }
            let ex = try payload(tx, .exercises, "e")
            let old = try XCTUnwrap(tx.trainingSnapshot().target)
            let log = try payload(tx, .setLogs, "s3")
            try tx.revise(.setLogs, log, stamp("changed", 140)) { $0["actualWeight"] = 90 }
            XCTAssertThrowsError(try tx.appendDrop(old, exercise: ex, stamp("bad", 142)))
            let foreign: RecordValue = ["id": "e:w1:s4", "programId": "other", "exerciseId": "foreign",
                                        "week": 1, "setNumber": 1, "goalWeight": 45, "updatedAt": 90]
            try tx.write(.setPlans, foreign)
            let current = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.appendDrop(current, exercise: ex, stamp("fresh", 150))
            let day = try XCTUnwrap(tx.trainingSnapshot().workout)
            XCTAssertEqual(day.next?.id, "fresh")
            XCTAssertNil(try tx.session()?.rest)
            try tx.logSet(plan: "fresh", weight: 70, reps: 8, stamp("logged", 160))
            XCTAssertEqual(try payload(tx, .setLogs, "logged")["type"], "drop")
            XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s4"), foreign)
        }
    }
}

private func retagFirst(_ tx: borrowing StoreCommand) throws -> (Int64, WorkoutTarget, RecordValue) {
    try prepare(tx, "", another: true)
    try tx.logSet(plan: "e:w1:s1", weight: 100, reps: 12, stamp("A", 130))
    try tx.changeSetType(XCTUnwrap(tx.trainingSnapshot().target), plan: "e:w1:s1", to: .warmup, stamp("edit", 180))
    let review = try tx.trainingSnapshot()
    var fields = try XCTUnwrap(payload(tx, .setLogs, "A").fields)
    fields["id"] = "B"
    fields["updatedAt"] = 200
    fields["actualWeight"] = 110
    fields["actualReps"] = 10
    fields["type"] = nil
    return try (XCTUnwrap(review.session?.undoSequence), XCTUnwrap(review.target), .object(fields))
}

private func prepareSparseSets(_ tx: borrowing StoreCommand) throws -> (WorkoutTarget, StoredRecord) {
    try prepare(tx, "", another: true)
    for n in 1...3 {
        try tx.logSet(plan: SlotID.plan("e", week: 1, set: n), weight: n == 3 ? 103 : 100,
                      reps: n == 2 ? 10 : 12, stamp("s\(n)", 120 + Int64(n)))
    }
    // Web removeSet("week") archives the logged plan and reduces
    // the count. It keeps the log and does not renumber set 3.
    try tx.revise(.setPlans, payload(tx, .setPlans, "e:w1:s2"), stamp("remove", 140)) { $0["deletedAt"] = 140 }
    try tx.revise(.exercises, payload(tx, .exercises, "e"), stamp("reduce", 141)) {
        $0["weekSetCounts"] = ["1": 2]
    }
    try tx.regenerate("p", stamp("regen", 142))
    let snapshot = try tx.trainingSnapshot()
    let day = try XCTUnwrap(snapshot.workout)
    XCTAssertTrue(day.canAppendDrop(to: try payload(tx, .exercises, "e")))
    return try (XCTUnwrap(snapshot.target), XCTUnwrap(tx.record(.setLogs, id: "s2")))
}

private func checkOpenDrop(_ tx: borrowing StoreCommand, original: StoredRecord,
                           weight: Double) throws -> (slot: RecordValue, prefill: Double) {
    let snapshot = try tx.trainingSnapshot()
    let day = try XCTUnwrap(snapshot.workout)
    let slot = try XCTUnwrap(day.next)
    let ex = try payload(tx, .exercises, "e")
    XCTAssertEqual(try tx.record(.setPlans, key: slot.id), original)
    let type = snapshot.session?.openingType(ex, plan: slot, in: day)
    XCTAssertEqual(type, "drop")
    let previous = type == "drop" ? day.previousWeight(for: slot) : nil
    let suggestion = previous.map {
        SetRules.dropWeight(from: $0, increment: ex["progression"]["increment"].number ?? 0, unit: "kg")
    }
    let prefill = try XCTUnwrap(suggestion ?? Goals.effective(slot)["weight"].number)
    XCTAssertEqual(prefill, weight)
    return (slot, prefill)
}

extension WorkoutStoreTests {
    func testSetTypesTypeUndoCannotReplaceNewerPulledLogAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        let (sequence, target, incoming) = try await store.command(in: home) { tx in
            let review = try retagFirst(tx)
            try tx.setCursor(.space, revision: 5, knownKinds: RecordSet.space.kinds)
            for kind in RecordSet.space.kinds {
                for id in try tx.pendingKeys(kind) { try tx.settle(kind, key: id, pending: tx.version) }
            }
            return review
        }
        try await LoadTransport([.pull(5, [arrival(6, .setLogs, incoming)]), .pull(6, [])]).run(store)
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: home) { tx in
            XCTAssertNil(try tx.session()?.undoSequence)
            let goal = try XCTUnwrap(tx.record(.setPlans, id: "e:w2:s1"))
            XCTAssertThrowsError(try tx.changeSetType(target, plan: "e:w1:s1", to: .drop, stamp("late", 290)))
            try tx.undoLastSet(sequence: sequence, stamp("undo", 300))
            let day = try XCTUnwrap(tx.trainingSnapshot().workout)
            XCTAssertEqual(day.logs["e:w1:s1"]?.id, "B")
            XCTAssertEqual(day.workCount, 1)
            XCTAssertEqual(try payload(tx, .setLogs, "B"), incoming)
            let original = try payload(tx, .setLogs, "A")
            XCTAssertEqual(original["type"], "warmup")
            XCTAssertEqual(original["updatedAt"], 180)
            XCTAssertEqual(original["actualWeight"], 100)
            XCTAssertEqual(original["actualReps"], 12)
            XCTAssertEqual(try tx.record(.setPlans, id: "e:w2:s1"), goal)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            XCTAssertTrue(try tx.pendingKeys(.setPlans).isEmpty)
        }
    }

    func testSetTypesTypeUndoRechecksWinnerAtReadAndDirectWrite() async throws {
        // Simulate a persisted undo from before winner validation. Exercise
        // an old button tap without an intervening render as well as reload.
        for (id, time, wins, refresh) in [("B", 200, true, false), ("B", 180, true, true),
                                          ("0", 180, false, true), ("B", 179, false, false)] {
            let url = try temporaryStoreURL()
            let store = try WorkoutStore(url: url)
            let (sequence, original) = try await store.command(in: .local) { tx in
                let (sequence, _, incoming) = try retagFirst(tx)
                var fields = try XCTUnwrap(incoming.fields)
                fields["id"] = .string(id)
                fields["updatedAt"] = .integer(Int64(time))
                try tx.acceptRemote(.setLogs, data: .object(fields))
                return try (sequence, XCTUnwrap(tx.record(.setLogs, id: "A")))
            }
            let reopened = try WorkoutStore(url: url)
            try await reopened.command(in: .local) { tx in
                if refresh { XCTAssertEqual(try tx.trainingSnapshot().session?.undoingType, !wins) }
                try tx.undoLastSet(sequence: sequence, stamp("undo", 300))
                XCTAssertNil(try tx.session()?.undoSequence)
                XCTAssertEqual(try tx.trainingSnapshot().workout?.logs["e:w1:s1"]?.id, wins ? RecordKey(id) : "A")
                XCTAssertNil(try tx.record(.setLogs, id: id)?.pending)
                if wins {
                    XCTAssertEqual(try tx.record(.setLogs, id: "A"), original)
                } else {
                    XCTAssertFalse(try payload(tx, .setLogs, "A").has("type"))
                    XCTAssertEqual(try payload(tx, .setLogs, "A")["updatedAt"], 300)
                }
            }
        }
    }

    func testSetTypesAppendDropAfterRemovingLoggedMiddleSet() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let (review, history) = try await store.command(in: .local) { tx in
            try prepareSparseSets(tx)
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.appendDrop(review, exercise: payload(tx, .exercises, "e"), stamp("added", 160))
                throw Interrupted.offline
            }
            XCTFail("Expected rollback")
        } catch Interrupted.offline {}
        let retry = try WorkoutStore(url: url)
        try await retry.command(in: .local) { tx in
            let ex = try payload(tx, .exercises, "e")
            XCTAssertEqual(ex.setCount(week: 1), 2)
            XCTAssertNil(try tx.record(.setPlans, id: "e:w1:s4"))
            try tx.appendDrop(review, exercise: ex, stamp("added", 160))
            XCTAssertThrowsError(try tx.appendDrop(review, exercise: ex, stamp("duplicate", 161)))
        }
        let reopened = try WorkoutStore(url: url)
        let (original, sequence) = try await reopened.command(in: .local) { tx in
            let original = try XCTUnwrap(tx.record(.setPlans, id: "e:w1:s4"))
            let (slot, prefill) = try checkOpenDrop(tx, original: original, weight: 80)
            try tx.logSet(target: tx.trainingSnapshot().target, plan: slot.id, weight: prefill, reps: 4, stamp("drop", 170))
            XCTAssertEqual(try payload(tx, .setLogs, "drop")["type"], "drop")
            XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"].number, 102.5)
            return try (original, XCTUnwrap(tx.session()?.undoSequence))
        }
        do {
            try await reopened.command(in: .local) { tx in
                try tx.undoLastSet(sequence: sequence, stamp("failed", 175))
                throw Interrupted.offline
            }
            XCTFail("Expected rollback")
        } catch Interrupted.offline {}
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.session()?.undoSequence, sequence)
            XCTAssertNil(try tx.record(.setLogs, id: "drop")?.deletedAt)
            XCTAssertEqual(try tx.record(.setPlans, id: "e:w1:s4"), original)
            try tx.undoLastSet(sequence: sequence, stamp("undo", 180))
            XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"], 100)
        }
        let relaunch = try WorkoutStore(url: url)
        let result: RecordValue = try await relaunch.command(in: .local) { tx in
            let (slot, prefill) = try checkOpenDrop(tx, original: original, weight: 80)
            let ex = try payload(tx, .exercises, "e")
            XCTAssertEqual(ex.setCount(week: 1), 3)
            XCTAssertEqual(slot.id, "e:w1:s4")
            XCTAssertNotNil(try tx.record(.setLogs, id: "drop")?.deletedAt)
            let snapshot = try tx.trainingSnapshot()
            let previous = try XCTUnwrap(snapshot.workout?.previousWeight(for: slot))
            try tx.logSet(target: snapshot.target, plan: slot.id, weight: prefill, reps: 4, stamp("again", 190))
            XCTAssertEqual(try tx.record(.setLogs, id: "s2"), history)
            XCTAssertNotNil(try tx.record(.setPlans, id: "e:w1:s2")?.deletedAt)
            let after = try XCTUnwrap(tx.trainingSnapshot().workout)
            let live = after.plans.filter { $0["exerciseId"] == "e" }.map { $0["setNumber"] }
            XCTAssertEqual(live, [1, 3, 4])
            let log = try XCTUnwrap(after.logs[slot.id])
            XCTAssertEqual(log["type"], "drop")
            XCTAssertEqual(try tx.record(.setPlans, key: slot.id), original)
            let goal = try payload(tx, .setPlans, "e:w2:s1")["goalWeight"]
            XCTAssertEqual(goal.number, 102.5)
            XCTAssertEqual(log["actualWeight"], 80)
            return ["count": .integer(Int64(ex.setCount(week: 1))), "live": .array(live), "nextGoal": goal,
                    "number": slot["setNumber"], "previous": .numeric(previous), "weight": log["actualWeight"],
                    "type": log["type"], "archivedReps": try payload(tx, .setLogs, "s2")["actualReps"]]
        }
        if let dir = ProcessInfo.processInfo.environment["SET_TYPE_REPLAY_DIR"] {
            try result.jsonData().write(to: URL(fileURLWithPath: dir).appendingPathComponent("sparse.json"))
        }
    }
}

extension WorkoutStoreTests {
    func testSetTypesTypeUndoUsesVisibleLogsAndUTF16Ties() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try prepare(tx, "")
            let id = "\u{FFFD}"
            try tx.logSet(plan: "e:w1:s1", weight: 100, reps: 12, stamp(id, 130))
            try tx.changeSetType(XCTUnwrap(tx.trainingSnapshot().target), plan: "e:w1:s1", to: .warmup, stamp("edit", 180))
            let sequence = try XCTUnwrap(tx.session()?.undoSequence)
            var fields = try XCTUnwrap(payload(tx, .setLogs, RecordKey(id)).fields)
            // A BLOB key would sort after TEXT in SQLite, but D800 precedes FFFD.
            fields["id"] = .stringUnits(RecordKey(utf16: [0xd800]))
            try tx.acceptRemote(.setLogs, data: .object(fields))
            fields["updatedAt"] = 200
            fields["id"] = "archived"
            fields["deletedAt"] = 200
            try tx.acceptRemote(.setLogs, data: .object(fields))
            fields["deletedAt"] = nil
            fields["id"] = "foreign"
            fields["programId"] = "other"
            try tx.acceptRemote(.setLogs, data: .object(fields))
            fields["id"] = "orphan"
            fields["programId"] = "p"
            fields["exerciseId"] = "missing"
            try tx.acceptRemote(.setLogs, data: .object(fields))
            XCTAssertEqual(try tx.trainingSnapshot().session?.undoSequence, sequence)
            try tx.undoLastSet(sequence: sequence, stamp("undo", 300))
            XCTAssertEqual(try payload(tx, .setLogs, RecordKey(id))["updatedAt"], 300)
        }
    }

    func testSetTypesAppendDropRejectsDuplicateNumbersAndExhaustedSlots() async throws {
        for number in [1, Limits.sets] {
            let store = try WorkoutStore(url: temporaryStoreURL())
            try await store.command(in: .local) { tx in
                try prepare(tx, "", another: true)
                for n in 1...3 {
                    try tx.logSet(plan: SlotID.plan("e", week: 1, set: n), weight: 100, reps: 10,
                                  stamp("s\(n)", 120 + Int64(n)))
                }
                let stale = try XCTUnwrap(tx.trainingSnapshot().target)
                let ex = try payload(tx, .exercises, "e")
                try tx.revise(.setPlans, payload(tx, .setPlans, "e:w1:s3"), stamp("change", 140)) {
                    $0["setNumber"] = .integer(Int64(number))
                }
                let snapshot = try tx.trainingSnapshot()
                XCTAssertFalse(try XCTUnwrap(snapshot.workout).canAppendDrop(to: ex))
                XCTAssertThrowsError(try tx.appendDrop(stale, exercise: ex, stamp("late", 145)))
                let target = try XCTUnwrap(snapshot.target)
                XCTAssertThrowsError(try tx.appendDrop(target, exercise: ex, stamp("bad", 150)))
                XCTAssertEqual(try payload(tx, .exercises, "e"), ex)
            }
        }
    }
}

extension WorkoutStoreTests {
    func testSetTypesSparseDropSurvivesSiblingEditAndSecondAppend() async throws {
        for collision in [false, true] {
            let url = try temporaryStoreURL()
            let store = try WorkoutStore(url: url)
            let (fourth, history) = try await store.command(in: .local) { tx in
                let (review, history) = try prepareSparseSets(tx)
                if collision {
                    try tx.write(.setPlans, ["id": "e:w1:s4", "programId": "other", "exerciseId": "other",
                                             "week": 1, "setNumber": 4, "goalWeight": 50, "updatedAt": 90])
                }
                try tx.appendDrop(review, exercise: payload(tx, .exercises, "e"), stamp("fresh", 160))
                let original = try XCTUnwrap(tx.record(.setPlans, id: collision ? "fresh" : "e:w1:s4"))
                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                try tx.changeSetType(target, plan: "e:w1:s1", to: .failure, stamp("correct", 170))
                return (original, history)
            }
            let reopened = try WorkoutStore(url: url)
            let fifth = try await reopened.command(in: .local) { tx in
                let (slot, prefill) = try checkOpenDrop(tx, original: fourth, weight: 80)
                XCTAssertEqual(slot.id, collision ? "fresh" : "e:w1:s4")
                if collision { XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s4")["programId"], "other") }
                try tx.logSet(plan: slot.id, weight: prefill, reps: 4, stamp("four", 180))
                XCTAssertEqual(try payload(tx, .setLogs, "four")["type"], "drop")
                let next = try XCTUnwrap(tx.trainingSnapshot().target)
                try tx.appendDrop(next, exercise: payload(tx, .exercises, "e"), stamp("append", 190))
                let fifth = try XCTUnwrap(tx.record(.setPlans, id: "e:w1:s5"))
                try tx.logSet(plan: "e:w1:s5", weight: 62.5, reps: 3, stamp("five", 200))
                try tx.undoLastSet(sequence: XCTUnwrap(tx.session()?.undoSequence), stamp("undo", 210))
                return fifth
            }
            let retry = try WorkoutStore(url: url)
            try await retry.command(in: .local) { tx in
                let (slot, prefill) = try checkOpenDrop(tx, original: fifth, weight: 62.5)
                XCTAssertEqual(slot.id, "e:w1:s5")
                try tx.logSet(plan: slot.id, weight: prefill, reps: 3, stamp("again", 220))
                XCTAssertEqual(try payload(tx, .setLogs, "again")["type"], "drop")
                XCTAssertEqual(try tx.record(.setLogs, id: "s2"), history)
                let plans = try XCTUnwrap(tx.trainingSnapshot().workout).plans.filter { $0["exerciseId"] == "e" }
                XCTAssertEqual(plans.map { $0["setNumber"] }, [1, 3, 4, 5])
                XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"].number, 102.5)
            }
        }
    }

    func testSetTypesSparseDropDoesNotSurviveRealRemovalOrReuse() async throws {
        for swap in [false, true] {
            let store = try WorkoutStore(url: temporaryStoreURL())
            try await store.command(in: .local) { tx in
                let (review, history) = try prepareSparseSets(tx)
                try tx.appendDrop(review, exercise: payload(tx, .exercises, "e"), stamp("append", 160))
                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                let ex = try payload(tx, .exercises, "e")
                if swap {
                    try tx.quickSwap(target, exercise: "e", name: "Sub", startWeight: 25, stamp("sub", 170))
                    XCTAssertEqual(try tx.trainingSnapshot().workout?.next?["exerciseId"], "sub")
                } else {
                    try tx.revise(.exercises, ex, stamp("reduce", 170)) { $0["weekSetCounts"] = ["1": 2] }
                    try tx.regenerate("p", stamp("reduce", 170))
                }
                XCTAssertNotNil(try tx.record(.setPlans, id: "e:w1:s4")?.deletedAt)
                XCTAssertEqual(try tx.record(.setLogs, id: "s2"), history)
                if !swap {
                    try tx.revise(.exercises, payload(tx, .exercises, "e"), stamp("restore", 180)) {
                        $0["weekSetCounts"] = [:]
                    }
                    try tx.regenerate("p", stamp("restore", 180))
                    let snapshot = try tx.trainingSnapshot()
                    let day = try XCTUnwrap(snapshot.workout)
                    let new = try XCTUnwrap(day.next)
                    XCTAssertEqual(new.id, "e:w1:s4")
                    XCTAssertEqual(new["createdAt"], 180)
                    XCTAssertNil(snapshot.session?.openingType(ex, plan: new, in: day))
                    XCTAssertThrowsError(try tx.logSet(target: target, plan: new.id, weight: 80, reps: 4, stamp("stale", 190)))
                }
            }
        }
    }
}
