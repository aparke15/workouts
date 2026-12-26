import Foundation
import XCTest
@testable import WorkoutDomain

final class DeviceCopyHistoryTests: XCTestCase {
    func testOnlyCompletePrefixesLinkRecordsAndOriginsKeepTheirUTF16Identity() {
        for id: RecordKey in ["plain", "devcopy-token", "devcopy--a", "x-devcopy-token-a"] {
            XCTAssertEqual(DeviceCopy(id).origin, id)
            XCTAssertEqual(DeviceCopy(id).depth, 0)
        }
        let nested = DeviceCopy("devcopy-x-devcopy-y-a-b")
        XCTAssertEqual(nested.origin, "a-b")
        XCTAssertEqual(nested.depth, 2)
        let rows: [RecordValue] = [
            ["id": "devcopy-a-\u{e9}"], ["id": "e\u{301}"], ["id": "devcopy-b-e\u{301}"]
        ]
        XCTAssertEqual(DeviceCopy.countedOnce(rows), [rows[0], rows[1]])
    }

    func testKeptProgramsMatchWebProgressAndCalendar() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "device-copy", withExtension: "json"))
        let input = try RecordValue(json: Data(contentsOf: url))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: try XCTUnwrap(input["zone"].text)))
        let dates = LocalDates(calendar: calendar)
        let now = Date(timeIntervalSince1970: try XCTUnwrap(input["now"].number) / 1000)
        let samples = try XCTUnwrap(input["cases"].elements)
        XCTAssertEqual(samples.count, 12)
        for sample in samples {
            let name = try XCTUnwrap(sample["name"].text)
            let programs = try XCTUnwrap(sample["programs"].elements)
            let live = Set(programs.filter { !$0.has("deletedAt") }.map(\.id))
            let workouts = try XCTUnwrap(sample["workouts"].elements)
            let logs = try XCTUnwrap(sample["logs"].elements)
            let completed = RepsHistory.completedLogs(logs, programs: live)
            XCTAssertEqual(.array(completed.map { $0["id"] }), sample["completed"], name)
            let weekly = WeeklyProgress(dates: dates, live: live, workouts: workouts, completed: completed)
            let week = try XCTUnwrap(weekly.summary(at: now).weeks.last)
            XCTAssertEqual(week.workouts, sample["totals"]["workouts"].int, name)
            XCTAssertEqual(week.sets, sample["totals"]["sets"].int, name)
            XCTAssertEqual(week.activeMs, sample["totals"]["activeMs"].number, name)
            let days = dates.trainingByDay(
                programs: programs, days: try XCTUnwrap(sample["days"].elements),
                exercises: try XCTUnwrap(sample["exercises"].elements), workouts: workouts, logs: logs
            )
            let actual: [RecordValue] = days.map { ["day": .string($0.0), "entries": .array($0.1)] }
            XCTAssertEqual(.array(actual), sample["calendar"], name)
        }
    }
}
