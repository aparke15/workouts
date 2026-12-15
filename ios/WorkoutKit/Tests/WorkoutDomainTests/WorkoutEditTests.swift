import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

extension StoreCommand {
    // Two web fixtures start a day that includes a timed plank. Check
    // that the phone refuses it, then seed the already-running session
    // to exercise web swap, discard and timekeeping parity unchanged.
    func startFixtureWorkout(program: RecordKey, day: RecordKey, week: Int, _ stamp: TrainingWrite) throws {
        let training = try trainingProgram(program).day(day, week: week)
        if training.exercises.contains(where: { $0["metric"] == "time" && $0["name"] == "plank" }) {
            XCTAssertThrowsError(try startWorkout(program: program, day: day, week: week, stamp)) {
                XCTAssertTrue($0 is WorkoutInputError)
            }
            XCTAssertNil(try session())
            let running = try WorkoutSession(programId: program.requireString(), dayId: day.requireString(),
                                             week: week, startedAt: stamp.at, revision: version)
            try setActiveSession(JSONEncoder().encode(running))
        } else {
            try startWorkout(program: program, day: day, week: week, stamp)
        }
    }
}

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
                        try tx.startFixtureWorkout(program: XCTUnwrap(args["programId"].key), day: XCTUnwrap(args["dayId"].key),
                                                   week: args.requiredInt("week"), stamp)
                    case "repo.logSet":
                        let plan = try XCTUnwrap(args["planId"].key)
                        let weight = try XCTUnwrap(args["actual"]["weight"].number)
                        let reps = try args["actual"].requiredInt("reps")
                        if let day = snapshot.workout, !day.supportsPhoneLogging, var session = snapshot.session {
                            let row = try XCTUnwrap(day.plans.first { $0.id == plan })
                            XCTAssertNil(day.logs[plan])
                            XCTAssertThrowsError(try tx.logSelectedSet(XCTUnwrap(snapshot.target), plan: plan,
                                                                       weight: weight, reps: reps, stamp)) {
                                XCTAssertTrue($0 is WorkoutInputError)
                            }
                            try tx.recordSet(row, day: day, session: &session, actual: .weighted(weight, reps), stamp)
                        } else if snapshot.workout?.next?.id == plan {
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
                    case "workout.finishWorkout":
                        try tx.finishWorkout(stamp, target: XCTUnwrap(snapshot.target), skippingOpen: true)
                    case "workout.discardWorkout": try tx.discardWorkout(XCTUnwrap(snapshot.target), stamp)
                    case "repo.addExercise":
                        XCTAssertEqual(snapshot.session?.dayId, args["dayId"].text)
                        let id = try tx.addWorkoutExercise(XCTUnwrap(snapshot.target), input: input, stamp)
                        XCTAssertEqual(id, result.key)
                    case "repo.setSupersetWithNext":
                        let next = try XCTUnwrap(snapshot.workout?.exercises.dropFirst().first)
                        try tx.linkOneOff(XCTUnwrap(snapshot.target), exercise: exercise, next: next.id,
                                          link: args["link"] == true, stamp)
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

extension WorkoutEditTests {
    private enum Failure: Error { case afterWrite }

    func testLastOpenSetsChainRollbackRetryCancellationAndStaleActions() async throws {
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        let ids = Counter(offset: 0)
        @Sendable func write(_ at: Int64) -> TrainingWrite { TrainingWrite(at: at, ids: ids) }
        let (id, day, ex, other) = try await store.command(in: .local) { tx in
            let id = try tx.createProgram(name: "Test", weeks: 3, write(1))
            try tx.activate(id, write(1))
            let day = try tx.addDay(program: id, name: "Rows", write(1))
            let otherDay = try tx.addDay(program: id, name: "Other", write(1))
            let input: JSON = [
                "name": "Row", "metric": "weight_reps", "defaultSets": 3, "restSeconds": 60,
                "repRange": "8-12", "startWeight": 20,
                "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
            ]
            let ex = try tx.addExercise(program: id, day: day, input: input, write(1))
            let other = try tx.addExercise(program: id, day: otherDay, input: input, write(1))
            // Complete the other day so only the sets being swapped keep this week open.
            for n in 1...3 {
                try tx.logOutsideWorkout(program: id, plan: SlotID.plan(other, week: 1, set: n),
                                         weight: 20, reps: 10, write(2))
            }
            try tx.logOutsideWorkout(program: id, plan: SlotID.plan(ex, week: 1, set: 1),
                                     weight: 20, reps: 10, write(3))
            try tx.insert(.exerciseNotes, write(3).newRow([
                "programId": .stringUnits(id), "exerciseId": .stringUnits(ex), "text": "Earlier", "week": 1,
            ], id: SlotID.exerciseNote(ex, week: 1)))
            try tx.startWorkout(program: id, day: day, week: 1, write(4))
            return (id, day, ex, other)
        }
        let original = try await store.command(in: .local) { tx in
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.setWorkoutNote(target, exercise: ex, text: "Edited", write(5))
            return try tx.trainingSnapshot()
        }
        let target = try XCTUnwrap(original.target)
        let slot = SlotID.plan(ex, week: 1, set: 2)
        let key = try slot.requireString()
        try await store.command(in: .local) { tx in
            let prior = try XCTUnwrap(tx.record(.setPlans, id: key)?.pending)
            try tx.settle(.setPlans, id: key, pending: prior, refused: "test")
            XCTAssertThrowsError(try tx.quickSwap(target, exercise: other, name: "Other day", startWeight: 30, write(6)))
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.quickSwap(target, exercise: ex, name: "Cable", startWeight: 30, write(7))
                throw Failure.afterWrite
            }
            XCTFail("Expected rollback")
        } catch Failure.afterWrite {}
        let reopened = try WorkoutStore(url: url)
        let replacement = try await reopened.command(in: .local) { tx in
            let restored = try tx.trainingSnapshot()
            XCTAssertEqual(restored.program?.allPlans, original.program?.allPlans)
            XCTAssertEqual(restored.target, target)
            XCTAssertEqual(try tx.record(.setPlans, id: key)?.refused, "test")
            return try tx.quickSwap(target, exercise: ex, name: "Cable", startWeight: 30, write(8))
        }
        let renamed = try await reopened.command(in: .local) { tx in
            let current = try tx.trainingSnapshot()
            let fresh = try XCTUnwrap(current.target)
            XCTAssertEqual(current.workout?.plans.count, 3)
            XCTAssertEqual(current.workout?.next?["exerciseId"].key, replacement)
            XCTAssertThrowsError(try tx.discardWorkout(target, write(9)))
            XCTAssertThrowsError(try tx.quickSwap(target, exercise: ex, name: "Stale", startWeight: 30, write(9)))
            let removed = try XCTUnwrap(tx.record(.setPlans, id: key))
            XCTAssertEqual(removed.deletedAt, 8)
            XCTAssertNotNil(removed.pending)
            XCTAssertNil(removed.refused)
            let again = try tx.quickSwap(fresh, exercise: replacement, name: "Machine", startWeight: 40, write(10))
            XCTAssertEqual(again, replacement)
            return try tx.trainingSnapshot()
        }
        let logged = try await reopened.command(in: .local) { tx in
            let plan = try XCTUnwrap(renamed.workout?.next)
            XCTAssertEqual(plan["goalWeight"], 40)
            try tx.logSet(target: XCTUnwrap(renamed.target), plan: plan.id, weight: 40, reps: 12, write(11))
            return try tx.trainingSnapshot()
        }
        let last = try await reopened.command(in: .local) { tx in
            let fresh = try XCTUnwrap(logged.target)
            XCTAssertThrowsError(try tx.unswap(fresh, replacement: replacement, write(12)))
            let last = try tx.quickSwap(fresh, exercise: replacement, name: "Band", startWeight: 10, write(12))
            let next = try tx.trainingSnapshot()
            XCTAssertEqual(next.workout?.exercises.last?["swapOf"].key, ex)
            XCTAssertEqual(next.workout?.next?["exerciseId"].key, last)
            XCTAssertEqual(next.session?.rest, logged.session?.rest)
            XCTAssertNil(next.session?.undoSequence)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
            XCTAssertEqual(next.program?.recommendations.first?["rec"]["weight"], 20)
            return next
        }
        let confirmed = try XCTUnwrap(last.target)
        let task = Task {
            try await reopened.command(in: .local) { tx in
                try tx.discardWorkout(confirmed, write(13))
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            try await task.value
            XCTFail("Expected cancellation before commit")
        } catch is CancellationError {}
        let retry = try WorkoutStore(url: url)
        try await retry.command(in: .local) { tx in
            let current = try tx.trainingSnapshot()
            XCTAssertEqual(current.session, last.session)
            XCTAssertEqual(current.program?.allPlans, last.program?.allPlans)
            XCTAssertEqual(current.workout?.logs, last.workout?.logs)
            XCTAssertEqual(current.workout?.exercises, last.workout?.exercises)
            try tx.discardWorkout(confirmed, write(14))
        }
        let final = try WorkoutStore(url: url)
        try await final.command(in: .local) { tx in
            let full = try tx.trainingProgram(id)
            let restored = full.day(day, week: 1)
            XCTAssertNil(try tx.session())
            XCTAssertEqual(restored.logs.count, 1)
            XCTAssertEqual(restored.plans.count, 3)
            XCTAssertEqual(restored.next?.id, slot)
            XCTAssertEqual(restored.exercises.map(\.id), [ex])
            XCTAssertEqual(full.progress.logs.count, 4)
            let expected = try XCTUnwrap(original.program?.recommendations)
            XCTAssertEqual(full.recommendations.map { $0["exercise"].id }, expected.map { $0["exercise"].id })
            XCTAssertEqual(full.recommendations.map { $0["rec"] }, expected.map { $0["rec"] })
            XCTAssertEqual(try tx.liveRows(.exerciseNotes, program: id).first?["text"], "Edited")
            XCTAssertEqual(try tx.record(.setPlans, id: key)?.pending, tx.version - 1)
            XCTAssertNil(try tx.record(.setPlans, id: key)?.deletedAt)
            XCTAssertTrue(try tx.liveRows(.workouts, program: id).isEmpty)
            try tx.startWorkout(program: id, day: day, week: 1, write(4))
            XCTAssertThrowsError(try tx.discardWorkout(confirmed, write(15)))
            XCTAssertThrowsError(try tx.logSet(target: target, plan: slot, weight: 40, reps: 8, write(15)))
        }
        let otherSpace = try await final.switchShownSpace(owner: .account("synthetic"), id: "other")
        try await final.command(in: otherSpace) { tx in
            XCTAssertNil(try tx.trainingSnapshot().target)
            XCTAssertThrowsError(try tx.discardWorkout(confirmed, write(16))) {
                guard case StoreError.wrongSpace = $0 else { return XCTFail("Wrong error") }
            }
        }
        let returned = try await final.switchShownSpace(owner: .anonymous, id: ShownSpace.local.id)
        do {
            try await final.command(in: .local) { try $0.discardWorkout(confirmed, write(17)) }
            XCTFail("Stale visit")
        } catch StoreError.wrongSpace {}
        try await final.command(in: returned) { tx in
            XCTAssertNotNil(try tx.session())
            XCTAssertThrowsError(try tx.discardWorkout(confirmed, write(18)))
        }
    }
}

extension WorkoutEditTests {
    func testUndoReplacementLogBeforeGivingBack() async throws {
        let url = try temporaryURL()
        let store = try WorkoutStore(url: url)
        let stamp = TrainingWrite(at: 1_000, ids: Counter(offset: 0))
        let (planned, target) = try await store.command(in: .local) { tx in
            let program = try tx.createProgram(name: "Strength", weeks: 2, stamp)
            try tx.activate(program, stamp)
            let day = try tx.addDay(program: program, name: "Upper", stamp)
            let planned = try tx.addExercise(program: program, day: day, input: [
                "name": "Row", "metric": "weight_reps", "defaultSets": 3, "restSeconds": 60,
                "repRange": "8-12", "startWeight": 20,
                "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
            ], stamp)
            try tx.startWorkout(program: program, day: day, week: 1, stamp)
            try tx.logSet(plan: SlotID.plan(planned, week: 1, set: 1), weight: 20, reps: 11, stamp)
            return try (planned, XCTUnwrap(tx.trainingSnapshot().target))
        }
        let replacement = try await store.command(in: .local) { tx in
            try tx.quickSwap(target, exercise: planned, name: "Cable", startWeight: 30, stamp)
        }
        let logged = try await store.command(in: .local) { tx in
            try tx.logSet(plan: SlotID.plan(replacement, week: 1, set: 1), weight: 30, reps: 12, stamp)
            return try tx.trainingSnapshot()
        }
        let reopened = try WorkoutStore(url: url)
        let fresh = try await reopened.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.unswap(XCTUnwrap(logged.target), replacement: replacement, stamp))
            try tx.undoLastSet(sequence: XCTUnwrap(logged.session?.undoSequence), stamp)
            return try XCTUnwrap(tx.trainingSnapshot().target)
        }
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.unswap(fresh, replacement: replacement, stamp), planned)
            let snapshot = try tx.trainingSnapshot()
            XCTAssertEqual(snapshot.workout?.next?.id, SlotID.plan(planned, week: 1, set: 2))
            XCTAssertEqual(snapshot.workout?.plans.count, 3)
            XCTAssertEqual(snapshot.workout?.logs.count, 1)
            XCTAssertEqual(snapshot.program?.progress.currentWeek, 1)
            XCTAssertNil(snapshot.session?.undoSequence)
            XCTAssertNil(snapshot.session?.rest)
        }
    }
}
