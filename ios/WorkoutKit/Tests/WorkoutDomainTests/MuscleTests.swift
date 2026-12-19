import Foundation
import XCTest
@testable import WorkoutDomain

final class MuscleTests: XCTestCase {
    func testMuscleWebReference() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "muscle-week", withExtension: "json"))
        let input = try RecordValue(json: Data(contentsOf: url))
        let live = Set(try XCTUnwrap(input["programs"].elements).filter { !$0.has("deletedAt") }.map(\.id))
        let winners = RepsHistory.completedLogs(try XCTUnwrap(input["logs"].elements), programs: live)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let history = MuscleHistory(dates: LocalDates(calendar: calendar),
                                    exercises: try XCTUnwrap(input["exercises"].elements), completed: winners)
        let now = Date(timeIntervalSince1970: try XCTUnwrap(input["date"].number) / 1000)
        let week = history[history.start(at: now)]
        let expected = input["expected"], totals = expected["week"]
        XCTAssertEqual(week.sets, totals["sets"].int)
        XCTAssertEqual(week.exercises, totals["exercises"].int)
        XCTAssertEqual(week.unknown, totals["unknown"]["sets"].int)
        XCTAssertEqual(week.unknownNames, totals["unknown"]["names"].elements?.compactMap(\.text))
        XCTAssertEqual(week.stretches, totals["stretches"].int)
        XCTAssertEqual(week.ranked, totals["muscles"].elements?.compactMap { $0["muscle"].text })
        XCTAssertEqual(week.headline(when: "this week").lowercased(), expected["top"].text)
        let heat = try XCTUnwrap(expected["heat"].elements)
        XCTAssertEqual(heat.count, 19)
        for row in heat {
            let name = try XCTUnwrap(row["muscle"].text)
            XCTAssertEqual(week[name].sets, row["sets"].number, name)
            XCTAssertEqual(week[name].band, row["band"].int, name)
            XCTAssertEqual(week[name].exercises, row["exercises"].elements?.compactMap(\.text), name)
            XCTAssertEqual(history.lastTrained(name, now: now), row["last"].text, name)
        }
    }

    func testHalfSetBoundariesAndWeeksWithoutCredit() {
        func week(_ name: String, times: Int = 1) -> MuscleHistory.Week {
            let date = Date(timeIntervalSince1970: 0)
            let history = MuscleHistory(dates: LocalDates(calendar: Calendar(identifier: .gregorian)),
                exercises: [["id": "e", "name": .stringUnits(RecordKey(name))]],
                completed: Array(repeating: ["exerciseId": "e", "date": 0], count: times))
            return history[history.start(at: date)]
        }
        for (count, expected) in [(0, 0), (1, 1), (7, 1), (8, 2), (19, 2), (20, 3)] {
            let row = week("jump rope", times: count)["calves"]
            XCTAssertEqual(row.sets, Double(count) / 2)
            XCTAssertEqual(row.band, expected)
        }
        XCTAssertEqual(week("jumping jacks").headline(when: "this week"), "Only cardio this week. No muscle credit.")
        XCTAssertEqual(week("90/90 hold").headline(when: "this week"), "Only stretches this week. No muscle credit.")
        let unknown = week("  My   custom move ", times: 2)
        XCTAssertEqual(unknown.unknown, 2)
        XCTAssertEqual(unknown.unknownNames, ["My custom move"])
        XCTAssertTrue(unknown.ranked.isEmpty)
    }

    func testMuscleWeekRolloverAndLocalDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        calendar.firstWeekday = 2
        let dates = LocalDates(calendar: calendar)
        let saturday = try XCTUnwrap(dates.fromLocalInput("2026-03-07T23:59"))
        let sunday = try XCTUnwrap(dates.fromLocalInput("2026-03-08T00:00"))
        let history = MuscleHistory(dates: dates, exercises: [["id": "s", "name": "squat"]],
            completed: [["date": .integer(saturday), "exerciseId": "s"]])
        let now = dates.date(sunday)
        XCTAssertEqual(history[history.start(at: now)].sets, 0)
        XCTAssertEqual(history[history.start(at: now, back: 1)]["quads"].sets, 1)
        XCTAssertEqual(history.lastTrained("quads", now: now), "yesterday")
        XCTAssertEqual(history.lastTrained("quads", now: now.addingTimeInterval(23 * 3600)), "2 days ago")
        XCTAssertEqual(history.lastTrained("quads", now: dates.date(saturday - 100)), "today")
    }
}
