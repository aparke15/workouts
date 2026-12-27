import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct MuscleIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

extension WorkoutStoreTests {
    func testWeeklyProgressArchivedExerciseAndDeletedProgramAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let dates = LocalDates(calendar: local)
        let stamp = TrainingWrite(at: 1_800_000_000_000, ids: MuscleIDs())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try WorkoutStore(url: url)
        let program = try await store.command(in: .local) { tx in
            let p = try tx.createProgram(name: "Archive", weeks: 1, stamp)
            let day = try tx.addDay(program: p, name: "Day", stamp)
            let ex = try tx.addExercise(program: p, day: day, input: [
                "name": "Press", "metric": "weight_reps", "defaultSets": 2,
                "repRange": "8-12", "restSeconds": 0,
                "progression": ["type": "double_progression", "unit": "kg", "increment": 5]
            ], stamp)
            let old = TrainingWrite(at: 1_799_999_999_000, ids: MuscleIDs())
            for (set, done, write) in [(1, true, old), (2, true, old), (2, false, stamp)] {
                try tx.insert(.setLogs, write.newRow(["programId": .stringUnits(p), "exerciseId": .stringUnits(ex),
                    "setPlanId": .stringUnits(SlotID.plan(ex, week: 1, set: set)),
                    "week": 1, "date": write.time, "done": .bool(done)]))
            }
            try tx.insert(.workouts, stamp.newRow(["programId": .stringUnits(p), "dayId": .stringUnits(day),
                "week": 1, "startedAt": 1799996400000, "endedAt": stamp.time, "activeMs": 3570000]))
            let exercise = try XCTUnwrap(tx.historyRows(.exercises).first)
            try tx.revise(.exercises, exercise, stamp) { $0["deletedAt"] = stamp.time }
            return p
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let summary = try tx.workoutHistory(dates).weekly.summary(at: now)
            XCTAssertEqual(summary.weeks.last?.totals, "1 workout · 1 set · 1h 0m")
            XCTAssertEqual(summary.streak, 1)
            let row = try tx.trainingProgram(program).program
            try tx.revise(.programs, row, stamp) { $0["deletedAt"] = stamp.time }
            let deleted = try tx.workoutHistory(dates).weekly.summary(at: now)
            XCTAssertEqual(deleted.weeks.last?.totals, "0 workouts · 0 sets · 0m")
            XCTAssertEqual(deleted.streak, 0)
        }
    }

    func testMuscleMapReopenAndDeletedProgram() async throws {
        let url = try temporaryStoreURL()
        let dates = LocalDates(calendar: Calendar(identifier: .gregorian))
        let store = try WorkoutStore(url: url)
        let stamp = TrainingWrite(at: 1_800_000_000_000, ids: MuscleIDs())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let id = try await store.command(in: .local) { tx in
            let p = try tx.createProgram(name: "Strength", weeks: 4, stamp)
            let day = try tx.addDay(program: p, name: "Legs", stamp)
            let ex = try tx.addExercise(program: p, day: day, input: [
                "name": "dumbbell back squat", "metric": "weight_reps", "defaultSets": 3,
                "repRange": "8-12", "restSeconds": 0,
                "progression": ["type": "double_progression", "unit": "kg", "increment": 5]
            ], stamp)
            for i in 1...3 {
                try tx.insert(.setLogs, stamp.newRow(["programId": .stringUnits(p), "exerciseId": .stringUnits(ex),
                    "setPlanId": .stringUnits(SlotID.plan(ex, week: 1, set: i)),
                    "week": 1, "date": stamp.time, "done": true, "actualWeight": 20, "actualReps": 12]))
            }
            return p
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let snapshot = try tx.workoutHistory(dates)
            let week = snapshot.muscles[snapshot.muscles.start(at: now)]
            XCTAssertEqual(week.headline(when: "this week"), "Most: glutes, quads · 3 sets")
            XCTAssertEqual(week["adductors"].setsText, "1.5 sets")
            XCTAssertEqual(snapshot.exerciseHistories.count, 1)
            let row = try tx.trainingProgram(id).program
            try tx.revise(.programs, row, stamp) { $0["deletedAt"] = stamp.time }
            let deleted = try tx.workoutHistory(dates).muscles
            XCTAssertEqual(deleted[deleted.start(at: now)].sets, 0)
            XCTAssertEqual(deleted.lastTrained("glutes", now: now), "not yet")
        }
    }
}
