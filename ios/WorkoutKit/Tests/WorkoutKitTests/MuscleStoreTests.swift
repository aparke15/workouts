import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct MuscleIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

extension WorkoutStoreTests {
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
