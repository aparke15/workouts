import Foundation
import SQLite3
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct FixedID: IDSource {
    let value: String
    func nextID() -> String { value }
}

private let start: Int64 = 1_800_000_000_000
private let first = SlotID.plan("row", week: 1, set: 1)
private let second = SlotID.plan("row", week: 1, set: 2)

private func write(_ id: String, after elapsed: Int64 = 0) -> TrainingWrite {
    TrainingWrite(at: start + elapsed, ids: FixedID(value: id))
}

/// Use the same program, day, exercise, plan and log IDs even across spaces.
private func startAndLog(_ store: WorkoutStore, in space: ShownSpace = .local, sets: Int = 1, reps: Int = 0) async throws
    -> WorkoutSession
{
    try await store.command(in: space) { tx in
        let program = try tx.createProgram(name: "Strength", weeks: 2, write("program"))
        try tx.activate(program, write("active"))
        let day = try tx.addDay(program: program, name: "Pull", write("day"))
        try tx.addExercise(program: program, day: day, input: [
            "name": "Row", "metric": "weight_reps", "defaultSets": .integer(Int64(sets)),
            "repRange": "8-12", "startWeight": 20, "restSeconds": 60,
            "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
        ], write("row"))
        try tx.startWorkout(program: program, day: day, week: 1, write("start"))
    }
    return try await store.command(in: space) { tx in
        try tx.logSet(plan: first, weight: 20, reps: reps, write("one", after: 1000))
        return try XCTUnwrap(tx.session())
    }
}

extension WorkoutStoreTests {
    func testFractionalWeightEntryRoundTripsLocalizedSeparators() {
        for identifier in ["ar_EG@numbers=arab", "de_DE", "en_US"] {
            let locale = Locale(identifier: identifier)
            let entry = WeightEntry.format(12.5, locale: locale)
            XCTAssertEqual(WeightEntry.parse(entry, locale: locale), 12.5)
            XCTAssertNil(WeightEntry.parse(entry + ".5", locale: locale))
        }
        XCTAssertEqual(WeightEntry.parse("12٫5", locale: Locale(identifier: "ar_EG@numbers=arab")), 12.5)
    }

    func testFinishRollbackAndRetryAfterReopenWithNormalLongAndReversedClocks() async throws {
        for elapsed: Int64 in [3_600_000, 8 * 86_400_000, -3_600_000] {
            let url = try temporaryStoreURL()
            let initial = try await startAndLog(WorkoutStore(url: url))
            let store = try WorkoutStore(url: url)
            let finish = write("finish", after: elapsed)
            let original = try await store.command(in: .local) { try $0.record(.setLogs, id: "one") }
            let correction: DurationCorrection?
            if elapsed < 0 || elapsed > WorkoutTimes.maxActive {
                do {
                    try await store.command(in: .local) { try $0.finishWorkout(finish) }
                    XCTFail("Expected a correction before saving")
                    return
                } catch let request as DurationCorrection {
                    XCTAssertEqual(request.needsNewStart, elapsed < 0)
                    correction = request
                }
            } else {
                correction = nil
            }
            let save = write("saved", after: elapsed + 30_000)
            if let correction, correction.needsNewStart {
                do {
                    try await store.command(in: .local) {
                        try $0.finishWorkout(save, correcting: correction, activeMs: WorkoutTimes.maxActive + 1)
                    }
                    XCTFail("Oversized correction committed")
                } catch StoreError.invalidRecord {}
            }
            @Sendable func submit(_ tx: borrowing StoreCommand) throws {
                if let correction {
                    try tx.finishWorkout(save, correcting: correction, activeMs: 1_800_000)
                } else {
                    try tx.finishWorkout(finish)
                }
            }
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER fail_finish BEFORE DELETE ON active_session
                    WHEN EXISTS (SELECT 1 FROM records WHERE kind = 'workouts')
                    BEGIN SELECT RAISE(ABORT, 'finish interrupted'); END
                    """)
            }
            do {
                try await store.command(in: .local, submit)
                XCTFail("Session deletion should have failed")
            } catch StoreError.sqlite(let code, _, let message) {
                XCTAssertEqual(code, SQLITE_CONSTRAINT)
                XCTAssertEqual(message, "finish interrupted")
            }
            let reopened = try WorkoutStore(url: url)
            try await reopened.command(in: .local) { tx in
                XCTAssertEqual(try tx.session(), initial)
                XCTAssertEqual(try tx.record(.setLogs, id: "one"), original)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 1)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind = 'workouts'"), 0)
                XCTAssertEqual(try tx.db.integer("SELECT version FROM shown_space"), 2)
            }
            try await reopened.command(in: .local, submit)
            try await reopened.command(in: .local, submit)
            try await reopened.command(in: .local) { tx in
                XCTAssertNil(try tx.session())
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
                XCTAssertEqual(try tx.db.integer("SELECT version FROM shown_space"), 3)
                XCTAssertEqual(try tx.record(.setLogs, id: "one"), original)
                let rows = try tx.liveRows(.workouts, program: "program")
                XCTAssertEqual(rows.count, 1)
                let row = try XCTUnwrap(rows.first)
                XCTAssertEqual(row["startedAt"], .integer(elapsed < 0 ? finish.at - 1_800_000 : start))
                XCTAssertEqual(row["endedAt"], .integer(finish.at))
                XCTAssertEqual(row["activeMs"], .integer(correction == nil ? elapsed : 1_800_000))
            }
        }
    }

    func testOverlongFinishPreservesZeroRepsAndTimesAcrossCancelAndReopen() async throws {
        let url = try temporaryStoreURL()
        let initial = try await startAndLog(WorkoutStore(url: url))
        let store = try WorkoutStore(url: url)
        let elapsed: Int64 = 8 * 86_400_000
        let finish = write("finish", after: elapsed)
        let before = try await store.command(in: .local) { tx in
            let logged = try XCTUnwrap(tx.trainingSnapshot().workout?.logs[first])
            XCTAssertEqual(logged["actualReps"], 0)
            XCTAssertEqual(logged["done"], true)
            return try XCTUnwrap(tx.record(.setLogs, id: "one"))
        }
        func requestCorrection(_ writer: WorkoutStore) async throws -> DurationCorrection {
            do {
                try await writer.command(in: .local) { try $0.finishWorkout(finish) }
                throw StoreError.invalidRecord
            } catch let request as DurationCorrection { return request }
        }

        // Cancel by dropping the proposal. No additional write should be necessary.
        _ = try await requestCorrection(store)
        let reopened = try WorkoutStore(url: url)
        let proposal = try await requestCorrection(reopened)
        let save = write("saved", after: elapsed + 30_000)
        for invalid in [-1, WorkoutTimes.maxActive + 1] {
            do {
                try await reopened.command(in: .local) { try $0.finishWorkout(save, correcting: proposal, activeMs: invalid) }
                XCTFail("Invalid correction committed")
            } catch StoreError.invalidRecord {}
        }
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.session(), initial)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 1)
            XCTAssertEqual(try tx.db.integer("SELECT version FROM shown_space"), 2)
            XCTAssertTrue(try tx.liveRows(.workouts, program: "program").isEmpty)
        }
        try await reopened.command(in: .local) { try $0.finishWorkout(save, correcting: proposal, activeMs: 2_700_000) }
        let completed = try WorkoutStore(url: url)
        try await completed.command(in: .local) { tx in
            try tx.finishWorkout(write("duplicate"), correcting: proposal, activeMs: 2_700_000)
            try tx.finishWorkout(finish)
        }
        try await completed.command(in: .local) { tx in
            XCTAssertNil(try tx.session())
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
            XCTAssertEqual(try tx.db.integer("SELECT version FROM shown_space"), 3)
            XCTAssertEqual(try tx.record(.setLogs, id: "one"), before)
            let rows = try tx.liveRows(.workouts, program: "program")
            XCTAssertEqual(rows.count, 1)
            let row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row["startedAt"], .integer(start))
            XCTAssertEqual(row["endedAt"], .integer(finish.at))
            XCTAssertEqual(row["activeMs"], 2_700_000)
            XCTAssertEqual(row["updatedAt"], .integer(save.at))
            XCTAssertEqual(try tx.record(.workouts, id: "saved")?.pending, 3)
        }
    }

    func testExactlySevenDaysFinishesWithoutCorrection() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        _ = try await startAndLog(store)
        try await store.command(in: .local) { tx in
            try tx.finishWorkout(write("finished", after: WorkoutTimes.maxActive))
            XCTAssertNil(try tx.session())
            let row = try XCTUnwrap(tx.liveRows(.workouts, program: "program").first)
            XCTAssertEqual(row["activeMs"], .integer(WorkoutTimes.maxActive))
            XCTAssertEqual(row["endedAt"], .integer(start + WorkoutTimes.maxActive))
        }
    }

    func testUndoStillWorksAfterLaterLogRollsBack() async throws {
        enum Failure: Error { case afterLog }
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let original = try await startAndLog(store, sets: 2)
        do {
            try await store.command(in: .local) { tx in
                try tx.logSet(plan: second, weight: 21, reps: 9, write("two", after: 2000))
                throw Failure.afterLog
            }
            XCTFail("Expected a rollback")
        } catch Failure.afterLog {}
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.session(), original)
            XCTAssertNil(try tx.record(.setLogs, id: "two"))
            try tx.undoLastSet(sequence: XCTUnwrap(original.undoSequence), write("undo", after: 3000))
            XCTAssertEqual(try tx.record(.setLogs, id: "one")?.deletedAt, start + 3000)
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, first)
        }
    }

    func testStaleUndoCannotReplaceNewerLogOrItsUndo() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let original = try await startAndLog(store, sets: 2)
        let latest = try await store.command(in: .local) { tx in
            try tx.logSet(plan: second, weight: 21, reps: 9, write("two", after: 2000))
            return try XCTUnwrap(tx.session()?.undoSequence)
        }
        try await store.command(in: .local) { tx in
            try tx.undoLastSet(sequence: XCTUnwrap(original.undoSequence), write("stale", after: 3000))
        }
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT version FROM shown_space"), latest)
            XCTAssertEqual(try tx.session()?.undoSequence, latest)
            XCTAssertEqual(try tx.trainingSnapshot().workout?.logs.count, 2)
            try tx.undoLastSet(sequence: latest, write("undo", after: 4000))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, second)
        }
    }

    func testIdenticalIDsKeepTrainingAndUndoInTheirOwnSpace() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let a = try await store.switchShownSpace(owner: .account("test"), id: "a")
        let sessionA = try await startAndLog(store, in: a, reps: 12)
        let b = try await store.switchShownSpace(owner: a.owner, id: "b")
        let sessionB = try await startAndLog(store, in: b, reps: 5)
        try await store.command(in: b) { tx in
            try tx.undoLastSet(sequence: XCTUnwrap(sessionA.undoSequence), write("wrong", after: 2000))
            XCTAssertEqual(try tx.session(), sessionB)
            XCTAssertEqual(try tx.trainingSnapshot().workout?.logs[first]?["actualReps"], 5)
            try tx.undoLastSet(sequence: XCTUnwrap(sessionB.undoSequence), write("undo", after: 3000))
        }
        let returned = try await store.switchShownSpace(owner: a.owner, id: a.id)
        try await store.command(in: returned) { tx in
            XCTAssertEqual(try tx.session(), sessionA)
            XCTAssertEqual(try tx.trainingSnapshot().workout?.logs[first]?["actualReps"], 12)
            try tx.undoLastSet(sequence: XCTUnwrap(sessionA.undoSequence), write("undo", after: 4000))
            XCTAssertEqual(try tx.record(.setLogs, id: "one")?.deletedAt, start + 4000)
        }
        let revisit = try await store.switchShownSpace(owner: b.owner, id: b.id)
        try await store.command(in: revisit) { tx in
            XCTAssertEqual(try tx.record(.setLogs, id: "one")?.deletedAt, start + 3000)
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, first)
        }
    }
}

extension WorkoutStoreTests {
    func testW1SessionDecodesAndFinishesWhilePaused() async throws {
        let url = try temporaryStoreURL()
        let original = try await startAndLog(WorkoutStore(url: url))
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            let legacy = """
                {"programId":"program","dayId":"day","week":1,"startedAt":\(start),"pausedMs":0,"undoSequence":2}
                """
            try tx.setActiveSession(Data(legacy.utf8))
            XCTAssertEqual(try tx.session(), original)
            try tx.pauseWorkout(write("pause", after: 180_000))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            try tx.finishWorkout(write("finish", after: 600_000))
            let row = try XCTUnwrap(tx.liveRows(.workouts, program: "program").first)
            XCTAssertEqual(row["endedAt"], .integer(start + 180_000))
            XCTAssertEqual(row["activeMs"], 180_000)
            XCTAssertEqual(row["createdAt"], .integer(start + 600_000))
        }
    }

    func testRestMutationRollbackRetryAndStaleCancel() async throws {
        let url = try temporaryStoreURL()
        let initial = try await startAndLog(WorkoutStore(url: url), sets: 3)
        let firstRest = try XCTUnwrap(initial.rest)
        let commands: [@Sendable (borrowing StoreCommand) throws -> Void] = [
            { try $0.pauseWorkout(write("pause", after: 11_000)) },
            { try $0.resumeWorkout(write("resume", after: 131_000)) },
            { try $0.cancelRest(sequence: firstRest.sequence) },
            { try $0.skipSet(plan: second, write("skip", after: 140_000)) },
            { tx in
                try tx.cancelRest(sequence: firstRest.sequence)
                let rest = try XCTUnwrap(tx.session()?.rest)
                XCTAssertNotEqual(rest.sequence, firstRest.sequence)
                XCTAssertEqual(rest.deadline, start + 200_000)
                let skipped = try XCTUnwrap(tx.trainingSnapshot().workout?.logs[second])
                XCTAssertEqual(skipped["done"], false)
                XCTAssertFalse(skipped.has("actualReps"))
                try tx.undoLastSet(sequence: rest.sequence, write("undo", after: 141_000))
            },
        ]
        for (index, change) in commands.enumerated() {
            let writer = try WorkoutStore(url: url)
            let before = try await writer.command(in: .local) { try $0.trainingSnapshot() }
            try await writer.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER fail_rest BEFORE INSERT ON active_session
                    BEGIN SELECT RAISE(ABORT, 'rest interrupted'); END
                    """)
            }
            do {
                try await writer.command(in: .local, change)
                XCTFail("Session write should fail")
            } catch StoreError.sqlite(let code, _, _) { XCTAssertEqual(code, SQLITE_CONSTRAINT) }
            let retry = try WorkoutStore(url: url)
            try await retry.command(in: .local) { tx in
                let after = try tx.trainingSnapshot()
                XCTAssertEqual(after.session, before.session)
                XCTAssertEqual(after.workout?.logs, before.workout?.logs)
                XCTAssertEqual(try tx.db.integer("SELECT version FROM shown_space"), Int64(index + 2))
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 1)
                try change(tx)
                let session = try XCTUnwrap(tx.session())
                switch index {
                case 0: XCTAssertEqual(session.pausedAt, start + 11_000)
                case 1: XCTAssertEqual(session.rest?.deadline, start + 181_000)
                case 2: XCTAssertNil(session.rest)
                case 3: XCTAssertEqual(session.rest?.deadline, start + 200_000)
                default:
                    XCTAssertNil(session.rest)
                    XCTAssertNil(session.undoSequence)
                    XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, second)
                }
            }
        }
    }
}

extension WorkoutStoreTests {
    func testPausedRestBelongsToTheOriginalOwnerAndSpace() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let a = try await store.switchShownSpace(owner: .account("one"), id: "shared")
        _ = try await startAndLog(store, in: a, sets: 2)
        let frozen = try await store.command(in: a) { tx in
            try tx.pauseWorkout(write("pause", after: 21_000))
            return try XCTUnwrap(tx.session())
        }
        let other = try await store.switchShownSpace(owner: .account("two"), id: a.id)
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: other) { tx in
            XCTAssertNil(try tx.trainingSnapshot().session)
            try tx.resumeWorkout(write("wrong", after: 120_000))
            try tx.cancelRest(sequence: XCTUnwrap(frozen.rest?.sequence))
        }
        let returned = try await reopened.switchShownSpace(owner: a.owner, id: a.id)
        try await reopened.command(in: returned) { tx in
            XCTAssertEqual(try tx.session(), frozen)
            try tx.resumeWorkout(write("resume", after: 121_000))
            XCTAssertEqual(try tx.session()?.rest?.remainingMs(at: start + 121_000), 40_000)
        }
    }
}

extension WorkoutStoreTests {
    func testLegacyW2RestExpirySurvivesFailureRewindReopenAndReplacement() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let initial = try await startAndLog(store, sets: 3)
        let rest = try XCTUnwrap(initial.runningRest)
        try await store.command(in: .local) { tx in
            let legacy = """
                {"programId":"program","dayId":"day","week":1,"startedAt":\(start),"pausedMs":0,
                 "undoSequence":2,"rest":{"sequence":2,"label":"Row","deadline":\(start + 61_000)}}
                """
            try tx.setActiveSession(Data(legacy.utf8))
            XCTAssertEqual(try tx.session(), initial)
        }
        try await store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER fail_expiry BEFORE INSERT ON active_session
                BEGIN SELECT RAISE(ABORT, 'expiry interrupted'); END
                """)
        }
        do {
            try await store.command(in: .local) { try $0.expireRest(rest) }
            XCTFail("Expiry should roll back")
        } catch StoreError.sqlite(let code, _, _) { XCTAssertEqual(code, SQLITE_CONSTRAINT) }
        let retry = try WorkoutStore(url: url)
        try await retry.command(in: .local) { tx in
            XCTAssertEqual(try tx.session(), initial)
            try tx.expireRest(rest)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let session = try XCTUnwrap(tx.session())
            XCTAssertNil(session.runningRest)
            XCTAssertEqual(session.rest?.remainingMs(at: start + 10_000), 0)
            XCTAssertEqual(session.undoSequence, initial.undoSequence)
            XCTAssertTrue(try tx.liveRows(.workouts, program: "program").isEmpty)
            try tx.expireRest(rest)
        }
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT version FROM shown_space"), 4)
            try tx.pauseWorkout(write("pause", after: 10_000))
            try tx.resumeWorkout(write("resume", after: 20_000))
            XCTAssertEqual(try tx.session()?.rest?.isExpired, true)
            try tx.logSet(plan: second, weight: 20, reps: 10, write("second", after: 21_000))
            try tx.expireRest(rest)
            XCTAssertEqual(try tx.session()?.runningRest?.deadline, start + 81_000)
        }
    }

    func testLateExpiryDuringPauseAndAfterResumeIsIgnored() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let initial = try await startAndLog(store, sets: 2)
        let rest = try XCTUnwrap(initial.runningRest)
        try await store.command(in: .local) { tx in
            try tx.pauseWorkout(write("pause", after: 31_000))
            try tx.expireRest(rest)
            XCTAssertEqual(try tx.session()?.rest, rest)
            try tx.resumeWorkout(write("resume", after: 121_000))
            try tx.expireRest(rest)
            XCTAssertEqual(try tx.session()?.runningRest?.deadline, start + 151_000)
            try tx.pauseWorkout(write("pause", after: 151_000))
            XCTAssertEqual(try tx.session()?.rest?.isExpired, true)
        }
    }

    func testRewoundPausedFinishCancelReopenFailedConfirmationAndRetry() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        _ = try await startAndLog(store)
        let original = try await store.command(in: .local) { tx in
            try tx.pauseWorkout(write("pause", after: 180_000))
            return try tx.record(.setLogs, id: "one")
        }
        func proposal(_ writer: WorkoutStore) async throws -> DurationCorrection {
            do {
                try await writer.command(in: .local) { try $0.finishWorkout(write("finish", after: 120_000)) }
                throw StoreError.invalidRecord
            } catch let request as DurationCorrection { return request }
        }
        _ = try await proposal(store) // cancel
        let reopened = try WorkoutStore(url: url)
        let request = try await proposal(reopened)
        XCTAssertTrue(request.rewoundDuringPause)
        XCTAssertTrue(request.needsNewStart)
        XCTAssertEqual(request.times.endedAt, Double(start + 120_000))
        try await reopened.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER fail_confirmation BEFORE DELETE ON active_session
                BEGIN SELECT RAISE(ABORT, 'finish interrupted'); END
                """)
        }
        @Sendable func confirm(_ tx: borrowing StoreCommand) throws {
            try tx.finishWorkout(write("save", after: 130_000), correcting: request, activeMs: 180_000)
        }
        do {
            try await reopened.command(in: .local, confirm)
            XCTFail("Expected rollback")
        } catch StoreError.sqlite(let code, _, _) { XCTAssertEqual(code, SQLITE_CONSTRAINT) }
        let retry = try WorkoutStore(url: url)
        try await retry.command(in: .local) { tx in
            XCTAssertEqual(try tx.session()?.pausedAt, start + 180_000)
            XCTAssertEqual(try tx.record(.setLogs, id: "one"), original)
            XCTAssertTrue(try tx.liveRows(.workouts, program: "program").isEmpty)
        }
        try await retry.command(in: .local, confirm)
        try await retry.command(in: .local, confirm)
        try await retry.command(in: .local) { tx in
            XCTAssertNil(try tx.session())
            XCTAssertEqual(try tx.record(.setLogs, id: "one"), original)
            let rows = try tx.liveRows(.workouts, program: "program")
            XCTAssertEqual(rows.count, 1)
            let row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row["startedAt"], .integer(start - 60_000))
            XCTAssertEqual(row["endedAt"], .integer(start + 120_000))
            XCTAssertEqual(row["activeMs"], 180_000)
            XCTAssertEqual(row["createdAt"], .integer(start + 130_000))
        }
    }
}
