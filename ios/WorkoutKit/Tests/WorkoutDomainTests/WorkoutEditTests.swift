import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

final class WorkoutEditTests: XCTestCase {
    private func temporaryURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir.appending(path: "training.sqlite")
    }

    func testSwapGiveBackDiscard() async throws {
        try await replay("w3-quick-swap-give-back-discard")
    }

    func testOneOffDays() async throws {
        try await replay("one-off-days")
    }

    private func replay(_ name: String) async throws {
        let fixture = try Fixture.load(name)
        let url = try temporaryURL()
        let initial = fixture.initial["space"]
        let ids = Counter(offset: fixture.ids["setup"].elements?.count ?? 0)
        let writer = try WorkoutStore(url: url)
        try await writer.command(in: .local) { tx in
            for kind in RecordKind.allCases {
                for row in initial[kind.rawValue].elements ?? [] { try tx.insert(kind, row) }
            }
        }
        try await compareRows(writer, fixture.initial)
        for action in fixture.actions {
            let store = try WorkoutStore(url: url)
            let before = ids.drawn.count
            let stamp = try TrainingWrite(at: action.ms("at"), ids: ids)
            let args = action["args"], result = action["result"]
            let op = try action.requiredString("op")
            do {
                try await store.command(in: .local) { tx in
                    let snapshot = try tx.trainingSnapshot()
                    let input = args["input"]
                    let exercise = args["exerciseId"].key ?? ""
                    switch op {
                    case "workout.startWorkout":
                        try tx.startWorkout(program: XCTUnwrap(args["programId"].key), day: XCTUnwrap(args["dayId"].key),
                                            week: args.requiredInt("week"), stamp)
                    case "repo.logSet":
                        let plan = try XCTUnwrap(args["planId"].key)
                        let weight = try XCTUnwrap(args["actual"]["weight"].number)
                        let reps = try args["actual"].requiredInt("reps")
                        if snapshot.workout?.next?.id == plan {
                            try tx.logSet(plan: plan, weight: weight, reps: reps, stamp)
                        } else if let target = snapshot.target {
                            try tx.logSelectedSet(target, plan: plan, weight: weight, reps: reps, stamp)
                        } else {
                            try tx.logOutsideWorkout(program: XCTUnwrap(snapshot.program?.program.id), plan: plan,
                                                     weight: weight, reps: reps, stamp)
                        }
                    case "swap.quickSwap":
                        XCTAssertEqual(snapshot.session?.week, args["week"].int)
                        let id = try tx.quickSwap(XCTUnwrap(snapshot.target), exercise: exercise,
                                                  name: args.requiredString("name"), startWeight: args["startWeight"].number, stamp)
                        XCTAssertEqual(id, result.key)
                    case "swap.unswap":
                        let id = try tx.unswap(XCTUnwrap(snapshot.target), replacement: XCTUnwrap(args["replacementId"].key), stamp)
                        XCTAssertEqual(id, result.key)
                    case "swap.swap":
                        let id = try tx.swap(XCTUnwrap(snapshot.target), exercise: exercise,
                                             name: args.requiredString("name"), startWeight: args["startWeight"].number, stamp)
                        XCTAssertEqual(id, result.key)
                    case "workout.finishWorkout": try tx.finishWorkout(stamp)
                    case "workout.discardWorkout": try tx.discardWorkout(XCTUnwrap(snapshot.target), stamp)
                    case "repo.addExercise":
                        XCTAssertEqual(snapshot.session?.dayId, args["dayId"].text)
                        let id = try tx.addWorkoutExercise(XCTUnwrap(snapshot.target), input: input, stamp)
                        XCTAssertEqual(id, result.key)
                    case "repo.setSupersetWithNext":
                        try tx.linkOneOff(XCTUnwrap(snapshot.target), exercise: exercise, link: args["link"] == true, stamp)
                    case "notes.setExerciseNote":
                        try tx.setWorkoutNote(XCTUnwrap(snapshot.target), exercise: exercise, text: args.requiredString("text"), stamp)
                    case "oneOff.startOneOff":
                        let id = try tx.startOneOff(name: input.requiredString("name"), from: input["from"].key, stamp)
                        XCTAssertEqual(id, result.key)
                    case "oneOff.pastOneOffs": XCTAssertEqual(JSON.array(snapshot.pastOneOffs), result)
                    case "views.dayView": try checkDay(tx.trainingProgram(XCTUnwrap(args["programId"].key)), args, result)
                    case "views.logsOf":
                        let logs = try tx.trainingProgram(XCTUnwrap(args["programId"].key)).progress.logs
                        let ordered = logs.sorted { ($0["setPlanId"].key ?? "") < ($1["setPlanId"].key ?? "") }
                        XCTAssertEqual(JSON.array(ordered.map { log in
                            var fields = log.selecting(["id", "done", "week", "setPlanId"])
                            fields["weight"] = log.fields?["actualWeight"]
                            fields["reps"] = log.fields?["actualReps"]
                            return .object(fields)
                        }), result)
                    case "views.calendar":
                        let programs = try tx.db.rows("SELECT id FROM records WHERE kind = 'programs'", []) {
                            RecordKey(try XCTUnwrap($0.text(0)))
                        }
                        var rows = [WorkoutDomain.RecordKind: [JSON]]()
                        for id in programs {
                            for kind in [RecordKind.programs, .days, .exercises, .workouts, .setLogs] {
                                rows[kind, default: []] += try tx.liveRows(kind, program: id)
                            }
                        }
                        let calendar = try fixture.localDates().trainingByDay(
                            programs: rows[.programs] ?? [], days: rows[.days] ?? [], exercises: rows[.exercises] ?? [],
                            workouts: rows[.workouts] ?? [], logs: rows[.setLogs] ?? [])
                        XCTAssertEqual(JSON.array(calendar.map { .array([.string($0.0), .array($0.1)]) }), result)
                    default: XCTFail(op)
                    }
                }
                XCTAssertFalse(action.has("error"), op)
            } catch StoreError.invalidRecord where action.has("error") {
                XCTAssertTrue(op == "swap.unswap" || op == "swap.swap")
            }
            XCTAssertEqual(JSON.strings(Array(ids.drawn.dropFirst(before))), action["ids"], op)
        }
        try await compareRows(WorkoutStore(url: url), fixture.expected)
    }
}
