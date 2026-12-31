import Foundation
import XCTest
@testable import WorkoutDomain

/// Synthetic observations only. The web replay consumes the inputs separately,
/// computing all series and record dates with src/domain/stats.ts.
final class ExerciseProgressTests: XCTestCase {
    private let programs: [RecordValue] = [
        ["id": "a", "name": "First", "isTemplate": false],
        ["id": "b", "name": "Second", "isTemplate": false],
        ["id": "t", "name": "Template", "isTemplate": true],
        ["id": "x", "name": "Gone", "isTemplate": false, "deletedAt": 500]
    ]

    private let exercises: [RecordValue] = [
        ["id": "a", "programId": "a", "name": "squat", "metric": "weight_reps",
         "progression": ["unit": "lb"], "updatedAt": 1, "deletedAt": 2],
        ["id": "b", "programId": "b", "name": " Back  Squat ", "metric": "weight_reps",
         "progression": ["unit": "kg"], "updatedAt": 3],
        ["id": "c", "programId": "a", "name": "Press", "metric": "weight_reps",
         "progression": ["unit": "kg"], "updatedAt": 4],
        ["id": "d", "programId": "b", "name": "press", "metric": "reps_only",
         "progression": ["unit": "kg"], "updatedAt": 5, "perSide": ["amount": true]],
        ["id": "e", "programId": "b", "name": "Hold", "metric": "time",
         "progression": ["unit": "kg"], "updatedAt": 6],
        ["id": "f", "programId": "b", "name": "AMRAP", "metric": "interval",
         "progression": ["unit": "kg"], "updatedAt": 7],
        ["id": "g", "programId": "b", "name": "Warm", "metric": "reps_only",
         "progression": ["unit": "kg"], "updatedAt": 8],
        ["id": "t", "programId": "t", "name": "Back squat", "metric": "weight_reps",
         "progression": ["unit": "lb"], "updatedAt": 99],
        ["id": "x", "programId": "x", "name": "Old", "metric": "weight_reps",
         "progression": ["unit": "lb"], "updatedAt": 100]
    ]

    private var logs: [RecordValue] {
        var rows = [RecordValue]()
        func add(_ ex: String, _ week: Int, _ date: Int64, _ values: RecordValue) {
            var fields = values.fields!
            let id = String(format: "l%02d", rows.count)
            fields["id"] = .string(id)
            fields["exerciseId"] = .string(ex)
            fields["programId"] = exercises.first { $0["id"].text == ex }!["programId"]
            fields["date"] = .integer(date)
            fields["week"] = .integer(Int64(week))
            fields["setPlanId"] = fields["setPlanId"] ?? .string("plan-" + id)
            fields["done"] = fields["done"] ?? true
            fields["updatedAt"] = 200
            rows.append(.object(fields))
        }
        add("a", 1, 100, ["actualWeight": 220, "actualReps": 5])
        add("b", 1, 201, ["actualWeight": 100, "actualReps": 1])
        add("b", 1, 200, ["actualWeight": 300, "actualReps": 10, "type": "warmup"])
        add("b", 1, 202, ["actualWeight": 95, "actualReps": 12, "type": "drop"])
        add("b", 2, 300, ["actualWeight": 100, "actualReps": 13, "type": "amrap"])
        add("b", 3, 300, ["actualWeight": 100, "actualReps": 13])
        add("b", 4, 400, ["actualWeight": 222, "actualReps": 1, "setPlanId": "duplicate"])
        add("b", 4, 410, ["done": false, "setPlanId": "duplicate"])
        add("c", 1, 500, ["actualWeight": 30, "actualReps": 8])
        add("d", 1, 600, ["actualReps": 9])
        add("e", 1, 700, ["actualTime": 95])
        add("e", 2, 800, ["actualTime": 95])
        add("f", 1, 900, ["actualRounds": 3, "actualReps": 7, "actualTime": 30])
        add("f", 2, 1000, ["actualRounds": 3, "actualReps": 8, "actualTime": 20])
        add("f", 3, 1100, ["actualReps": 4, "actualTime": 45])
        add("g", 1, 1200, ["actualReps": 15, "type": "warmup"])
        add("t", 1, 1300, ["actualWeight": 400, "actualReps": 2])
        add("x", 1, 1400, ["actualWeight": 400, "actualReps": 2])
        add("b", 1, 99, ["actualWeight": 900, "actualReps": 5, "deletedAt": 199])
        return rows
    }

    private var histories: [RepsHistory] {
        let live = Dictionary(uniqueKeysWithValues: programs.filter { !$0.has("deletedAt") }.map { ($0.id, $0) })
        return RepsHistory.histories(live: live, exercises: exercises,
                                     winners: RepsHistory.completedLogs(logs, programs: Set(live.keys)))
    }

    func testWeightedChartConvertsBeforeRankingAndPreservesDuplicateDates() throws {
        let history = try XCTUnwrap(histories.first { $0.id == "back squat" })
        XCTAssertEqual(history.unit, "kg")
        XCTAssertEqual(history.name, "Back  Squat")
        XCTAssertEqual(history.measures, [.estimatedMax, .top, .volume, .reps])
        XCTAssertEqual(history.points(.estimatedMax).map(\.value), [116.4, 133])
        XCTAssertEqual(history.points(.top).map(\.value), [99.8, 100, 100, 100])
        XCTAssertEqual(history.points(.volume).map(\.value), [499, 1240, 1300, 1300])
        XCTAssertEqual(history.points(.reps).map(\.value), [5, 12, 13, 13])
        XCTAssertEqual(history.points(.top).map(\.session.date), [100, 200, 300, 300])
        XCTAssertEqual(Set(history.points(.top).map(\.id)).count, 4)
        XCTAssertEqual(history.record(.top)?.extra, 13)
        XCTAssertEqual(history.record(.top)?.session.week, 2)
        XCTAssertEqual(history.record(.volume)?.session.week, 2)
        XCTAssertEqual(history.record(.estimatedMax)?.session.date, 200)
        XCTAssertEqual(history.sessions[2].workCount, 2)
        XCTAssertEqual(history.sessions[2].logs.count, 3)
        XCTAssertEqual(RepsHistory.Load(weight: 125, reps: 1).estimatedMax, 125)
        XCTAssertNil(RepsHistory.Load(weight: 0, reps: 10).estimatedMax)
        XCTAssertNil(RepsHistory.Load(weight: 20, reps: 0).estimatedMax)
        XCTAssertNil(RepsHistory.Load(weight: 125, reps: 13).estimatedMax)
    }

    func testExerciseSearchAliasesMixedMetricsFiltersAndMissingValues() throws {
        XCTAssertEqual(histories.map(\.id), ["warm", "amrap", "hold", "press", "back squat"])
        for query in ["  back   SQU", "barbell back squat", "squat"] {
            XCTAssertEqual(RepsHistory.search(histories, query: query).map(\.id), ["back squat"])
        }
        XCTAssertTrue(RepsHistory.search(histories, query: "front squat").isEmpty)
        let press = try XCTUnwrap(RepsHistory.search(histories, query: "press").first)
        XCTAssertTrue(press.mixed)
        XCTAssertEqual(press.measures.first, .reps)
        XCTAssertTrue(press.measures.contains(.estimatedMax))
        XCTAssertEqual(press.record(.reps)?.session.perSide, true)
        let filtered = RepsHistory.search(histories, query: "", metric: .weighted, since: 300)
        XCTAssertEqual(filtered.map(\.id), ["press", "back squat"])
        XCTAssertEqual(filtered.map(\.sessions.count), [1, 2])
        XCTAssertEqual(filtered.first?.record(.reps)?.value, 8)
        XCTAssertNil(filtered.last?.record(.estimatedMax))
        XCTAssertEqual(filtered.last?.measures.first, .top)
        XCTAssertEqual(histories.first?.measures, [])
        XCTAssertEqual(histories.first?.records.count, 0)
        XCTAssertEqual(histories.first { $0.id == "hold" }?.record(.time)?.session.date, 700)
        let dates = LocalDates(calendar: .current)
        let recent = RepsHistory.activity(histories, at: 1300, dates: dates)
        XCTAssertEqual(recent.days, 1)
        XCTAssertEqual(recent.last, 1100)
        XCTAssertEqual(RepsHistory.activity(histories, at: 29 * 86400000, dates: dates).days, 0)
    }

    func testIntervalsKeepExtraRepsPairedAndExcludeTimeFromRecords() throws {
        let history = try XCTUnwrap(histories.first { $0.id == "amrap" })
        XCTAssertEqual(history.measures, [.rounds, .reps, .time])
        XCTAssertEqual(history.records.map(\.measure), [.reps, .rounds])
        XCTAssertEqual(history.record(.rounds)?.extra, 8)
        XCTAssertEqual(history.record(.rounds)?.session.date, 1000)
        XCTAssertEqual(history.record(.reps)?.value, 4)
        XCTAssertEqual(history.points(.time).map(\.value), [30, 20, 45])
        let interval = exercises[5]
        XCTAssertEqual(history.achievements(for: ["done": true, "actualRounds": 3, "actualReps": 9], exercise: interval), [.rounds])
        XCTAssertEqual(history.achievements(for: ["done": true, "actualRounds": 3, "actualReps": 8], exercise: interval), [])
        XCTAssertEqual(history.achievements(for: ["done": true, "actualReps": 5], exercise: interval), [.reps])
    }

    func testMoreRepsOfAJumpIsNotARecord() throws {
        func records(_ history: String, _ exercise: Int, as name: String, _ log: RecordValue) throws -> [ExerciseMeasure] {
            var fields = try XCTUnwrap(exercises[exercise].fields)
            fields["name"] = .string(name)
            return try XCTUnwrap(histories.first { $0.id.string == history }).achievements(for: log, exercise: .object(fields))
        }
        let reps: RecordValue = ["done": true, "actualReps": 50]
        XCTAssertEqual(try records("press", 3, as: "press", reps), [.reps])
        XCTAssertEqual(try records("press", 3, as: "Box jump", reps), [])
        // More weight still is.
        let load: RecordValue = ["done": true, "actualWeight": 900, "actualReps": 5]
        XCTAssertEqual(try records("back squat", 1, as: "back squat", load), [.top, .estimatedMax])
        XCTAssertEqual(try records("back squat", 1, as: "trap bar jump", load), [.top])
    }

    func testExerciseScaleUsesRoundTicksAndHandlesFlatAndTinySeries() {
        XCTAssertEqual(ExerciseScale(low: 95, high: 114).ticks, [90, 100, 110, 120])
        XCTAssertEqual(ExerciseScale(low: 100, high: 100).ticks, [90, 100, 110])
        for (low, high) in [(0.0, 0.0), (0.001, 0.001002), (11.2, 11.3), (1.0, 9999999.0)] {
            let scale = ExerciseScale(low: low, high: high)
            XCTAssertLessThanOrEqual(scale.lower, low)
            XCTAssertGreaterThanOrEqual(scale.upper, high)
            XCTAssertTrue((2...6).contains(scale.ticks.count))
            XCTAssertEqual(scale.position(scale.lower), 1)
            XCTAssertEqual(scale.position(scale.upper), 0)
        }
    }

    func testExerciseProgressWebReplay() throws {
        guard let dir = ProcessInfo.processInfo.environment["EXERCISE_PROGRESS_REPLAY_DIR"] else { return }
        func observation(_ p: ExercisePoint) -> RecordValue {
            .array([.numeric(p.session.date), .numeric(p.value), .numeric(p.extra ?? 0), .integer(Int64(p.session.week))])
        }
        let summaries: [RecordValue] = histories.map { history in
            var charts = RecordValue.Fields()
            for measure in ExerciseMeasure.allCases {
                charts[measure.rawValue] = .array(history.points(measure).map(observation))
            }
            return ["key": .stringUnits(history.id), "name": .string(history.name), "unit": .string(history.unit),
                    "metric": .string(history.metric), "series": .object(charts),
                    "records": .array(history.records.map { .array([.string($0.measure.rawValue), observation($0)]) })]
        }
        let file: RecordValue = ["programs": .array(programs), "exercises": .array(exercises), "logs": .array(logs),
                                 "summaries": .array(summaries)]
        try file.jsonData().write(to: URL(fileURLWithPath: dir).appendingPathComponent("progress.json"))
    }
}
