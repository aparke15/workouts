import Foundation
import XCTest
@testable import WorkoutDomain

final class WeeklyProgressTests: XCTestCase {
    func testWebWeeklyProgressAcrossDSTAndWinnerChanges() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "weekly-progress", withExtension: "json"))
        let input = try RecordValue(json: Data(contentsOf: url))
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: try XCTUnwrap(input["zone"].text)))
        let live = Set(try XCTUnwrap(input["programs"].elements).filter { !$0.has("deletedAt") }.map(\.id))
        let weekly = WeeklyProgress(dates: LocalDates(calendar: calendar), live: live,
                                    workouts: try XCTUnwrap(input["workouts"].elements),
                                    completed: RepsHistory.completedLogs(try XCTUnwrap(input["logs"].elements), programs: live))
        let cases = try XCTUnwrap(input["cases"].elements)
        XCTAssertEqual(cases.count, 5)
        for item in cases {
            let now = Date(timeIntervalSince1970: try XCTUnwrap(item["now"].number) / 1000)
            let summary = weekly.summary(at: now)
            XCTAssertEqual(summary.streak, item["streak"].int)
            let expected = try XCTUnwrap(item["weeks"].elements)
            XCTAssertEqual(summary.weeks.count, 12)
            XCTAssertEqual(summary.weeks.count, expected.count)
            for (week, reference) in zip(summary.weeks, expected) {
                XCTAssertEqual(week.start.timeIntervalSince1970 * 1000, reference["start"].number)
                XCTAssertEqual(week.workouts, reference["workouts"].int)
                XCTAssertEqual(week.sets, reference["sets"].int)
                XCTAssertEqual(week.activeMs, reference["activeMs"].number)
            }
        }
        let spring = weekly.summary(at: Date(timeIntervalSince1970: 1772946000))
        XCTAssertEqual(spring.streak, 15)
        XCTAssertEqual(spring.weeks.last?.totals, "2 workouts · 2 sets · 1m")
    }

    func testWeeklyProgressRoundsOnlyAfterSummingAndHandlesEmptyWeeks() {
        let dates = LocalDates(calendar: Calendar(identifier: .gregorian))
        func current(_ durations: [Double]) -> String? {
            let rows: [RecordValue] = durations.map { ["programId": "p", "endedAt": 0, "activeMs": .numeric($0)] }
            return WeeklyProgress(dates: dates, live: ["p"], workouts: rows, completed: [])
                .summary(at: Date(timeIntervalSince1970: 0)).weeks.last?.totals
        }
        XCTAssertEqual(current([]), "0 workouts · 0 sets · 0m")
        XCTAssertEqual(current([29_999.99]), "1 workout · 0 sets · 0m")
        XCTAssertEqual(current([15_000, 15_000]), "2 workouts · 0 sets · 1m")
        XCTAssertEqual(current([3_569_999]), "1 workout · 0 sets · 59m")
        XCTAssertEqual(current([3_570_000]), "1 workout · 0 sets · 1h 0m")
        XCTAssertEqual(current([3_600_000, 300_000]), "2 workouts · 0 sets · 1h 5m")
    }
}
