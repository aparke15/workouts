import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private func result(_ id: String, weight: Int64, time: Int64, week: Int64 = 1) -> RecordValue {
    ["id": .string(id), "setPlanId": .string("slot-" + id), "programId": "p", "exerciseId": "e",
     "week": .integer(week), "done": true, "actualWeight": .integer(weight), "actualReps": 6,
     "date": .integer(time), "updatedAt": .integer(time)]
}

extension WorkoutStoreTests {
    func testExerciseRecordsOnlyCompareEarlierDaysAndWinningLogs() async throws {
        let url = try temporaryStoreURL()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let dates = LocalDates(calendar: calendar)
        let midnight = try XCTUnwrap(dates.fromLocalInput("2026-03-08T00:00"))
        let now = try XCTUnwrap(dates.fromLocalInput("2026-03-08T03:05"))
        let today = result("today", weight: 100, time: now, week: 2)
        let first = result("first", weight: 90, time: midnight - 1)
        let earlierToday = result("earlier", weight: 150, time: midnight, week: 2)
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try tx.insert(.programs, block("p"))
            try tx.insert(.days, day("d", "p"))
            try tx.insert(.exercises, exercise)
            try tx.insert(.setLogs, first)
            XCTAssertEqual(try tx.achievements(for: first, dates: dates), [])
            try tx.insert(.setLogs, earlierToday)
            try tx.insert(.setLogs, today)
            let pending = try tx.pendingKeys(.setLogs)
            let revision = tx.snapshotRevision
            XCTAssertEqual(try tx.achievements(for: today, dates: dates), [.top, .estimatedMax])
            let history = try XCTUnwrap(tx.workoutHistory(dates).exerciseHistories.first)
            XCTAssertEqual(history.record(.top)?.value, 150)
            XCTAssertEqual(history.points(.volume).map(\.value), [540, 1500])
            XCTAssertEqual(tx.snapshotRevision, revision)
            XCTAssertEqual(try tx.pendingKeys(.setLogs), pending)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.achievements(for: today, dates: dates), [.top, .estimatedMax])
            var skip = try XCTUnwrap(first.fields)
            skip["id"] = "z"
            skip["done"] = false
            skip["date"] = .integer(now)
            skip["updatedAt"] = .integer(now)
            try tx.insert(.setLogs, .object(skip))
            XCTAssertEqual(try tx.achievements(for: today, dates: dates), [])
            let one = try XCTUnwrap(tx.workoutHistory(dates).exerciseHistories.first)
            XCTAssertEqual(one.sessions.count, 1)
            XCTAssertEqual(one.sessions.first?.date, Double(midnight))
            XCTAssertEqual(one.record(.volume)?.value, 1500)
        }
    }

    func testExerciseRecordsWarmupDropAndUndoRecomputeFromLiveRows() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let dates = LocalDates(calendar: .current)
        try await store.command(in: .local) { tx in
            _ = try tx.createProgram(name: "Strength", weeks: 2, stamp("p"))
            try tx.activate("p", stamp())
            try tx.addDay(program: "p", name: "A", stamp("d"))
            try tx.addExercise(program: "p", day: "d", input: exercise, stamp("e", 110))
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 120))
            try tx.logSet(plan: "e:w1:s1", weight: 200, reps: 4, type: .warmup, stamp("warm", 130))
            let warm = try XCTUnwrap(tx.workoutHistory(dates).exerciseHistories.first)
            XCTAssertEqual(warm.records.count, 0)
            XCTAssertEqual(warm.measures, [])
            try tx.logSet(plan: "e:w1:s2", weight: 80, reps: 5, type: .drop, stamp("work", 140))
            let snapshot = try tx.trainingSnapshot()
            let lift = try XCTUnwrap(tx.workoutHistory(dates).exerciseHistories.first)
            XCTAssertEqual(lift.record(.top)?.value, 80)
            XCTAssertEqual(lift.record(.estimatedMax)?.value, 93.3)
            XCTAssertEqual(lift.record(.volume)?.value, 400)
            try tx.undoLastSet(sequence: XCTUnwrap(snapshot.session?.undoSequence), stamp("undo", 150))
            let after = try XCTUnwrap(tx.workoutHistory(dates).exerciseHistories.first)
            XCTAssertEqual(after.records.count, 0)
            XCTAssertEqual(after.sessions.first?.logs.map(\.id), ["warm"])
        }
    }
}
