import Foundation
import XCTest
@testable import WorkoutDomain

final class DeviceCopyHistoryTests: XCTestCase {
    func testCopyNamesAndIDsUseWebLimitsAndOnlyReplaceTheFinalDate() {
        let name: RecordKey = "Lifts (device copy 2025-01-01)"
        XCTAssertEqual(DeviceCopy.name(name, day: "2026-12-28"), "Lifts (device copy 2026-12-28)")
        XCTAssertEqual(DeviceCopy.name("Lifts (device copy yesterday)", day: "2026-12-28"),
                       "Lifts (device copy yesterday) (device copy 2026-12-28)")
        let long = RecordKey(String(repeating: "🏋️", count: 100))
        XCTAssertEqual(DeviceCopy.name(long, day: "2026-12-28").units.count, Limits.name)
        let nested = RecordKey(String(repeating: "devcopy-abc-", count: 7) + "origin")
        XCTAssertEqual(DeviceCopy.copiedID(nested, fresh: "123456-abcdef"), "devcopy-123456abcd-origin")
        XCTAssertEqual(DeviceCopy.copiedID(long, fresh: "fresh"), "fresh")
    }

    func testDeviceCopyUsesAccountWinnerAndRewritesAllReferences() throws {
        struct IDs: IDSource { func nextID() -> String { "a-b" } }
        let file: RecordValue = [
            "program": ["id": "p", "draft": true, "createdAt": 1, "updatedAt": 2],
            "days": .array([["id": "d", "updatedAt": 2]]),
            "exercises": .array([["id": "e", "dayId": "d", "swapOf": "x", "updatedAt": 3],
                                 ["id": "x", "dayId": "d", "replacedById": "e", "updatedAt": 3]]),
            "setPlans": .array([["id": "old", "exerciseId": "e", "week": 1, "setNumber": 1, "deletedAt": 3, "updatedAt": 3],
                                ["id": "plan", "exerciseId": "e", "week": 1, "setNumber": 1, "updatedAt": 4,
                                 "override": ["weight": 80, "propagate": true], "overrideAt": 3]]),
            "setLogs": .array([["id": "mine", "setPlanId": "plan", "exerciseId": "e", "updatedAt": 5]]),
            "exerciseNotes": .array([["id": "n", "exerciseId": "e", "week": 1, "updatedAt": 6]]),
            "noteReplies": .array([["id": "r", "exerciseId": "e", "week": 1, "updatedAt": 7]]),
            "workouts": .array([["id": "w", "dayId": "d", "updatedAt": 8]])
        ]
        let server: [RecordValue] = [
            ["id": "b", "setPlanId": "plan", "programId": "p", "updatedAt": 10],
            ["id": "a", "setPlanId": "plan", "programId": "p", "updatedAt": 10],
            ["id": "c", "setPlanId": "plan", "programId": "p", "updatedAt": 11, "deletedAt": 11],
            ["id": "d", "setPlanId": "plan", "programId": "other", "updatedAt": 12]
        ]
        let copy = DeviceCopy.remap(file, name: "Mine", serverLogs: server, now: 100, ids: IDs())
        XCTAssertEqual(copy["program"]["id"], "devcopy-ab-p")
        XCTAssertEqual(copy["program"]["createdAt"], 100)
        XCTAssertEqual(copy["program"]["updatedAt"], 100)
        XCTAssertFalse(copy["program"].has("draft"))
        for kind in ProgramImport.exported where kind != .programs {
            let key = kind.rawValue
            let original = try XCTUnwrap(file[key].elements)
            let result = try XCTUnwrap(copy[key].elements)
            XCTAssertEqual(result.map { $0["updatedAt"] }, original.map { $0["updatedAt"] })
            XCTAssertTrue(result.allSatisfy { $0["programId"] == "devcopy-ab-p" })
        }
        XCTAssertEqual(copy["exercises"].elements?.first?["swapOf"], "devcopy-ab-x")
        XCTAssertEqual(copy["exercises"].elements?.last?["replacedById"], "devcopy-ab-e")
        XCTAssertEqual(copy["setPlans"].elements?.last?.id, "devcopy-ab-e:w1:s1")
        XCTAssertEqual(copy["setPlans"].elements?.last?["override"], ["weight": 80, "propagate": true])
        XCTAssertEqual(copy["setPlans"].elements?.last?["overrideAt"], 3, "a goal keeps the time it was chosen")
        XCTAssertEqual(copy["setPlans"].elements?.first?["deletedAt"], 3)
        XCTAssertEqual(copy["exerciseNotes"].elements?.first?.id, "devcopy-ab-e:w1:note")
        XCTAssertEqual(copy["noteReplies"].elements?.first?.id, "devcopy-ab-e:w1:reply")
        let log = try XCTUnwrap(copy["setLogs"].elements?.first)
        XCTAssertEqual(log.id, "devcopy-ab-b")
        XCTAssertEqual(log["setPlanId"], "devcopy-ab-e:w1:s1")
        XCTAssertEqual(copy["workouts"].elements?.first?["dayId"], "devcopy-ab-d")
    }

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
