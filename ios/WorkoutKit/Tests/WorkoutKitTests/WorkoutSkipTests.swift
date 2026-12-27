import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct SkipIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

private func writeAt(_ at: Int64) -> TrainingWrite { TrainingWrite(at: at, ids: SkipIDs()) }

private func seedSkip(_ tx: borrowing StoreCommand) throws -> ProgramLineup {
    _ = try tx.createProgram(name: "Strength", weeks: 2, stamp("p"))
    try tx.activate("p", stamp())
    for key in ["a", "b"] {
        let day = try tx.addDay(program: "p", name: key, stamp(key))
        try tx.addExercise(program: "p", day: day, input: [
            "name": "Press", "metric": "weight_reps", "defaultSets": 3, "repRange": "8-12",
            "startWeight": 60, "restSeconds": 0,
            "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
        ], stamp(key + "x"))
    }
    return try tx.programLineup()
}

private let skipA = WorkoutSkipAction.skip(program: "p", day: "a", week: 1)
private let unskipA = WorkoutSkipAction.unskip(program: "p", day: "a", week: 1)
private let skipB = WorkoutSkipAction.skip(program: "p", day: "b", week: 1)

private func observeSkip(_ tx: borrowing StoreCommand) throws -> RecordValue {
    let full = try tx.trainingProgram("p")
    let progress = full.progress
    let logs = progress.logs.sorted { $0["setPlanId"].key! < $1["setPlanId"].key! }
    let days = progress.days.map { day -> RecordValue in
        switch progress.skipState(day: day.id, week: 1) {
        case .unavailable: "unavailable"
        case .open(let started): started ? "partial" : "open"
        case .done: "done"
        case .skipped(let eligible): eligible ? "skipped" : "locked"
        }
    }
    return [
        "week": .integer(Int64(progress.currentWeek)),
        "next": progress.nextDay(week: progress.currentWeek)?["id"] ?? .null,
        "days": .array(days), "running": .bool(try tx.session() != nil),
        "workouts": .integer(Int64(try tx.liveRows(.workouts, program: "p").count)),
        "logs": .array(logs.map { .array([$0["setPlanId"], $0["done"], $0["actualWeight"], $0["actualReps"], $0["date"]]) }),
        "goals": .array(progress.plans.map { .array([$0["id"], $0["goalWeight"], $0["goalReps"]]) }),
    ]
}

extension WorkoutStoreTests {
    func testWorkoutSkipWebReplayWeekAdvanceUndoReopenAndPartial() async throws {
        let url = try temporaryStoreURL()
        var store = try WorkoutStore(url: url)
        _ = try await store.command(in: .local) { try seedSkip($0) }
        let input = try await store.exportPhoneBackup(in: .local, at: 150)
        var results = [RecordValue]()
        func observe(_ db: WorkoutStore) async throws {
            results.append(try await db.command(in: .local) { try observeSkip($0) })
        }
        func change(_ db: WorkoutStore, _ action: WorkoutSkipAction, _ at: Int64) async throws -> TrainingSnapshot {
            let result = try await db.command(in: .local) { tx in
                try tx.changeWorkoutSkip(action, reviewing: tx.programLineup(), writeAt(at))
            }
            try await observe(db)
            return result
        }
        try await observe(store)
        let skipped = try await change(store, skipA, 200)
        XCTAssertEqual(skipped.program?.progress.nextDay(week: 1)?.id, "b")
        XCTAssertEqual(skipped.program?.progress.skipState(day: "a", week: 1), .skipped(canReopen: true))
        let undone = try await change(store, .undo(XCTUnwrap(skipped.workoutSkip)), 300)
        XCTAssertEqual(undone.program?.progress.logs, [])
        _ = try await change(store, skipA, 400)
        let advanced = try await change(store, skipB, 500)
        XCTAssertEqual(advanced.program?.progress.currentWeek, 2)
        store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 2)
            XCTAssertTrue(try tx.workoutHistory(LocalDates(calendar: .current)).days.isEmpty)
            XCTAssertThrowsError(try tx.changeWorkoutSkip(.undo(XCTUnwrap(advanced.workoutSkip)), reviewing: tx.programLineup(), writeAt(550)))
        }
        let opened = try await change(store, unskipA, 600)
        XCTAssertEqual(opened.program?.progress.currentWeek, 1)
        XCTAssertEqual(opened.program?.progress.logs.count, 3)
        _ = try await change(store, .undo(XCTUnwrap(opened.workoutSkip)), 700)
        try await store.command(in: .local) { tx in
            try tx.startSkippedWorkout(program: "p", day: "a", week: 1, reviewing: tx.programLineup(), writeAt(800))
        }
        store = try WorkoutStore(url: url)
        try await observe(store)
        try await store.command(in: .local) { tx in
            let view = try tx.trainingSnapshot()
            XCTAssertEqual(view.workout?.next?.id, "ax:w1:s1")
            XCTAssertEqual(view.session?.week, 1)
            try tx.discardWorkout(XCTUnwrap(view.target), writeAt(900))
        }
        try await observe(store)
        let peer = try await store.command(in: .local) { tx in
            try tx.logOutsideWorkout(program: "p", plan: "ax:w1:s1", weight: 65, reps: 12, stamp("peer", 1000))
            try tx.settle(.setLogs, id: "peer", pending: tx.version)
            return try XCTUnwrap(tx.record(.setLogs, id: "peer"))
        }
        try await observe(store)
        let partial = try await change(store, skipA, 1100)
        XCTAssertEqual(partial.workoutSkip?.partial, true)
        XCTAssertEqual(partial.program?.progress.skipState(day: "a", week: 1), .done)
        XCTAssertEqual(partial.program?.progress.currentWeek, 2)
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeWorkoutSkip(unskipA, reviewing: tx.programLineup(), writeAt(1150)))
            XCTAssertEqual(try tx.record(.setLogs, id: "peer"), peer)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind='setLogs' AND pending=? AND deleted_at IS NULL",
                                            [.integer(tx.snapshotRevision)]), 2)
        }
        let restored = try await change(store, .undo(XCTUnwrap(partial.workoutSkip)), 1200)
        XCTAssertEqual(restored.program?.progress.skipState(day: "a", week: 1), .open(started: true))
        _ = try await change(store, skipA, 1300)
        let final = try WorkoutStore(url: url)
        try await final.command(in: .local) { tx in
            XCTAssertEqual(try tx.record(.setLogs, id: "peer"), peer)
            XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 2)
            XCTAssertTrue(try tx.liveRows(.workouts, program: "p").isEmpty)
        }
        if let dir = ProcessInfo.processInfo.environment["SKIP_REPLAY_DIR"] {
            let folder = URL(fileURLWithPath: dir)
            try input.write(to: folder.appendingPathComponent("input.json"))
            try RecordValue.array(results).jsonData().write(to: folder.appendingPathComponent("results.json"))
        }
    }
}

extension WorkoutStoreTests {
    func testWorkoutSkipStartRevealsCompletedPeerResultsAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let review = try await store.command(in: .local) { tx in
            _ = try seedSkip(tx)
            for n in 1...3 {
                let plan = RecordValue.string("ax:w1:s\(n)")
                try tx.insert(.setLogs, stamp("actual-\(n)", 140).newRow([
                    "programId": "p", "exerciseId": "ax", "setPlanId": plan, "week": 1,
                    "date": 140, "done": true, "actualWeight": 65, "actualReps": 12,
                ]))
                try tx.insert(.setLogs, stamp("skip-\(n)", 150).newRow([
                    "programId": "p", "exerciseId": "ax", "setPlanId": plan, "week": 1,
                    "date": 150, "done": false,
                ]))
            }
            XCTAssertEqual(try tx.trainingProgram("p").progress.skipState(day: "a", week: 1),
                           .skipped(canReopen: true))
            return try tx.programLineup()
        }
        try await store.command(in: .local) { tx in
            try tx.startSkippedWorkout(program: "p", day: "a", week: 1, reviewing: review, writeAt(200))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let view = try tx.trainingSnapshot()
            XCTAssertEqual(view.session?.dayId, "a")
            let day = try tx.trainingProgram("p").day("a", week: 1)
            XCTAssertNil(day.next)
            XCTAssertEqual(day.logs.count, 3)
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 3)
            for log in day.logs.values {
                XCTAssertEqual(log["actualWeight"], 65)
                XCTAssertEqual(log["actualReps"], 12)
                XCTAssertEqual(log["updatedAt"], 140)
            }
            try tx.discardWorkout(XCTUnwrap(view.target), writeAt(250))
            XCTAssertNil(try tx.session())
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 3)
            XCTAssertThrowsError(try tx.startWorkout(program: "p", day: "a", week: 1, writeAt(300)))
        }
    }

    func testWorkoutSkipDuplicatePhonesFrozenGoalAndUndoUnskip() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let review = try await store.command(in: .local) { try seedSkip($0) }
        let first = try await store.command(in: .local) { try $0.changeWorkoutSkip(skipA, reviewing: review, writeAt(200)) }
        let changed = try await store.command(in: .local) { tx in
            let row = try XCTUnwrap(first.program?.progress.logs.first)
            var copy = try XCTUnwrap(row.fields)
            copy["id"] = "other"
            copy["updatedAt"] = .fraction(255.75)
            copy["extra"] = "preserve"
            try tx.insert(.setLogs, .object(copy))
            let exercise = try payload(tx, .exercises, "ax")
            try tx.revise(.exercises, exercise, writeAt(210)) { $0["repRange"] = "5" }
            try tx.regenerate("p", writeAt(210))
            XCTAssertEqual(try payload(tx, .setPlans, "ax:w1:s1")["goalReps"], 12)
            return try tx.programLineup()
        }
        let unskipped = try await store.command(in: .local) { tx in
            let view = try tx.changeWorkoutSkip(unskipA, reviewing: changed, writeAt(220))
            XCTAssertTrue(try tx.liveRows(.setLogs, program: "p").isEmpty)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind='setLogs' AND pending=? AND deleted_at=220",
                                            [.integer(tx.version)]), 4)
            XCTAssertEqual(try payload(tx, .setLogs, "other")["updatedAt"], 256)
            XCTAssertEqual(try payload(tx, .setPlans, "ax:w1:s1")["goalReps"], 5)
            return try XCTUnwrap(view.workoutSkip)
        }
        try await store.command(in: .local) { tx in
            _ = try tx.changeWorkoutSkip(.undo(unskipped), reviewing: tx.programLineup(), writeAt(230))
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 4)
            XCTAssertEqual(try payload(tx, .setLogs, "other")["updatedAt"], 257)
            XCTAssertEqual(try payload(tx, .setLogs, "other")["extra"], "preserve")
            XCTAssertEqual(try payload(tx, .setPlans, "ax:w1:s1")["goalReps"], 12)
            XCTAssertEqual(try tx.record(.setPlans, id: "ax:w1:s1")?.pending, tx.version)
        }
    }

    func testWorkoutSkipStaleReviewLaterLogsAndActiveWorkout() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let other = try WorkoutStore(url: url)
        let review = try await store.command(in: .local) { try seedSkip($0) }
        try await store.command(in: .local) { tx in
            for bad in [WorkoutSkipAction.skip(program: "p", day: "a", week: 2),
                        .skip(program: "p", day: "missing", week: 1), .skip(program: "q", day: "a", week: 1), unskipA] {
                XCTAssertThrowsError(try tx.changeWorkoutSkip(bad, reviewing: review, writeAt(120)))
            }
        }
        try await other.command(in: .local) { tx in
            try tx.logOutsideWorkout(program: "p", plan: "bx:w1:s1", weight: 65, reps: 12, stamp("peer", 150))
        }
        let skipped = try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeWorkoutSkip(skipB, reviewing: review, writeAt(160))) {
                XCTAssertEqual($0 as? ProgramScheduleError, .stale)
            }
            return try tx.changeWorkoutSkip(skipA, reviewing: tx.programLineup(), writeAt(200))
        }
        let after = try XCTUnwrap(skipped.lineup)
        let receipt = try XCTUnwrap(skipped.workoutSkip)
        try await other.command(in: .local) { tx in
            try tx.startWorkout(program: "p", day: "b", week: 1, writeAt(250))
        }
        try await store.command(in: .local) { tx in
            for action in [skipB, unskipA, .undo(receipt)] {
                XCTAssertThrowsError(try tx.changeWorkoutSkip(action, reviewing: after, writeAt(300))) {
                    XCTAssertEqual($0 as? ProgramScheduleError, .activeWorkout)
                }
            }
            XCTAssertThrowsError(try tx.startSkippedWorkout(program: "p", day: "a", week: 1, reviewing: after, writeAt(300)))
            XCTAssertEqual(try tx.session()?.dayId, "b")
            try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), writeAt(330))
            try tx.logOutsideWorkout(program: "p", plan: "ax:w2:s1", weight: 70, reps: 10, stamp("later", 350))
        }
        try await store.command(in: .local) { tx in
            let latest = try tx.programLineup()
            XCTAssertThrowsError(try tx.changeWorkoutSkip(.undo(receipt), reviewing: latest, writeAt(400)))
            XCTAssertThrowsError(try tx.changeWorkoutSkip(unskipA, reviewing: after, writeAt(400)))
            XCTAssertThrowsError(try tx.changeWorkoutSkip(unskipA, reviewing: latest, writeAt(400)))
            XCTAssertThrowsError(try tx.startSkippedWorkout(program: "p", day: "a", week: 1, reviewing: latest, writeAt(400)))
            XCTAssertEqual(try tx.trainingProgram("p").progress.skipState(day: "a", week: 1), .skipped(canReopen: false))
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 5)
        }
    }

    func testWorkoutSkipRollbackRetryPendingAndStartFailure() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let review = try await store.command(in: .local) { try seedSkip($0) }
        do {
            // Duplicate ID fails on the second insert, after the first skip.
            _ = try await store.command(in: .local) { try $0.changeWorkoutSkip(skipA, reviewing: review, stamp("same", 200)) }
            XCTFail("Expected duplicate ID")
        } catch StoreError.invalidRecord {}
        let view = try await store.command(in: .local) { tx in
            XCTAssertNil(try tx.record(.setLogs, id: "same"))
            XCTAssertEqual(tx.snapshotRevision, 1)
            let view = try tx.changeWorkoutSkip(skipA, reviewing: review, writeAt(250))
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind='setLogs' AND pending=2"), 3)
            return view
        }
        let receipt = try XCTUnwrap(view.workoutSkip)
        let after = try XCTUnwrap(view.lineup)
        do {
            try await store.command(in: .local) { tx in
                _ = try tx.changeWorkoutSkip(.undo(receipt), reviewing: after, writeAt(300))
                throw CancellationError()
            }
            XCTFail("Cancellation must roll back")
        } catch is CancellationError {}
        try await store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER abort_start BEFORE INSERT ON active_session
                BEGIN SELECT RAISE(ABORT, 'session write failed'); END
                """)
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.startSkippedWorkout(program: "p", day: "a", week: 1, reviewing: after, writeAt(400))
            }
            XCTFail("Expected failed session write")
        } catch StoreError.sqlite {}
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertNil(try tx.session())
            XCTAssertEqual(tx.snapshotRevision, 2)
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 3)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind='setLogs' AND pending=2"), 3)
        }
        try await store.withWriter { try $0.execute("DROP TRIGGER abort_start") }
        try await store.command(in: .local) { tx in
            try tx.startSkippedWorkout(program: "p", day: "a", week: 1, reviewing: after, writeAt(450))
            XCTAssertEqual(try tx.session()?.dayId, "a")
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind='setLogs' AND pending=3 AND deleted_at=450"), 3)
        }
    }

    func testWorkoutSkipScopeTimerAndStaleGeneration() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let review = try await store.command(in: .local) { try seedSkip($0) }
        let account = try await store.switchShownSpace(owner: home.owner, id: home.id)
        try await store.command(in: account) { tx in
            _ = try seedSkip(tx)
            XCTAssertThrowsError(try tx.changeWorkoutSkip(skipA, reviewing: review, writeAt(150))) {
                XCTAssertEqual($0 as? StoreError, .wrongSpace)
            }
        }
        // An account's space skips from its own review.
        try await store.command(in: account) { tx in
            _ = try tx.changeWorkoutSkip(skipA, reviewing: tx.programLineup(), writeAt(160))
            XCTAssertFalse(try tx.liveRows(.setLogs, program: "p").isEmpty)
        }
        let back = try await store.switchShownSpace(owner: .anonymous, id: ShownSpace.local.id)
        try await store.command(in: back) { tx in
            XCTAssertThrowsError(try tx.changeWorkoutSkip(skipA, reviewing: review, writeAt(200))) {
                XCTAssertEqual($0 as? StoreError, .wrongSpace)
            }
            _ = try tx.changeTimer(.start(TimerDraft(.emom), fromEditor: false), reviewing: tx.timerLibrary(), stamp("timer", 300))
        }
        try await store.command(in: back) { tx in
            XCTAssertThrowsError(try tx.changeWorkoutSkip(skipA, reviewing: tx.programLineup(), writeAt(400)))
            XCTAssertTrue(try tx.liveRows(.setLogs, program: "p").isEmpty)
        }
    }
}

extension WorkoutStoreTests {
    func testWorkoutSkipArchivedActualAndExistingSkipSurvivePartialUndo() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let before = try await store.command(in: .local) { tx in
            _ = try seedSkip(tx)
            try tx.insert(.setLogs, stamp("archived", 140).newRow([
                "programId": "p", "exerciseId": "ax", "setPlanId": "removed", "week": 1,
                "date": 140, "done": true, "actualWeight": 65, "actualReps": 12,
            ]))
            try tx.insert(.setLogs, stamp("previous", 150).newRow([
                "programId": "p", "exerciseId": "ax", "setPlanId": "ax:w1:s1", "week": 1,
                "date": 150, "done": false,
            ]))
            try tx.settle(.setLogs, id: "previous", pending: tx.version, refused: "existing")
            return try ["archived", "previous"].map { try XCTUnwrap(tx.record(.setLogs, id: $0)) }
        }
        let receipt = try await store.command(in: .local) { tx in
            let view = try tx.changeWorkoutSkip(skipA, reviewing: tx.programLineup(), writeAt(200))
            XCTAssertEqual(view.program?.progress.skipState(day: "a", week: 1), .done)
            XCTAssertEqual(view.workoutSkip?.partial, true)
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 4)
            return try XCTUnwrap(view.workoutSkip)
        }
        try await store.command(in: .local) { tx in
            let result = try tx.changeWorkoutSkip(.undo(receipt), reviewing: tx.programLineup(), writeAt(250))
            XCTAssertEqual(result.program?.progress.skipState(day: "a", week: 1), .open(started: true))
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 2)
            XCTAssertEqual(try ["archived", "previous"].map { try XCTUnwrap(tx.record(.setLogs, id: $0)) }, before)
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeWorkoutSkip(.undo(receipt), reviewing: tx.programLineup(), writeAt(300)))
        }
    }
}
