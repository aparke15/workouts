import XCTest
@testable import WorkoutDomain

final class ProgramWeekTests: XCTestCase {
    func testWeekSummaryMatchesDayChecksWithHolesSkipsAndHiddenWork() {
        let days: [RecordValue] = [["id": "a"], ["id": "b"], ["id": "notes", "notes": "Walk"]]
        let exercises: [RecordValue] = [
            ["id": "press", "dayId": "a"], ["id": "run", "dayId": "b"],
            ["id": "hidden", "dayId": "removed"],
        ]
        let plans: [RecordValue] = [
            ["id": "s1", "week": 1, "exerciseId": "press"],
            ["id": "s2", "week": 1, "exerciseId": "run"],
            ["id": "s3", "week": 2, "exerciseId": "hidden"],
            ["id": "s4", "week": 3, "exerciseId": "run"],
            // Week 4 has no plans. A later week may already have logs.
            ["id": "s5", "week": 5, "exerciseId": "press"],
            ["id": "s6", "week": 6, "exerciseId": "run"],
        ]
        for mask in 0..<(1 << plans.count) {
            var logs = [RecordValue]()
            for (index, plan) in plans.enumerated() where mask & (1 << index) != 0 {
                logs.append(["setPlanId": plan["id"], "done": .bool(index.isMultiple(of: 2))])
            }
            let p = ProgramProgress(weeks: 5, days: days, exercises: exercises, plans: plans, logs: logs)
            var done = Set<Int>(), current: Int?
            for w in 1...p.weeks {
                let complete = days.allSatisfy { p.complete(day: $0.id, week: w) }
                if current == nil && (!plans.contains { $0["week"].int == w } || !complete) { current = w }
                if complete && days.contains(where: { !p.plansFor(day: $0.id, week: w).isEmpty }) { done.insert(w) }
            }
            XCTAssertEqual(p.currentWeek, current ?? p.weeks)
            XCTAssertEqual(p.completedWeeks, done)
        }
    }

    func testWeekSelectionBelongsToOneProgramAndReturnsToTheCurrentWeek() throws {
        func schedule(_ id: String, weeks: Int, logged: Int) -> TrainingProgram {
            let plans: [RecordValue] = (1...weeks).map { number in
                ["id": .string("set-\(number)"), "exerciseId": "squat", "week": .integer(Int64(number))]
            }
            let logs: [RecordValue] = plans.prefix(logged).map { plan in
                ["id": plan["id"], "setPlanId": plan["id"], "exerciseId": "squat", "done": true]
            }
            return TrainingProgram(program: ["id": .string(id), "weeks": .integer(Int64(weeks))],
                                   days: [["id": "lift"]], exercises: [["id": "squat", "dayId": "lift"]],
                                   plans: plans, logs: logs)
        }
        let long = schedule("primary", weeks: 104, logged: 100)
        XCTAssertEqual(long.progress.currentWeek, 101)
        XCTAssertEqual(long.progress.completedWeeks, Set(1...100))
        XCTAssertNil(WeekSelection(101, in: long))
        let future = try XCTUnwrap(WeekSelection(104, in: long))
        XCTAssertTrue(future.applies(to: long))
        XCTAssertFalse(future.applies(to: schedule("secondary", weeks: 104, logged: 100)))
        XCTAssertFalse(future.applies(to: schedule("primary", weeks: 103, logged: 100)))
        XCTAssertFalse(future.applies(to: schedule("primary", weeks: 104, logged: 103)))
        let finished = schedule("primary", weeks: 104, logged: 104)
        XCTAssertEqual(finished.progress.currentWeek, 104)
        XCTAssertEqual(finished.progress.completedWeeks, Set(1...104))
        XCTAssertNil(WeekSelection(104, in: finished))
        XCTAssertTrue(try XCTUnwrap(WeekSelection(1, in: finished)).applies(to: long))
    }
}
