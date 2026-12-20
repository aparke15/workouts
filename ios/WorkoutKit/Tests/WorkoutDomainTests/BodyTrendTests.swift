import Foundation
import WorkoutDomain
import WorkoutStore
import XCTest

private struct UnusedBodyIDs: IDSource {
    func nextID() -> String { fatalError("Body entries use day IDs") }
}

final class BodyTrendTests: XCTestCase {
    func testLegacyWeighInsHaveOneChartStopPerDay() throws {
        let days = try BodyDay(zone: XCTUnwrap(TimeZone(identifier: "America/New_York")))
        let trend = BodyTrend(rows: [
            ["id": "a", "date": "2026-01-01", "weight": 70, "unit": "kg"],
            ["id": "b", "date": "2026-01-02", "weight": 72, "unit": "kg"],
            ["id": "alias", "date": "2026-01-02", "weight": 74, "unit": "kg"]
        ], unit: "kg", days: days)
        XCTAssertEqual(trend.weighed.count, 3)
        XCTAssertEqual(trend.chartPoints.map(\.day), ["2026-01-01", "2026-01-02"])
        XCTAssertEqual(trend.chartPoints.map(\.average), [70, 72])
    }

    func testBodyDayAcrossMidnight() throws {
        let days = try BodyDay(zone: XCTUnwrap(TimeZone(identifier: "America/New_York")))
        let start = try XCTUnwrap(days.start("2026-03-08"))
        XCTAssertEqual(days.key(start.addingTimeInterval(-1)), "2026-03-07")
        XCTAssertEqual(days.key(start.addingTimeInterval(23 * 3600)), "2026-03-09")
        XCTAssertNil(days.start("2026-02-29"))
        XCTAssertNil(days.start("2026-3-8"))
        let trend = BodyTrend(rows: [["date": "2026-01-01", "weight": 80, "unit": "lb", "deletedAt": 1],
                                     ["date": "2026-01-02", "bodyFat": 15]], unit: "lb", days: days)
        XCTAssertTrue(trend.weighed.isEmpty)
        XCTAssertEqual(trend.fat?.value, 15)
        XCTAssertNil(trend.change)
    }

    func testBodyWebJournalAndTrendsAcrossBothDSTChanges() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "body-progress", withExtension: "json"))
        let input = try RecordValue(json: Data(contentsOf: url))
        let days = try BodyDay(zone: XCTUnwrap(TimeZone(identifier: try XCTUnwrap(input["zone"].text))))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try WorkoutStore(url: directory.appending(path: "test.sqlite"))
        let now = TrainingWrite(at: 1_800_000_000_000, ids: UnusedBodyIDs())
        var actions = try XCTUnwrap(input["writes"].elements).map { row in
            try BodyAction.save(day: XCTUnwrap(row["date"].text), weight: row["weight"].number,
                                bodyFat: row["bodyFat"].number, unit: XCTUnwrap(row["unit"].text))
        }
        actions.append(.delete(RecordKey(try XCTUnwrap(input["deleted"].text))))
        for action in actions {
            try await store.command(in: .local) { tx in
                _ = try tx.changeBody(action, reviewing: tx.bodyJournal(), days: days, now)
            }
        }
        let journal = try await store.command(in: .local) { try $0.bodyJournal() }
        for item in try XCTUnwrap(input["cases"].elements) {
            let actual = try journal.trend(in: XCTUnwrap(item["unit"].text), days: days)
            let points = try XCTUnwrap(item["points"].elements)
            XCTAssertEqual(journal.entries.count, points.count)
            let weighed = points.filter { $0.has("weight") }
            XCTAssertEqual(actual.weighed.count, weighed.count)
            for (point, expected) in zip(actual.weighed, weighed) {
                XCTAssertEqual(point.date.timeIntervalSince1970 * 1000, expected["at"].number)
                XCTAssertEqual(point.day, expected["date"].text)
                XCTAssertEqual(point.weight, expected["weight"].number)
                XCTAssertEqual(point.average, expected["average"].number)
            }
            XCTAssertEqual(actual.change, item["change"].number)
            XCTAssertEqual(actual.fat?.value, points.last?["bodyFat"].number)
            XCTAssertEqual(actual.fat?.date.timeIntervalSince1970, points.last?["at"].number.map { $0 / 1000 })
        }
    }
}
