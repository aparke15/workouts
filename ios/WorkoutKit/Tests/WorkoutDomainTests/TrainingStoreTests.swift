import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

final class TrainingStoreTests: XCTestCase {
    private func temporaryURL() -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir.appending(path: "training.sqlite")
    }

    private enum Failure: Error { case afterWrite }

    func testSupersetRoundUndoFailureAndRetry() async throws {
        let fixture = try Fixture.load("w1-superset-round-undo-retry")
        let url = temporaryURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var store = try WorkoutStore(url: url)
        let program = fixture.actions[0]["result"].idKey
        let ids = Counter(offset: 0)
        for step in fixture.actions {
            let stamp = try TrainingWrite(at: step.ms("at"), ids: ids)
            let draws = ids.drawn.count
            let op = try step.requiredString("op")
            let args = step["args"]
            let result = step["result"]
            let before = try await store.command(in: .local) { try $0.trainingSnapshot() }
            do {
                try await store.command(in: .local) { tx in
                    switch op {
                    case "repo.createProgram":
                        let input = args["input"]
                        let id = try tx.createProgram(name: input.requiredString("name"), weeks: input.requiredInt("weeks"), stamp)
                        XCTAssertEqual(id, result.idKey)
                    case "repo.addDay":
                        let id = try tx.addDay(program: program, name: args.requiredString("name"), stamp)
                        XCTAssertEqual(id, result.idKey)
                    case "repo.addExercise":
                        let id = try tx.addExercise(program: program, day: args["dayId"].idKey, input: args["input"], stamp)
                        XCTAssertEqual(id, result.idKey)
                    case "repo.setSupersetWithNext":
                        try tx.linkToNext(program: program, exercise: args["exerciseId"].idKey, link: args["link"] == true, stamp)
                    case "repo.setActiveProgram": try tx.activate(program, stamp)
                    case "repo.setGoalOverride":
                        try tx.setGoal(program: program, plan: args["planId"].idKey, weight: args["values"]["weight"].number,
                                       reps: args["values"]["reps"].int, future: args["scope"] == "future", stamp)
                    case "workout.startWorkout":
                        try tx.startWorkout(program: program, day: args["dayId"].idKey, week: args.requiredInt("week"), stamp)
                    case "views.dayView":
                        try checkDay(tx.trainingProgram(program), args, result)
                    case "views.afterSet":
                        let day = try XCTUnwrap(before.workout)
                        let next = try XCTUnwrap(day.next)
                        XCTAssertEqual(next["id"], args["planId"])
                        XCTAssertEqual(day.afterSet(next), result)
                    case "repo.logSet", "undo.undoable", "fixture.failAfter":
                        try log(tx, op == "repo.logSet" ? args : args["args"], stamp)
                        if op == "fixture.failAfter" { throw Failure.afterWrite }
                    case "undo.undo":
                        let seq = try XCTUnwrap(before.session?.undoSequence)
                        try tx.undoLastSet(sequence: seq, stamp)
                        try tx.undoLastSet(sequence: seq, stamp)
                    case "workout.finishWorkout": try tx.finishWorkout(stamp)
                    case "views.programView":
                        let progress = try tx.trainingProgram(program).progress
                        XCTAssertEqual(progress.currentWeek, result["currentWeek"].int)
                        XCTAssertEqual(progress.days.map(\.id), result["days"].elements?.map(\.id))
                    default: XCTFail(op)
                    }
                }
                XCTAssertNotEqual(op, "fixture.failAfter")
            } catch Failure.afterWrite {
                XCTAssertEqual(op, "fixture.failAfter")
                store = try WorkoutStore(url: url)
                try await store.command(in: .local) { tx in
                    let after = try tx.trainingSnapshot()
                    XCTAssertEqual(after.session, before.session)
                    XCTAssertEqual(after.workout?.logs, before.workout?.logs)
                    XCTAssertEqual(after.program?.allPlans, before.program?.allPlans)
                    XCTAssertNil(try tx.record(.setLogs, id: XCTUnwrap(ids.drawn.last)))
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 1)
                }
            }
            XCTAssertEqual(JSON.strings(Array(ids.drawn.dropFirst(draws))), step["ids"])
            if let checkpoint = fixture.checkpoints.first(where: { $0.afterStep == step["step"].int }) {
                store = try WorkoutStore(url: url)
                try await compareRows(store, checkpoint.rows)
            }
        }
        try await compareRows(WorkoutStore(url: url), fixture.expected)
    }

    func testRecommendationAndNextGoalsFromStoredSets() async throws {
        let fixture = try Fixture.load("recommendations-next-goals")
        let url = temporaryURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let store = try WorkoutStore(url: url)
        let initial = fixture.initial["space"]
        let id = try XCTUnwrap(initial["programs"].elements?.first?.id)
        try await store.command(in: .local) { tx in
            for kind in RecordKind.allCases {
                for row in initial[kind.rawValue].elements ?? [] { try tx.insert(kind, row) }
            }
        }
        let ids = Counter(offset: fixture.ids["setup"].elements?.count ?? 0)
        let extra = Counter(offset: 1000)
        for step in fixture.actions {
            let args = step["args"]
            let stamp = try TrainingWrite(at: step.ms("at"), ids: ids)
            let op = step["op"]
            if op == "repo.recommendationsFor" {
                let actual = try await store.command(in: .local) { try $0.trainingProgram(id).recommendations }
                let expected = try XCTUnwrap(step["result"].elements)
                XCTAssertEqual(actual.map { $0["exercise"].id }, expected.map { $0["exercise"].id })
                XCTAssertEqual(actual.map { $0["rec"] }, expected.map { $0["rec"] })
                return
            }
            if op == "repo.endProgram" { continue }
            try await store.command(in: .local) { tx in
                let full = try tx.trainingProgram(id)
                if op == "views.dayView" {
                    try checkDay(full, args, step["result"])
                    try tx.finishWorkout(TrainingWrite(at: stamp.at, ids: extra))
                } else {
                    let plan = try XCTUnwrap(full.progress.plans.first { $0["id"] == args["planId"] })
                    if try tx.session() == nil {
                        let ex = try XCTUnwrap(full.progress.exercises.first { $0["id"] == plan["exerciseId"] })
                        try tx.startWorkout(program: id, day: ex["dayId"].idKey, week: plan.requiredInt("week"), stamp)
                    }
                    try log(tx, args, stamp)
                }
            }
        }
        XCTFail("Missing recommendations")
    }
}

private extension JSON {
    var idKey: RecordKey { key ?? "" }
}

private func log(_ tx: borrowing StoreCommand, _ args: JSON, _ stamp: TrainingWrite) throws {
    try tx.logSet(plan: args["planId"].idKey, weight: XCTUnwrap(args["actual"]["weight"].number),
                  reps: args["actual"].requiredInt("reps"), stamp)
}

private func checkDay(_ full: TrainingProgram, _ args: JSON, _ result: JSON) throws {
    let day = try full.day(args["dayId"].idKey, week: args.requiredInt("week"))
    XCTAssertEqual(full.progress.currentWeek, result["currentWeek"].int)
    let expected = try XCTUnwrap(result["exercises"].elements)
    XCTAssertEqual(day.exercises.map(\.id), expected.map(\.id))
    for exercise in expected {
        XCTAssertEqual(day.labels[exercise.id], exercise["superset"].text)
        let plans = day.plans.filter { $0["exerciseId"].key == exercise.id }
        let sets = try XCTUnwrap(exercise["sets"].elements)
        XCTAssertEqual(plans.map { $0["id"] }, sets.map { $0["planId"] })
        for (plan, set) in zip(plans, sets) {
            let log = day.logs[plan.id]
            XCTAssertEqual(Goals.effective(plan), set["goal"])
            XCTAssertEqual(JSON.bool(Goals.overridden(plan)), set["overridden"])
            XCTAssertEqual(log?["id"].key, set["log"]["id"].key)
            XCTAssertEqual(Goals.status(metric: "weight_reps", goal: Goals.effective(plan), log: log), set["status"].text)
        }
    }
}

private func compareRows(_ store: WorkoutStore, _ expected: JSON) async throws {
    try await store.command(in: .local) { tx in
        var count = 0
        var pending = [String]()
        for kind in RecordKind.allCases {
            for row in expected["space"][kind.rawValue].elements ?? [] {
                let id = try row.id.requireString()
                let record = try XCTUnwrap(tx.record(kind, id: id))
                XCTAssertEqual(try JSON(json: Data(record.payload.utf8)), row, "\(kind):\(id)")
                if record.dirty { pending.append("\(kind.rawValue):\(id)") }
                count += 1
            }
        }
        XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), Int64(count))
        XCTAssertEqual(JSON.strings(pending.sorted()), expected["pending"])
        if let session = try tx.session() {
            var fields = try XCTUnwrap(JSON(json: JSONEncoder().encode(session)).fields)
            let sequence = try XCTUnwrap(fields.removeValue(forKey: "undoSequence"))
            // Native-only recovery state at the first-round checkpoint.
            XCTAssertEqual(fields.removeValue(forKey: "rest"), [
                "sequence": sequence, "deadline": 1_780_315_305_000,
                "label": "dumbbell bench press + cable fly",
            ])
            XCTAssertEqual(JSON.object(fields), expected["local"]["settings"].elements?.first?["json"])
        } else {
            XCTAssertEqual(expected["local"]["settings"], .array([]))
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
        }
    }
}
