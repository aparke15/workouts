import Foundation
import XCTest
import WorkoutDomain

final class WorkoutStartTests: XCTestCase {
    func testUsesInjectedIDClockAndLocalDay() throws {
        struct FixedClock: WorkoutClock {
            let now = Date(timeIntervalSince1970: 1_800)
        }
        struct FixedIDs: IDSource {
            func nextID() -> String { "workout-1" }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -5 * 3600))
        let start = WorkoutStart(clock: FixedClock(), calendar: calendar, ids: FixedIDs())

        XCTAssertEqual(start.id, "workout-1")
        XCTAssertEqual(start.startedAt, Date(timeIntervalSince1970: 1_800))
        XCTAssertEqual(start.startOfDay, Date(timeIntervalSince1970: -19 * 3600))
    }
}
