import XCTest
@testable import WorkoutDomain

final class RestTests: XCTestCase {
    func testRestDecisionsForUnevenRoundsDropsSkipsAndEdits() {
        let day: [JSON] = [
            ["id": "a", "name": "A", "restSeconds": 45, "supersetId": "s", "metric": "weight_reps", "lastSet": "drop"],
            ["id": "b", "name": "B", "restSeconds": 120, "supersetId": "s"],
            ["id": "c", "name": "C", "restSeconds": 0, "supersetId": "s"],
            ["id": "d", "name": "D", "restSeconds": 0],
            ["id": "e", "name": "E", "restSeconds": 30, "supersetId": "s", "metric": "weight_reps", "lastSet": "drop"],
        ]
        let plans: [JSON] = [
            ["id": "a1", "exerciseId": "a", "setNumber": 1],
            ["id": "b1", "exerciseId": "b", "setNumber": 1],
            ["id": "c1", "exerciseId": "c", "setNumber": 1],
            ["id": "a2", "exerciseId": "a", "setNumber": 2],
            ["id": "c2", "exerciseId": "c", "setNumber": 2],
            ["id": "d1", "exerciseId": "d", "setNumber": 1],
            ["id": "e1", "exerciseId": "e", "setNumber": 1],
            ["id": "e2", "exerciseId": "e", "setNumber": 2],
        ]
        let old = WorkoutRest(sequence: 1, deadline: 50_000, label: "previous")
        func rest(_ index: Int, done: Bool = true, edit: Bool = false) -> WorkoutRest? {
            let logged = Set(plans.prefix(index + (edit ? 1 : 0)).map(\.id))
            let result = Supersets.afterSet(day: day, plans: plans, logged: logged, plan: plans[index], done: done)
            return WorkoutRest.after(result["rest"], replacing: old, at: 1000, sequence: 2)
        }
        let round = WorkoutRest(sequence: 2, deadline: 121_000, label: "A + B + C")
        XCTAssertNil(rest(0))
        XCTAssertNil(rest(1))
        XCTAssertEqual(rest(2), round)
        XCTAssertEqual(rest(2, done: false), round)
        XCTAssertNil(rest(3))
        XCTAssertEqual(rest(4), round)
        XCTAssertNil(rest(5))
        XCTAssertNil(rest(6))
        XCTAssertNil(rest(7))
        XCTAssertEqual(rest(7, edit: true), old)
        XCTAssertTrue(old.resumed(from: 50_000, at: 60_000).isExpired)
    }
}

extension RestTests {
    func testReconcileOneAlertOnRelaunchPauseDenialReplacementAndExpiry() {
        let rest = WorkoutRest(sequence: 3, deadline: 90_000, label: "Row")
        func action(_ rest: WorkoutRest?, _ now: Int64, _ pending: String?, allowed: Bool = true) -> RestAlertAction {
            .reconcile(rest: rest, at: now, authorized: allowed, pending: pending)
        }
        XCTAssertEqual(action(rest, 10_000, nil), .schedule(key: "3-90000", afterMs: 80_000))
        XCTAssertEqual(action(rest, 40_000, "3-90000"), .keep)
        XCTAssertEqual(action(rest, 40_000, nil, allowed: false), .keep)
        XCTAssertEqual(action(rest, 40_000, "3-90000", allowed: false), .cancel)
        XCTAssertEqual(action(nil, 40_000, "3-90000"), .cancel)
        let resumed = rest.resumed(from: 60_000, at: 180_000)
        XCTAssertEqual(action(resumed, 180_000, "3-90000"), .schedule(key: "3-210000", afterMs: 30_000))
        XCTAssertEqual(action(resumed, 210_000, "3-210000"), .cancel)
        XCTAssertEqual(action(resumed, 220_000, nil), .keep)
    }
}
