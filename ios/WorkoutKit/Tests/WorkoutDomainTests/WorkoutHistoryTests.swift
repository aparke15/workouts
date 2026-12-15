import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

final class WorkoutHistoryTests: XCTestCase {
    private let midnight = "w4-finish-early-twice-midnight-edit-delete"

    private func seed(_ fixture: Fixture) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "history.sqlite")
        let writer = try WorkoutStore(url: url)
        try await writer.command(in: .local) { tx in
            for kind in RecordKind.allCases {
                for row in fixture.initial["space"][kind.rawValue].elements ?? [] { try tx.insert(kind, row) }
            }
        }
        try await compareRows(writer, fixture.initial)
        return url
    }

    func testFinishTwiceMidnightEditDelete() async throws {
        try await replay(Fixture.load(midnight))
    }

    func testSpringGapAndFallFold() async throws {
        try await replay(Fixture.load("w4-clocks-dst-and-midnight"))
    }

    private func replay(_ fixture: Fixture) async throws {
        let url = try await seed(fixture)
        let dates = try fixture.localDates()
        let ids = Counter(offset: try XCTUnwrap(fixture.ids["setup"].elements).count)
        var checks = Replay(dates: dates, backup: BackupRules(kindOrder: try Fixture.manifest().kindOrder),
                            training: TrainingInputs(initial: fixture.initial), rows: fixture.initial)
        var refs = References()
        var deleted: FinishedWorkout?
        for action in fixture.actions {
            let op = try action.requiredString("op")
            let step = try action.requiredInt("step")
            let args = try refs.resolve(action["args"])
            let stamp = try TrainingWrite(at: action.ms("at"), ids: ids)
            let before = ids.drawn.count
            let store = try WorkoutStore(url: url)
            let old = deleted
            let expected = action["result"]
            let actual: JSON
            do {
                if action["type"] == "check" {
                    actual = try checks.run(op, args, at: stamp.at, ids: ids)
                } else {
                    let (value, removed) = try await store.command(in: .local) { tx -> (JSON, FinishedWorkout?) in
                        switch op {
                        case "workout.startWorkout":
                            try tx.startFixtureWorkout(program: XCTUnwrap(args["programId"].key),
                                                       day: XCTUnwrap(args["dayId"].key), week: args.requiredInt("week"), stamp)
                        case "repo.logSet":
                            try tx.logSet(plan: XCTUnwrap(args["planId"].key), weight: XCTUnwrap(args["actual"]["weight"].number),
                                          reps: args["actual"].requiredInt("reps"), stamp)
                        case "workout.finishWorkout":
                            let target = try tx.trainingSnapshot().target
                            return (try tx.finishWorkout(stamp, target: target, skippingOpen: true) ?? .null, nil)
                        case "workout.updateWorkoutTimes", "workout.deleteWorkout":
                            let id = try XCTUnwrap(args["id"].key)
                            let target = try XCTUnwrap(tx.workoutHistory(dates).workouts[id] ?? old)
                            XCTAssertEqual(target.id, id)
                            if op == "workout.deleteWorkout" {
                                try tx.deleteWorkout(target, stamp)
                                return (.null, target)
                            }
                            return (try tx.updateWorkoutTimes(target, change: args["change"], stamp), nil)
                        case "views.calendar":
                            let days = try tx.workoutHistory(dates).days
                            return (.array(days.map { .array([.string($0.0), .array($0.1)]) }), nil)
                        case "views.dayView":
                            try checkDay(tx.trainingProgram(XCTUnwrap(args["programId"].key)), args, expected)
                            return (.null, nil)
                        case "views.logsOf":
                            let logs = try tx.liveRows(.setLogs, program: XCTUnwrap(args["programId"].key))
                            let ordered = logs.sorted { ($0["setPlanId"].key ?? "") < ($1["setPlanId"].key ?? "") }
                            return (.array(ordered.map { log in
                                var fields = log.selecting(["id", "week", "done", "setPlanId"])
                                fields["weight"] = log.fields?["actualWeight"]
                                fields["reps"] = log.fields?["actualReps"]
                                return .object(fields)
                            }), nil)
                        default: throw FixtureFailure(op)
                        }
                        return (.null, nil)
                    }
                    actual = value
                    if let removed { deleted = removed }
                }
                XCTAssertFalse(action.has("error"), op)
            } catch let error as HistoryError {
                let message: String
                switch error {
                case .gone: message = "that workout is gone"
                case .invalidTimes(let problem): message = problem
                case .changed: throw error
                }
                XCTAssertEqual(action["error"], ["name": "Error", "message": .string(message)])
                actual = .null
            }
            XCTAssertEqual(JSON.strings(Array(ids.drawn.dropFirst(before))), action["ids"], op)
            if expected.has("dirty") {
                // Dexie attaches dirty to the return value. SQLite keeps it
                // outside the payload. Independently check all three values.
                var fields = try XCTUnwrap(expected.fields)
                let dirty = fields.removeValue(forKey: "dirty")
                XCTAssertEqual(actual, .object(fields), op)
                let reopened = try WorkoutStore(url: url)
                try await reopened.command(in: .local) { tx in
                    let record = try XCTUnwrap(tx.record(.workouts, id: actual.id.requireString()))
                    XCTAssertEqual(try JSON(json: Data(record.payload.utf8)), actual)
                    XCTAssertEqual(record.pending == nil ? JSON.integer(0) : 1, dirty)
                    XCTAssertNil(record.refused)
                    XCTAssertNil(try tx.session())
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
                }
            } else if op != "views.dayView" {
                XCTAssertEqual(actual, expected, "\(step) \(op)")
            }
            refs.results[step] = actual
        }
        try await compareRows(WorkoutStore(url: url), fixture.expected)
    }
}

extension WorkoutHistoryTests {
    private enum Interrupted: Error { case beforeCommit }

    func testDraftPreservesSecondsAndUsesLocalMinutesWhenMoved() throws {
        let dates = try Fixture.load(midnight).localDates()
        let start = 1_793_508_600_123.5, end = 1_793_514_045_678.75
        let original = WorkoutTimes(startedAt: start, endedAt: end, activeMs: 1_200_012)
        var form = WorkoutTimeDraft(original, dates: dates)
        XCTAssertEqual(form.start, "2026-11-01T00:50")
        XCTAssertEqual(form.end, "2026-11-01T01:20")
        XCTAssertFalse(form.changed)
        XCTAssertEqual(form.times, original)
        form.minutes = "15,5"
        XCTAssertEqual(form.times, original.retimed(active: 930_000))
        form.minutes = ""
        XCTAssertNotNil(form.times.problem(at: end))
        form.minutes = nil
        form.start = "2026-11-01T00:45"
        XCTAssertEqual(form.times.endedAt, 1_793_510_400_000) // first 01:20
        XCTAssertEqual(form.times.activeMs, 35 * 60_000)
        form.start = "2026-03-08T01:30"
        form.end = "2026-03-08T02:30"
        XCTAssertEqual(form.times.activeMs, 3_600_000)
        form.end = "2026-03-07T23:59"
        XCTAssertEqual(form.times.problem(at: end), "it has to end after it starts")
    }

    private func loggedWorkout() async throws -> (URL, LocalDates, TrainingSnapshot) {
        let fixture = try Fixture.load(midnight)
        let url = try await seed(fixture)
        let args = fixture.actions[0]["args"]
        let stamp = TrainingWrite(at: 1_000_000, ids: Counter(offset: 30))
        let store = try WorkoutStore(url: url)
        let snapshot = try await store.command(in: .local) { tx in
            try tx.startWorkout(program: XCTUnwrap(args["programId"].key), day: XCTUnwrap(args["dayId"].key), week: 1, stamp)
            let plan = try XCTUnwrap(tx.trainingSnapshot().workout?.next)
            try tx.logSet(plan: plan.id, weight: 25, reps: 10, stamp)
            return try tx.trainingSnapshot()
        }
        return (url, try fixture.localDates(), snapshot)
    }

    func testPausedFinishCancellationRetryAndStaleActions() async throws {
        let (url, dates, initial) = try await loggedWorkout()
        let stamp = TrainingWrite(at: 1_030_000, ids: Counter(offset: 40))
        let store = try WorkoutStore(url: url)
        let paused = try await store.command(in: .local) { tx in
            try tx.pauseWorkout(stamp)
            return try tx.trainingSnapshot()
        }
        let target = try XCTUnwrap(paused.target)
        let finish = TrainingWrite(at: 1_500_000, ids: Counter(offset: 50))
        let cancelled = Task {
            try await WorkoutStore(url: url).command(in: .local) { tx in
                try tx.finishWorkout(finish, target: target, skippingOpen: true)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            try await cancelled.value
            XCTFail("Cancellation should roll back")
        } catch is CancellationError {}
        try await WorkoutStore(url: url).command(in: .local) { tx in
            XCTAssertEqual(try tx.session(), paused.session)
            XCTAssertNotNil(paused.session?.rest)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 1)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind = 'setLogs'"), 1)
            XCTAssertTrue(try tx.workoutHistory(dates).workouts.isEmpty)
            XCTAssertThrowsError(try tx.finishWorkout(finish, target: initial.target, skippingOpen: true))
            let workout = try XCTUnwrap(tx.finishWorkout(finish, target: target, skippingOpen: true))
            XCTAssertEqual(workout["endedAt"], 1_030_000)
            XCTAssertEqual(workout["activeMs"], 30_000)
            XCTAssertEqual(workout["createdAt"], 1_500_000)
        }
        let program = try XCTUnwrap(initial.program?.program.id)
        let other = try XCTUnwrap(initial.program?.progress.days.last?.id)
        try await WorkoutStore(url: url).command(in: .local) { tx in
            XCTAssertNil(try tx.finishWorkout(finish, target: target, skippingOpen: true))
            let logs = try tx.liveRows(.setLogs, program: program)
            XCTAssertEqual(logs.count, 6)
            XCTAssertEqual(Set(logs.map { $0["setPlanId"] }).count, 6)
            XCTAssertEqual(logs.filter { $0["done"] == false }.count, 5)
            XCTAssertEqual(try tx.workoutHistory(dates).workouts.count, 1)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
            try tx.startFixtureWorkout(program: program, day: other, week: 1, finish)
        }
        try await WorkoutStore(url: url).command(in: .local) { tx in
            XCTAssertThrowsError(try tx.finishWorkout(finish, target: target, skippingOpen: true))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.logs.count, 0)
        }
    }

    func testRewoundEarlyFinishWithRestExpiryDuringCorrection() async throws {
        let (url, dates, initial) = try await loggedWorkout()
        let stamp = TrainingWrite(at: 900_000, ids: Counter(offset: 50))
        let proposal: DurationCorrection
        do {
            try await WorkoutStore(url: url).command(in: .local) { tx in
                try tx.finishWorkout(stamp, target: initial.target, skippingOpen: true)
            }
            return XCTFail("Expected a correction")
        } catch let correction as DurationCorrection { proposal = correction }
        XCTAssertTrue(proposal.needsNewStart)
        try await WorkoutStore(url: url).command(in: .local) { tx in
            XCTAssertEqual(try tx.session(), initial.session)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind = 'setLogs'"), 1)
            try tx.expireRest(XCTUnwrap(initial.session?.rest))
        }
        let save = TrainingWrite(at: 1_100_000, ids: Counter(offset: 60))
        try await WorkoutStore(url: url).command(in: .local) { tx in
            try tx.finishWorkout(save, correcting: proposal, activeMs: 120_000)
        }
        try await WorkoutStore(url: url).command(in: .local) { tx in
            let row = try XCTUnwrap(tx.workoutHistory(dates).workouts.values.first?.row)
            XCTAssertEqual(row["startedAt"], 780_000)
            XCTAssertEqual(row["endedAt"], 900_000)
            XCTAssertEqual(row["activeMs"], 120_000)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind = 'setLogs'"), 6)
            XCTAssertNil(try tx.session())
        }
    }

    func testEditDeleteRollbackRetrySameClockAndIsolation() async throws {
        let (url, dates, initial) = try await loggedWorkout()
        let stamp = TrainingWrite(at: 1_500_000, ids: Counter(offset: 40))
        let store = try WorkoutStore(url: url)
        let target = try await store.command(in: .local) { tx in
            try tx.finishWorkout(stamp, target: initial.target, skippingOpen: true)
            let target = try XCTUnwrap(tx.workoutHistory(dates).workouts.values.first)
            let id = try target.id.requireString()
            try tx.settle(.workouts, id: id, pending: XCTUnwrap(tx.record(.workouts, id: id)?.pending), refused: "test")
            return target
        }
        let id = try target.id.requireString()
        let program = try XCTUnwrap(initial.program?.program.id)
        let change: JSON = ["activeMs": 120_000]
        do {
            try await WorkoutStore(url: url).command(in: .local) { tx in
                try tx.updateWorkoutTimes(target, change: change, stamp)
                throw Interrupted.beforeCommit
            }
            XCTFail("Expected rollback")
        } catch Interrupted.beforeCommit {}
        let edited = try await WorkoutStore(url: url).command(in: .local) { tx in
            XCTAssertEqual(try tx.record(.workouts, id: id)?.refused, "test")
            XCTAssertNil(try tx.record(.workouts, id: id)?.pending)
            try tx.updateWorkoutTimes(target, change: change, stamp)
            return try XCTUnwrap(tx.workoutHistory(dates).workouts[target.id])
        }
        XCTAssertEqual(edited.row["updatedAt"], target.row["updatedAt"])
        let prior = try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.deleteWorkout(target, stamp)) { XCTAssertEqual($0 as? HistoryError, .changed) }
            XCTAssertThrowsError(try tx.updateWorkoutTimes(target, change: ["activeMs": 0], stamp))
            let row = try XCTUnwrap(tx.record(.workouts, id: id))
            XCTAssertNotNil(row.pending)
            XCTAssertNil(row.refused)
            return row
        }
        let task = Task {
            try await WorkoutStore(url: url).command(in: .local) { tx in
                try tx.deleteWorkout(edited, stamp)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let logs = try await WorkoutStore(url: url).command(in: .local) { tx in
            XCTAssertEqual(try tx.record(.workouts, id: id), prior)
            return try tx.liveRows(.setLogs, program: program)
        }
        for other in [ShownSpace(owner: .anonymous, id: "other"), ShownSpace(owner: .account("test"), id: "local")] {
            let shown = try await store.switchShownSpace(owner: other.owner, id: other.id)
            try await store.command(in: shown) { tx in
                XCTAssertTrue(try tx.workoutHistory(dates).days.isEmpty)
                XCTAssertThrowsError(try tx.deleteWorkout(edited, stamp)) { XCTAssertEqual($0 as? StoreError, .wrongSpace) }
                XCTAssertThrowsError(try tx.updateWorkoutTimes(edited, change: change, stamp))
            }
        }
        let home = try await store.switchShownSpace(owner: .anonymous, id: "local")
        try await store.command(in: home) { tx in
            XCTAssertThrowsError(try tx.deleteWorkout(edited, stamp))
            let fresh = try XCTUnwrap(tx.workoutHistory(dates).workouts[target.id])
            try tx.deleteWorkout(fresh, stamp)
        }
        try await WorkoutStore(url: url).command(in: home) { tx in
            let deleted = try XCTUnwrap(tx.record(.workouts, id: id))
            XCTAssertEqual(deleted.deletedAt, .integer(stamp.at))
            XCTAssertNotNil(deleted.pending)
            XCTAssertNotEqual(deleted.pending, prior.pending)
            XCTAssertEqual(try tx.liveRows(.setLogs, program: program), logs)
            XCTAssertEqual(try tx.workoutHistory(dates).days.first?.1.first?["sets"], 1)
        }
    }
}
