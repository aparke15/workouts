#if DEBUG
import XCTest
@testable import WorkoutDomain

final class ManualGoalTests: XCTestCase {
    private let press: RecordValue = [
        "id": "e:w4:s1", "exerciseId": "e", "programId": "p", "createdAt": 1, "updatedAt": 90,
        "week": 4, "setNumber": 1, "goalWeight": 50, "goalReps": 8,
        "override": ["weight": 60, "reps": 5, "propagate": false],
    ]

    private func changing(_ row: RecordValue, _ changes: RecordValue.Fields) -> RecordValue {
        .object((row.fields ?? [:]).merging(changes) { _, replacement in replacement })
    }

    func testEveryWriterMustBeUpgradedAndOnlyExplicitChoicesAdvanceTheClock() throws {
        for versions in [(1, 2, 2), (2, 1, 2), (2, 2, 1)] {
            XCTAssertThrowsError(try ManualGoals.rehearsal(web: versions.0, iphone: versions.1, server: versions.2))
        }
        let rules = try ManualGoals.rehearsal(web: 2, iphone: 2, server: 2)
        XCTAssertNil(try rules.clock(press))
        let manual = try rules.explicit(press, choice: press["override"], at: 20)
        XCTAssertEqual(try rules.clock(manual), 20)
        XCTAssertEqual(manual["updatedAt"], 90)
        let cleared = try rules.explicit(manual, choice: nil, at: 15)
        XCTAssertFalse(cleared.has("override"))
        XCTAssertEqual(try rules.clock(cleared), 21)
        let undone = try rules.explicit(cleared, choice: manual["override"], at: 15)
        XCTAssertEqual(try rules.clock(undone), 22)
        for bad: RecordValue in [.null, 0, -1, "20", .fraction(20.5), .integer(9_007_199_254_740_992)] {
            XCTAssertThrowsError(try rules.clock(changing(press, ["overrideAt": bad])))
        }
        XCTAssertThrowsError(try rules.explicit(changing(press, ["overrideAt": .integer(9_007_199_254_740_991)]),
                                                choice: nil, at: 30))
    }

    func testGeneratedRowAndManualSetOrClearWinIndependently() throws {
        let rules = try ManualGoals.rehearsal(web: 2, iphone: 2, server: 2)
        let local = changing(press, ["overrideAt": 10])
        let server = changing(press, ["goalWeight": 45, "updatedAt": 20])
        for choice: RecordValue? in [nil, ["weight": 80, "reps": 5, "propagate": true]] {
            let remote = try rules.explicit(server, choice: choice, at: 20)
            let expected = try rules.withChoice(local, from: remote)
            XCTAssertEqual(try rules.combine(local: local, remote: remote, keepLocalRow: true), .merged(expected))
            XCTAssertEqual(try rules.combine(local: remote, remote: local, keepLocalRow: false), .merged(expected))
            XCTAssertEqual(try rules.combine(local: press, remote: remote, keepLocalRow: true), .review)
            XCTAssertEqual(try rules.combine(local: local, remote: changing(remote, ["overrideAt": 10]),
                                             keepLocalRow: false), .review)
            for change: RecordValue.Fields in [["deletedAt": 30], ["createdAt": 30], ["exerciseId": "different"],
                                               ["id": "different"], ["programId": "different"], ["setNumber": 2], ["week": 3]] {
                let other = changing(remote, change)
                XCTAssertEqual(try rules.combine(local: local, remote: other, keepLocalRow: true), .merged(local))
                XCTAssertEqual(try rules.combine(local: local, remote: other, keepLocalRow: false), .merged(other))
            }
        }
    }
}
#endif
