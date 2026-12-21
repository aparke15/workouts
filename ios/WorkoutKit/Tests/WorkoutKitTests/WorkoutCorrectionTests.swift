import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

// Synthetic offline data only. Literal values match ios/scripts/workout-corrections.test.ts,
// which replays the same steps through the web repository.

private struct CorrectionIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}

private func at(_ time: Int64) -> TrainingWrite { TrainingWrite(at: time, ids: CorrectionIDs()) }

/// Program "p", three weeks, day "a" with Press ("ax"): 3 sets of 8-12 from 60 kg.
private func seedCorrection(_ tx: borrowing StoreCommand, weeks: Int = 3) throws {
    _ = try tx.createProgram(name: "Strength", weeks: weeks, stamp("p"))
    try tx.activate("p", stamp())
    let day = try tx.addDay(program: "p", name: "Push", stamp("a"))
    try tx.addExercise(program: "p", day: day, input: [
        "name": "Press", "metric": "weight_reps", "defaultSets": 3, "repRange": "8-12",
        "startWeight": 60, "restSeconds": 0,
        "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
    ], stamp("ax"))
}

private func press(_ tx: borrowing StoreCommand) throws -> RecordValue {
    try XCTUnwrap(tx.trainingProgram("p").progress.exercises.first { $0.id == "ax" })
}

private func plans(_ tx: borrowing StoreCommand, week: Int, exercise: RecordKey = "ax") throws -> [RecordValue] {
    try tx.trainingProgram("p").progress.plans.filter { $0["exerciseId"].key == exercise && $0["week"].int == week }
}

/// Goals without versions: an undo restores content with fresh `updatedAt`.
private func goals(_ tx: borrowing StoreCommand) throws -> [RecordValue] {
    try tx.trainingProgram("p").progress.plans.map { .array([$0["id"], $0["goalWeight"], $0["goalReps"]]) }
}

/// A second phone's log for the same slot with another ID, landed as a sync would.
private func peer(_ tx: borrowing StoreCommand, like log: RecordValue, id: String, at time: Int64,
                  weight: Double) throws {
    var fields = try XCTUnwrap(log.fields)
    fields["id"] = .string(id)
    fields["actualWeight"] = .numeric(weight)
    fields["done"] = true
    fields["deletedAt"] = nil
    fields["createdAt"] = .integer(time)
    fields["updatedAt"] = .integer(time)
    fields["date"] = .integer(time)
    _ = try tx.put(.setLogs, payload: String(decoding: RecordValue.object(fields).jsonData(), as: UTF8.self))
}

private func winners(_ tx: borrowing StoreCommand) throws -> [RecordKey] {
    RepsHistory.completedLogs(try tx.liveRows(.setLogs, program: "p"), programs: ["p"]).map(\.id)
}

extension WorkoutStoreTests {
    func testCorrectionUndoDiscardRestoresNotesAndLoggedSetsAcrossRetryAndReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let (receipt, previous, logID) = try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            try tx.logSet(plan: "ax:w1:s1", weight: 60, reps: 11, at(210))
            try tx.setWorkoutNote(XCTUnwrap(tx.trainingSnapshot().target), exercise: "ax", text: "Smooth", at(220))
            let view = try tx.trainingSnapshot()
            let previous = try goals(tx)
            let receipt = try XCTUnwrap(tx.correct(.discardWorkout(XCTUnwrap(view.target)), at(230)))
            XCTAssertEqual(receipt.kind, .workoutDiscarded)
            XCTAssertNil(try tx.session())
            XCTAssertTrue(try tx.liveRows(.setLogs, program: "p").isEmpty)
            XCTAssertTrue(try tx.liveRows(.exerciseNotes, program: "p").isEmpty)
            return (receipt, previous, try XCTUnwrap(view.workout?.logs["ax:w1:s1"]?.id))
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.correct(.undo(receipt), at(240))
                throw CocoaError(.fileWriteOutOfSpace)
            }
            XCTFail("Expected the injected failure")
        } catch is CocoaError {}
        try await store.command(in: .local) { tx in
            XCTAssertNil(try tx.session())
            XCTAssertTrue(try tx.liveRows(.setLogs, program: "p").isEmpty)
            try tx.correct(.undo(receipt), at(245))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let view = try tx.trainingSnapshot()
            XCTAssertEqual(view.session?.startedAt, 200)
            XCTAssertNil(view.session?.undoSequence)
            XCTAssertEqual(view.workout?.logs["ax:w1:s1"]?.id, logID)
            XCTAssertEqual(view.workout?.logs["ax:w1:s1"]?["actualReps"], 11)
            XCTAssertEqual(view.workout?.next?.id, "ax:w1:s2")
            XCTAssertEqual(try tx.liveRows(.exerciseNotes, program: "p").first?["text"], "Smooth")
            XCTAssertEqual(try goals(tx), previous)
        }
    }

    func testCorrectionUndoEmptyDiscardAndRefuseAChangedProgram() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            let empty = try XCTUnwrap(tx.correct(.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target)), at(210)))
            try tx.correct(.undo(empty), at(220))
            XCTAssertEqual(try tx.session()?.startedAt, 200)
            try tx.logSet(plan: "ax:w1:s1", weight: 60, reps: 10, at(230))
            let log = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)
            let discard = try XCTUnwrap(tx.correct(.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target)), at(240)))
            try peer(tx, like: log, id: "peer", at: 250, weight: 75)
            let current = try tx.programImage("p")
            XCTAssertThrowsError(try tx.correct(.undo(discard), at(260))) {
                XCTAssertEqual($0 as? CorrectionError, .changed)
            }
            XCTAssertNil(try tx.session())
            XCTAssertEqual(try tx.programImage("p"), current)
            XCTAssertEqual(try winners(tx), ["peer"])
        }
    }

    func testCorrectionUndoesTodaySwapWithoutMovingTheCompletedSet() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            try tx.logSet(plan: "ax:w1:s1", weight: 60, reps: 10, at(210))
            let view = try tx.trainingSnapshot()
            let original = try goals(tx)
            let action = CorrectionAction.swapToday(try XCTUnwrap(view.target), exercise: "ax",
                                                    name: "Dip", startWeight: 10)
            let swap = try XCTUnwrap(tx.correct(action, at(220)))
            XCTAssertEqual(swap.kind, .swappedToday)
            let replacement = try XCTUnwrap(tx.trainingSnapshot().workout?.next?["exerciseId"].key)
            XCTAssertNotEqual(replacement, "ax")
            XCTAssertEqual(try plans(tx, week: 1, exercise: replacement).count, 2)
            try tx.correct(.undo(swap), at(225))
            let restored = try tx.trainingSnapshot()
            XCTAssertEqual(restored.session?.nextExerciseId, view.session?.nextExerciseId)
            XCTAssertEqual(restored.workout?.next?.id, "ax:w1:s2")
            XCTAssertEqual(restored.workout?.logs, view.workout?.logs)
            XCTAssertEqual(try goals(tx), original)
            XCTAssertTrue(try plans(tx, week: 1, exercise: replacement).isEmpty)
        }
    }

    func testCorrectionUndoEarlyFinishAfterFixingAnOverlongClock() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            try tx.logSet(plan: "ax:w1:s1", weight: 60, reps: 10, at(210))
            let late: Int64 = 8 * 86_400_000
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            do {
                try tx.correct(.finishEarly(target), at(late))
                XCTFail("An overlong workout needs a corrected duration")
            } catch let request as DurationCorrection {
                XCTAssertTrue(request.finishingEarly)
                let finish = CorrectionAction.finishAfterTimeCorrection(request, activeMs: 60_000)
                let receipt = try XCTUnwrap(tx.correct(finish, at(late + 10)))
                XCTAssertEqual(receipt.kind, .finishedEarly)
                XCTAssertNil(try tx.session())
                XCTAssertEqual(try tx.liveRows(.workouts, program: "p").first?["activeMs"], 60_000)
                try tx.correct(.undo(receipt), at(late + 20))
                XCTAssertEqual(try tx.session()?.startedAt, 200)
                XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "ax:w1:s2")
                XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 1)
                XCTAssertTrue(try tx.liveRows(.workouts, program: "p").isEmpty)
            }
        }
    }

    func testCorrectionRejectsAnUnchangedLogIfTheReviewedUnitOrPlanChanged() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let plan: RecordKey = "ax:w1:s1"
        let target = try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            try tx.logSet(plan: plan, weight: 60, reps: 10, at(210))
            return try XCTUnwrap(tx.trainingSnapshot().target)
        }
        let reviewedAgain = try await store.command(in: .local) { tx in
            let old = try press(tx)
            var progression = try XCTUnwrap(old["progression"].fields)
            progression["unit"] = "lb"
            try tx.revise(.exercises, old, at(220)) { $0["progression"] = .object(progression) }
            return try XCTUnwrap(tx.trainingSnapshot().target)
        }
        try await store.command(in: .local) { tx in
            let same = try tx.programImage("p")
            let edit = CorrectionAction.editWorkoutSet(target, plan: plan, .weighted(weight: 65, reps: 8), type: nil)
            XCTAssertThrowsError(try tx.correct(edit, at(225)))
            XCTAssertEqual(try tx.programImage("p"), same)
            let row = try XCTUnwrap(plans(tx, week: 1).first { $0.id == plan })
            try tx.revise(.setPlans, row, at(230)) { $0["goalReps"] = 11 }
            let updated = try tx.programImage("p")
            XCTAssertThrowsError(try tx.correct(.clearWorkoutSet(reviewedAgain, plan: plan), at(240)))
            XCTAssertEqual(try tx.programImage("p"), updated)
            let latest = try XCTUnwrap(tx.trainingSnapshot().target)
            _ = try tx.correct(.editWorkoutSet(latest, plan: plan, .weighted(weight: 130, reps: 10), type: nil), at(245))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.logs[plan]?["actualWeight"], 130)
        }
    }

    func testCorrectionEditsAndClearsAWorkoutSetThenUndoes() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let target = try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            try tx.logSet(plan: "ax:w1:s1", weight: 60, reps: 10, at(210))
            return try XCTUnwrap(tx.trainingSnapshot().target)
        }
        let original = try await store.command(in: .local) { tx in
            try XCTUnwrap(tx.trainingSnapshot().workout?.logs["ax:w1:s1"])
        }
        let receipt = try await store.command(in: .local) { tx in
            try tx.correct(.editWorkoutSet(target, plan: "ax:w1:s1", .weighted(weight: 62.5, reps: 8), type: nil),
                           at(220))
        }
        let edited = try await store.command(in: .local) { try $0.trainingSnapshot() }
        let log = try XCTUnwrap(edited.workout?.logs["ax:w1:s1"])
        XCTAssertEqual(log.id, original.id)
        XCTAssertEqual(log["actualWeight"].number, 62.5)
        XCTAssertEqual(log["actualReps"].int, 8)
        XCTAssertEqual(log["date"], original["date"])
        XCTAssertEqual(receipt?.kind, .setCorrected)
        XCTAssertEqual(receipt?.subject, "Press")
        // The set undo held pre-edit plans and is retired with the correction.
        XCTAssertNil(edited.session?.undoSequence)
        XCTAssertEqual(edited.workout?.next?.id, "ax:w1:s2")
        // The reviewed workout revision is spent.
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.correct(.clearWorkoutSet(target, plan: "ax:w1:s1"), at(230)))
        }
        try await store.command(in: .local) { tx in
            _ = try tx.correct(.undo(XCTUnwrap(receipt)), at(240))
            let view = try tx.trainingSnapshot()
            XCTAssertEqual(view.workout?.logs["ax:w1:s1"]?["actualWeight"].number, 60)
            XCTAssertEqual(view.workout?.logs["ax:w1:s1"]?["actualReps"].int, 10)
            XCTAssertNotNil(view.session)
            XCTAssertThrowsError(try tx.correct(.undo(XCTUnwrap(receipt)), at(250))) {
                XCTAssertEqual($0 as? CorrectionError, .changed)
            }
        }
        let cleared = try await store.command(in: .local) { tx in
            let current = try XCTUnwrap(tx.trainingSnapshot().target)
            let receipt = try tx.correct(.clearWorkoutSet(current, plan: "ax:w1:s1"), at(260))
            let view = try tx.trainingSnapshot()
            XCTAssertNil(view.workout?.logs["ax:w1:s1"])
            XCTAssertEqual(view.workout?.next?.id, "ax:w1:s1")
            return try XCTUnwrap(receipt)
        }
        XCTAssertEqual(cleared.kind, .setCleared)
        try await store.command(in: .local) { tx in
            _ = try tx.correct(.undo(cleared), at(270))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.logs["ax:w1:s1"]?["actualWeight"].number, 60)
        }
    }

    func testCorrectionAddsAWorkoutSetForThisWeekOnly() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let receipt = try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            let view = try tx.trainingSnapshot()
            let exercise = try XCTUnwrap(view.workout?.exercises.first)
            return try tx.correct(.addWorkoutSet(XCTUnwrap(view.target), exercise: exercise), at(210))
        }
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try plans(tx, week: 1).count, 4)
            XCTAssertEqual(try plans(tx, week: 2).count, 3)
            XCTAssertEqual(try press(tx)["weekSetCounts"], ["1": 4])
            XCTAssertEqual(try tx.trainingSnapshot().workout?.plans.count, 4)
            _ = try tx.correct(.undo(XCTUnwrap(receipt)), at(220))
            XCTAssertEqual(try plans(tx, week: 1).count, 3)
            XCTAssertEqual(try press(tx)["weekSetCounts"], [:])
            XCTAssertNotNil(try tx.session())
        }
    }

    func testCorrectionUndoesAnEarlyFinishByReopeningTheWorkout() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let (receipt, before, started) = try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            try tx.logSet(plan: "ax:w1:s1", weight: 60, reps: 12, at(210))
            let view = try tx.trainingSnapshot()
            let before = try goals(tx)
            let receipt = try tx.correct(.finishEarly(XCTUnwrap(view.target)), at(300))
            return (try XCTUnwrap(receipt), before, try XCTUnwrap(view.session?.startedAt))
        }
        XCTAssertEqual(receipt.kind, .finishedEarly)
        XCTAssertEqual(receipt.subject, "Push")
        try await store.command(in: .local) { tx in
            XCTAssertNil(try tx.session())
            XCTAssertEqual(try tx.liveRows(.workouts, program: "p").count, 1)
            let logs = try tx.liveRows(.setLogs, program: "p")
            XCTAssertEqual(logs.filter { $0["done"] == false }.count, 2)
            XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 2)
        }
        try await store.command(in: .local) { tx in
            _ = try tx.correct(.undo(receipt), at(340))
            let view = try tx.trainingSnapshot()
            XCTAssertEqual(view.session?.startedAt, started)
            XCTAssertEqual(view.session?.week, 1)
            XCTAssertNil(view.session?.rest)
            XCTAssertEqual(view.workout?.logs.count, 1)
            XCTAssertEqual(view.workout?.next?.id, "ax:w1:s2")
            XCTAssertEqual(try tx.liveRows(.workouts, program: "p").count, 0)
            XCTAssertEqual(try goals(tx), before)
            XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 1)
        }
    }

    func testCorrectionKeepsAnEarlyFinishWhenAnotherWorkoutStarted() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            let receipt = try XCTUnwrap(tx.correct(.finishEarly(XCTUnwrap(tx.trainingSnapshot().target)), at(300)))
            try tx.startWorkout(program: "p", day: "a", week: 2, at(310))
            XCTAssertThrowsError(try tx.correct(.undo(receipt), at(320))) {
                XCTAssertEqual($0 as? CorrectionError, .changed)
            }
            XCTAssertEqual(try tx.session()?.week, 2)
            XCTAssertEqual(try tx.liveRows(.workouts, program: "p").count, 1)
        }
    }

    func testCorrectionUndoCannotReopenAWorkoutAfterTheProgramEnds() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            let receipt = try XCTUnwrap(tx.correct(.finishEarly(XCTUnwrap(tx.trainingSnapshot().target)), at(300)))
            try tx.changeProgram("p", action: .end, reviewing: tx.programLineup(), confirmed: true, at(310))
            let finished = try tx.programImage("p")
            let state = try tx.record(.programStates, id: "p")
            XCTAssertThrowsError(try tx.correct(.undo(receipt), at(320))) {
                XCTAssertEqual($0 as? CorrectionError, .changed)
            }
            XCTAssertNil(try tx.session())
            XCTAssertFalse(try tx.canRegenerate("p"))
            XCTAssertEqual(try tx.programImage("p"), finished)
            XCTAssertEqual(try tx.record(.programStates, id: "p"), state)
        }
    }

    func testCorrectionUndoesAWorkoutDeletion() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let (receipt, deleted) = try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            for set in 1...3 { try tx.logSet(plan: RecordKey("ax:w1:s\(set)"), weight: 60, reps: 10, at(200 + Int64(set))) }
            _ = try tx.finishWorkout(at(400))
            let history = try tx.workoutHistory(LocalDates(calendar: .current))
            let workout = try XCTUnwrap(history.workouts.values.first)
            return (try XCTUnwrap(tx.correct(.deleteWorkout(workout), at(500))), workout.id)
        }
        XCTAssertEqual(receipt.kind, .workoutDeleted)
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.liveRows(.workouts, program: "p").count, 0)
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 3)
            _ = try tx.correct(.undo(receipt), at(600))
            let restored = try tx.liveRows(.workouts, program: "p")
            XCTAssertEqual(restored.count, 1)
            XCTAssertEqual(restored.map(\.id), [deleted])
            XCTAssertEqual(try tx.workoutHistory(LocalDates(calendar: .current)).workouts.count, 1)
        }
    }

    func testCorrectionChangesSetsForOneWeekOrLaterWeeks() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            let added = try XCTUnwrap(tx.correct(.changeSets(program: "p", exercise: press(tx), week: 1, delta: 1,
                                                             scope: .week), at(200)))
            XCTAssertEqual(added.kind, .setsChanged)
            XCTAssertEqual(try press(tx)["weekSetCounts"], ["1": 4])
            XCTAssertEqual(try [1, 2, 3].map { try plans(tx, week: $0).count }, [4, 3, 3])
            _ = try tx.correct(.undo(added), at(210))
            XCTAssertEqual(try [1, 2, 3].map { try plans(tx, week: $0).count }, [3, 3, 3])
            _ = try tx.correct(.changeSets(program: "p", exercise: press(tx), week: 2, delta: -1, scope: .future),
                               at(220))
            XCTAssertEqual(try press(tx)["weekSetCounts"], ["2": 2, "3": 2])
            XCTAssertEqual(try [1, 2, 3].map { try plans(tx, week: $0).count }, [3, 2, 2])
            // Back to the default drops the entry, as on the web.
            _ = try tx.correct(.changeSets(program: "p", exercise: press(tx), week: 2, delta: 1, scope: .week),
                               at(230))
            XCTAssertEqual(try press(tx)["weekSetCounts"], ["3": 2])
            // A stale exercise row is refused.
            let stale = try press(tx)
            _ = try tx.correct(.changeSets(program: "p", exercise: stale, week: 3, delta: 1, scope: .week), at(240))
            XCTAssertThrowsError(try tx.correct(.changeSets(program: "p", exercise: stale, week: 3, delta: 1,
                                                            scope: .week), at(250))) {
                XCTAssertEqual($0 as? CorrectionError, .changed)
            }
        }
    }

    func testCorrectionChangesRespectClockAheadRowsAndForeignSlotIDs() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.revise(.exercises, press(tx), at(500)) { _ in }
            let third = try XCTUnwrap(plans(tx, week: 1).first { $0.id == "ax:w1:s3" })
            try tx.revise(.setPlans, third, at(600)) { _ in }
            let removed = try XCTUnwrap(tx.correct(.changeSets(program: "p", exercise: press(tx), week: 1, delta: -1,
                                                               scope: .future), at(200)))
            XCTAssertEqual(try press(tx)["updatedAt"], 501)
            let hidden = try XCTUnwrap(tx.programRows(.setPlans, program: "p", includeDeleted: true)
                .first { $0.id == third.id })
            XCTAssertEqual(hidden["updatedAt"], 601)
            XCTAssertEqual(hidden["deletedAt"], 200)
            try tx.correct(.undo(removed), at(220))
            XCTAssertEqual(try press(tx)["updatedAt"], 602)
            XCTAssertEqual(try plans(tx, week: 1).first { $0.id == third.id }?["updatedAt"], 602)

            try tx.write(.setPlans, ["id": "ax:w1:s4", "programId": "other", "deletedAt": 510, "updatedAt": 510])
            let marker = try tx.record(.setPlans, id: "ax:w1:s4")
            let added = try XCTUnwrap(tx.correct(.changeSets(program: "p", exercise: press(tx), week: 1, delta: 1,
                                                             scope: .week), at(230)))
            let extra = try XCTUnwrap(plans(tx, week: 1).first { $0["setNumber"] == 4 })
            XCTAssertNotEqual(extra.id, "ax:w1:s4")
            XCTAssertEqual(try tx.record(.setPlans, id: "ax:w1:s4"), marker)
            try tx.correct(.undo(added), at(240))
            XCTAssertEqual(try plans(tx, week: 1).count, 3)
            XCTAssertEqual(try tx.record(.setPlans, id: "ax:w1:s4"), marker)
        }
    }

    func testCorrectionCrossingTheBackupWindowRollsBackAndCanBeRetried() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let before = try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.revise(.exercises, press(tx), at(Int64(BackupRules.maxAhead) + 200)) { _ in }
            return (try press(tx), try tx.record(.exercises, id: "ax"))
        }
        let action = CorrectionAction.changeSets(program: "p", exercise: before.0, week: 1, delta: 1, scope: .week)
        do {
            try await store.command(in: .local) { tx in _ = try tx.correct(action, at(200)) }
            XCTFail("The changed row would fall outside the restore window")
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) {
            XCTAssertEqual(skipped["future"], 1)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.record(.exercises, id: "ax"), before.1)
            XCTAssertNil(try tx.record(.setPlans, id: "ax:w1:s4"))
            try tx.correct(action, at(201))
            XCTAssertEqual(try plans(tx, week: 1).count, 4)
        }
    }

    func testCorrectionNeverRemovesALoggedSetOrChangesAPastWeek() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx, weeks: 2)
            for set in 1...3 { try tx.logOutsideWorkout(program: "p", plan: RecordKey("ax:w1:s\(set)"), weight: 60, reps: 12, at(200)) }
            XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 2)
            XCTAssertThrowsError(try tx.correct(.changeSets(program: "p", exercise: press(tx), week: 1, delta: -1,
                                                            scope: .week), at(300))) {
                XCTAssertEqual($0 as? CorrectionError, .unavailable)
            }
            try tx.startWorkout(program: "p", day: "a", week: 2, at(310))
            XCTAssertThrowsError(try tx.correct(.changeSets(program: "p", exercise: press(tx), week: 2, delta: 1,
                                                            scope: .week), at(320))) {
                XCTAssertEqual($0 as? CorrectionError, .workoutRunning)
            }
        }
    }

    func testCorrectionEditsAndClearsACompletedSetOutsideAWorkout() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.logOutsideWorkout(program: "p", plan: "ax:w1:s1", weight: 60, reps: 10, at(200))
            let log = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)
            let reviewed = try XCTUnwrap(tx.completedSet(for: log))
            XCTAssertNil(reviewed.blocked)
            XCTAssertEqual(reviewed.week, 1)
            XCTAssertEqual(reviewed.setNumber, 1)
            XCTAssertEqual(reviewed.programName, "Strength")
            let edited = try XCTUnwrap(tx.correct(.editSet(reviewed, .weighted(weight: 55, reps: 12), type: "warmup"),
                                                  at(300)))
            let row = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)
            XCTAssertEqual(row.id, log.id)
            XCTAssertEqual(row["actualWeight"].number, 55)
            XCTAssertEqual(row["type"], "warmup")
            // The reviewed log is spent.
            XCTAssertThrowsError(try tx.correct(.clearSet(reviewed), at(310)))
            _ = try tx.correct(.undo(edited), at(320))
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").first?["actualWeight"].number, 60)
            let current = try XCTUnwrap(tx.completedSet(for: XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)))
            _ = try tx.correct(.clearSet(current), at(330))
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 0)
            XCTAssertNil(try tx.completedSet(for: log))
        }
    }

    func testCorrectionIsBlockedOutsideWhileAWorkoutRuns() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.logOutsideWorkout(program: "p", plan: "ax:w1:s1", weight: 60, reps: 10, at(200))
            try tx.startWorkout(program: "p", day: "a", week: 1, at(210))
            let log = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)
            let reviewed = try XCTUnwrap(tx.completedSet(for: log))
            XCTAssertEqual(reviewed.blocked, .workoutRunning)
            XCTAssertThrowsError(try tx.correct(.editSet(reviewed, .weighted(weight: 50, reps: 5), type: nil), at(220))) {
                XCTAssertEqual($0 as? CorrectionError, .workoutRunning)
            }
            XCTAssertThrowsError(try tx.correct(.editSet(reviewed, .repsOnly(5), type: nil), at(230)))
        }
    }

    func testCorrectionStoresAnExplicitPerSideChoice() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            XCTAssertTrue(PerSideChoice.isGuessed(try press(tx)))
            let receipt = try XCTUnwrap(tx.correct(.perSide(program: "p", exercise: press(tx), weight: true,
                                                            amount: false), at(200)))
            XCTAssertEqual(try press(tx)["perSide"], ["weight": true, "amount": false])
            XCTAssertEqual(Equipment.perSide(of: try press(tx)), ["weight": true, "amount": false])
            // The same choice again writes nothing.
            XCTAssertNil(try tx.correct(.perSide(program: "p", exercise: press(tx), weight: true, amount: false), at(210)))
            _ = try tx.correct(.undo(receipt), at(220))
            XCTAssertTrue(PerSideChoice.isGuessed(try press(tx)))
        }
    }

    func testCorrectionReplacesAnExerciseFromTheNextOpenWeek() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.logOutsideWorkout(program: "p", plan: "ax:w1:s1", weight: 60, reps: 10, at(200))
            let receipt = try XCTUnwrap(tx.correct(.replace(program: "p", exercise: press(tx), name: " Incline press ",
                                                            startWeight: 50), at(300)))
            XCTAssertEqual(receipt.kind, .replaced)
            let exercises = try tx.trainingProgram("p").progress.exercises
            XCTAssertEqual(exercises.count, 2)
            let original = try press(tx)
            let replacement = try XCTUnwrap(exercises.first { $0.id != "ax" })
            XCTAssertEqual(original["activeUntilWeek"].int, 1)
            XCTAssertEqual(original["replacedById"], replacement["id"])
            XCTAssertEqual(replacement["name"], "Incline press")
            XCTAssertEqual(replacement["activeFromWeek"].int, 2)
            XCTAssertEqual(try plans(tx, week: 2).count, 0)
            XCTAssertEqual(try plans(tx, week: 2, exercise: replacement.id).count, 3)
            // The logged set stays with the original.
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").first?["exerciseId"], "ax")
            _ = try tx.correct(.undo(receipt), at(310))
            let restored = try tx.trainingProgram("p").progress.exercises
            XCTAssertEqual(restored.map(\.id), ["ax"])
            XCTAssertFalse(restored[0].has("activeUntilWeek"))
            XCTAssertEqual(try plans(tx, week: 2).count, 3)
        }
    }

    func testCorrectionRenamesAnUnloggedExerciseInPlace() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            _ = try tx.correct(.replace(program: "p", exercise: press(tx), name: "Dumbbell press", startWeight: nil),
                               at(200))
            let exercises = try tx.trainingProgram("p").progress.exercises
            XCTAssertEqual(exercises.map(\.id), ["ax"])
            XCTAssertEqual(exercises.first?["name"], "Dumbbell press")
            XCTAssertThrowsError(try tx.correct(.replace(program: "p", exercise: press(tx), name: "  ",
                                                         startWeight: nil), at(210)))
        }
    }

    func testCorrectionFindsTheEarlierNote() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.startWorkout(program: "p", day: "a", week: 1, at(200))
            try tx.setWorkoutNote(XCTUnwrap(tx.trainingSnapshot().target), exercise: "ax", text: " Elbows in ", at(210))
            XCTAssertNil(try tx.earlierNote(exercise: "ax", week: 1))
            let note = try XCTUnwrap(tx.earlierNote(exercise: "ax", week: 2))
            XCTAssertEqual(note.text, "Elbows in")
            XCTAssertEqual(note.week, 1)
            XCTAssertNil(note.programName)
        }
    }

    func testCorrectionRollsBackAndSurvivesRelaunch() async throws {
        let url = try temporaryStoreURL()
        var store = try WorkoutStore(url: url)
        try await store.command(in: .local) { try seedCorrection($0) }
        do {
            try await store.command(in: .local) { tx in
                _ = try tx.correct(.changeSets(program: "p", exercise: press(tx), week: 1, delta: 1, scope: .week),
                                   at(200))
                throw CocoaError(.fileWriteOutOfSpace)
            }
            XCTFail("expected the injected failure")
        } catch is CocoaError {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try press(tx)["weekSetCounts"], [:])
            XCTAssertEqual(try plans(tx, week: 1).count, 3)
        }
        // Retry commits once.
        _ = try await store.command(in: .local) { tx in
            try tx.correct(.changeSets(program: "p", exercise: press(tx), week: 1, delta: 1, scope: .week), at(210))
        }
        store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try press(tx)["weekSetCounts"], ["1": 4])
            XCTAssertEqual(try plans(tx, week: 1).count, 4)
        }
    }
    func testCorrectionUndoRefusesAnEditAfterAPeerWinner() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.logOutsideWorkout(program: "p", plan: "ax:w1:s1", weight: 60, reps: 10, at(200))
            let log = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)
            let receipt = try XCTUnwrap(tx.correct(.editSet(XCTUnwrap(tx.completedSet(for: log)),
                                                            .weighted(weight: 62, reps: 12), type: "amrap"), at(300)))
            let edited = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)
            XCTAssertEqual(edited["type"], "amrap")
            try peer(tx, like: edited, id: "peer", at: 400, weight: 65)
            XCTAssertEqual(try winners(tx), ["peer"])
            let planned = try goals(tx)
            let marks = [try tx.record(.setLogs, key: log.id), try tx.record(.setLogs, id: "peer")]
            XCTAssertThrowsError(try tx.correct(.undo(receipt), at(500))) {
                XCTAssertEqual($0 as? CorrectionError, .changed)
            }
            XCTAssertEqual(try winners(tx), ["peer"])
            XCTAssertEqual(try goals(tx), planned)
            XCTAssertEqual([try tx.record(.setLogs, key: log.id), try tx.record(.setLogs, id: "peer")], marks)
        }
    }

    func testCorrectionUndoRefusesAClearAfterACompetingLog() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.logOutsideWorkout(program: "p", plan: "ax:w1:s1", weight: 60, reps: 10, at(200))
            let log = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)
            let receipt = try XCTUnwrap(tx.correct(.clearSet(XCTUnwrap(tx.completedSet(for: log))), at(300)))
            try peer(tx, like: log, id: "peer", at: 400, weight: 65)
            let planned = try goals(tx)
            let marks = [try tx.record(.setLogs, key: log.id), try tx.record(.setLogs, id: "peer")]
            XCTAssertThrowsError(try tx.correct(.undo(receipt), at(500))) {
                XCTAssertEqual($0 as? CorrectionError, .changed)
            }
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").map(\.id), ["peer"])
            XCTAssertEqual(try goals(tx), planned)
            XCTAssertEqual([try tx.record(.setLogs, key: log.id), try tx.record(.setLogs, id: "peer")], marks)
        }
    }

    func testCorrectionUndoOfAClearKeepsDuplicateOrderOnASlowClock() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            try tx.logOutsideWorkout(program: "p", plan: "ax:w1:s1", weight: 60, reps: 10, at(200))
            let older = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)
            try peer(tx, like: older, id: "dup", at: 250, weight: 65)
            XCTAssertEqual(try winners(tx), ["dup"])
            let dup = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first { $0.id == "dup" })
            let planned = try goals(tx)
            let receipt = try XCTUnwrap(tx.correct(.clearSet(XCTUnwrap(tx.completedSet(for: dup))), at(300)))
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 0)
            // The phone clock now reads earlier than every write so far.
            _ = try tx.correct(.undo(receipt), at(100))
            let restored = try tx.liveRows(.setLogs, program: "p")
            let versions = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0["updatedAt"].number ?? 0) })
            XCTAssertEqual(Set(versions.keys), [older.id, "dup"])
            XCTAssertGreaterThan(versions[older.id] ?? 0, 300)
            XCTAssertGreaterThan(versions["dup"] ?? 0, versions[older.id] ?? .infinity)
            XCTAssertEqual(try winners(tx), ["dup"])
            XCTAssertEqual(try goals(tx), planned)
        }
    }

    func testCorrectionUndoRefusesAfterAnotherPlanSlotChanged() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedCorrection(tx)
            let receipt = try XCTUnwrap(tx.correct(.changeSets(program: "p", exercise: press(tx), week: 1, delta: 1,
                                                               scope: .week), at(200)))
            try tx.setGoal(program: "p", plan: "ax:w2:s1", weight: 70, reps: 8, future: false, at(210))
            let planned = try goals(tx)
            XCTAssertThrowsError(try tx.correct(.undo(receipt), at(220))) {
                XCTAssertEqual($0 as? CorrectionError, .changed)
            }
            XCTAssertEqual(try press(tx)["weekSetCounts"], ["1": 4])
            XCTAssertEqual(try goals(tx), planned)
        }
    }
}
