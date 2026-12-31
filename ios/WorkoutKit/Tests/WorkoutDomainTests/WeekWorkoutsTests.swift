import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

/// The Workout tab's week reads less than the calendar and must agree with it.
final class WeekWorkoutsTests: XCTestCase {
    private func store() throws -> WorkoutStore {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return try WorkoutStore(url: dir.appending(path: "week.sqlite"))
    }

    private static let whole: [RecordKind: RecordValue] = [
        .programs: ["weeks": 4, "isTemplate": false, "updatedAt": 1],
        .days: ["programId": "p", "type": "strength", "order": 0, "updatedAt": 1],
        .exercises: ["programId": "p", "order": 0, "activeFromWeek": 1, "name": "Row", "metric": "weight_reps",
                     "defaultSets": 1, "repRange": "8-12", "startWeight": 20, "restSeconds": 60, "weekSetCounts": [:],
                     "updatedAt": 1, "progression": ["type": "double_progression", "unit": "kg", "increment": 2]],
    ]

    private func dates(_ zone: String) throws -> LocalDates {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return LocalDates(calendar: calendar)
    }

    private func matchesCalendar(_ store: WorkoutStore, at now: Int64, _ dates: LocalDates, _ name: String = "") async throws -> [Int] {
        let (week, history) = try await store.command(in: .local) {
            (try $0.weekWorkouts(at: now, dates), try $0.workoutHistory(dates))
        }
        let calendar = Dictionary(uniqueKeysWithValues: history.days.map { ($0.0, $0.1.count) })
        XCTAssertEqual(week, dates.week(from: dates.weekStart(now)).map { calendar[dates.dayKey($0)] ?? 0 }, name)
        return week
    }

    /// Kept programs hold copies of the same training, in every arrangement the web counts.
    func testKeptProgramsCountOnceAsOnTheCalendar() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "device-copy", withExtension: "json"))
        let input = try RecordValue(json: Data(contentsOf: url))
        let dates = try dates(XCTUnwrap(input["zone"].text)), now = Int64(try XCTUnwrap(input["now"].number))
        var trained = 0
        for sample in try XCTUnwrap(input["cases"].elements) {
            let store = try store()
            try await store.command(in: .local) { tx in
                for (kind, key) in [(RecordKind.programs, "programs"), (.days, "days"), (.exercises, "exercises"),
                                    (.workouts, "workouts"), (.setLogs, "logs")] {
                    for row in sample[key].elements ?? [] {
                        // The fixture has only what the calendar reads. Records need the rest.
                        let whole = Self.whole[kind]?.fields?.merging(row.fields ?? [:]) { _, given in given }
                        try tx.insert(kind, whole.map(RecordValue.object) ?? row)
                    }
                }
            }
            for at in [now, now - 7 * 86_400_000] {
                trained += try await matchesCalendar(store, at: at, dates, sample["name"].text ?? "").reduce(0, +)
            }
        }
        XCTAssertGreaterThan(trained, 0)
    }

    /// Loose sets on both sides of the week's start, which follows a clock change.
    func testTheWeekStartsOnSundayAtLocalMidnight() async throws {
        let dates = try dates("America/New_York")
        // Clocks go forward on Sunday 2027-03-14.
        let sunday = try XCTUnwrap(dates.fromLocalInput("2027-03-14T00:00"))
        let store = try store()
        let times = [sunday - 1, sunday, try XCTUnwrap(dates.fromLocalInput("2027-03-15T00:00")),
                     try XCTUnwrap(dates.fromLocalInput("2027-03-20T23:59"))]
        try await store.command(in: .local) { tx in
            for (kind, own) in [(RecordKind.programs, ["id": "p", "name": "Base"]), (.days, ["id": "d", "name": "A"]),
                                (.exercises, ["id": "e", "dayId": "d"])] as [(RecordKind, RecordValue.Fields)] {
                try tx.insert(kind, .object(XCTUnwrap(Self.whole[kind]?.fields).merging(own) { _, given in given }))
            }
            for (i, at) in times.enumerated() {
                try tx.insert(.setLogs, [
                    "id": .string("l\(i)"), "programId": "p", "exerciseId": "e", "setPlanId": .string("s\(i)"),
                    "week": .integer(Int64(i + 1)), "setNumber": 1, "done": true, "actualReps": 8, "actualWeight": 20,
                    "date": .integer(at), "updatedAt": 1])
            }
        }
        for now in [sunday, times[3]] {
            let week = try await matchesCalendar(store, at: now, dates)
            XCTAssertEqual(week, [1, 1, 0, 0, 0, 0, 1])
        }
        let before = try await matchesCalendar(store, at: sunday - 1, dates)
        XCTAssertEqual(before, [0, 0, 0, 0, 0, 0, 1])
    }
}
