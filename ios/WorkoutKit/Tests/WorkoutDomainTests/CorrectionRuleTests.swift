import XCTest

@testable import WorkoutDomain

// Synthetic rows only. Expected values match ios/scripts/workout-corrections.test.ts,
// which runs the same inputs through the web functions.

private let program: RecordValue = ["id": "p", "name": "Strength", "isTemplate": false, "updatedAt": 1]

private func exercise(_ id: String, name: String = "Synthetic press", program: String = "p",
                      metric: String = "weight_reps", unit: String = "kg") -> RecordValue {
    ["id": .string(id), "programId": .string(program), "dayId": "a", "name": .string(name),
     "metric": .string(metric), "defaultSets": 3, "weekSetCounts": [:], "updatedAt": 1,
     "progression": ["type": "double_progression", "unit": .string(unit), "increment": 2]]
}

private func log(_ id: String, exercise: String = "ax", week: Int64, date: Int64, weight: Double? = nil,
                 reps: Double? = nil, type: String? = nil) -> RecordValue {
    var fields: RecordValue.Fields = [
        "id": .string(id), "programId": "p", "exerciseId": .string(exercise), "setPlanId": .string(id),
        "week": .integer(week), "date": .integer(date), "done": true, "updatedAt": .integer(date),
    ]
    if let weight { fields["actualWeight"] = .numeric(weight) }
    if let reps { fields["actualReps"] = .numeric(reps) }
    if let type { fields["type"] = .string(type) }
    return .object(fields)
}

final class CorrectionRuleTests: XCTestCase {
    func testSetCountsChangeOneWeekOrLaterWeeksLikeTheWeb() {
        let ex = exercise("ax")
        XCTAssertEqual(SetCounts.changed(ex, week: 1, delta: 1, scope: .week, weeks: 3), ["1": 4])
        XCTAssertEqual(SetCounts.changed(ex, week: 2, delta: -1, scope: .future, weeks: 3), ["2": 2, "3": 2])
        var fields = ex.fields!
        fields["weekSetCounts"] = ["2": 2, "3": 2]
        let changed = RecordValue.object(fields)
        // Back to the default drops the entry.
        XCTAssertEqual(SetCounts.changed(changed, week: 2, delta: 1, scope: .week, weeks: 3), ["3": 2])
        XCTAssertEqual(SetCounts.changed(changed, week: 1, delta: -1, scope: .future, weeks: 3),
                       ["1": 2, "2": 1, "3": 1])
        fields["weekSetCounts"] = ["1": 0]
        XCTAssertEqual(SetCounts.changed(.object(fields), week: 1, delta: -1, scope: .week, weeks: 3), ["1": 0])
        fields["weekSetCounts"] = ["1": .integer(Int64(Limits.sets))]
        XCTAssertEqual(SetCounts.changed(.object(fields), week: 1, delta: 1, scope: .week, weeks: 3),
                       ["1": .integer(Int64(Limits.sets))])
        // Out-of-range weeks change nothing.
        XCTAssertEqual(SetCounts.changed(ex, week: 4, delta: 1, scope: .week, weeks: 3), [:])
    }

    func testSetCorrectionRewritesEveryActualAndTheType() throws {
        let skip: RecordValue = ["id": "l", "setPlanId": "s", "done": false, "date": 5, "updatedAt": 5, "type": "warmup"]
        XCTAssertNil(SetCorrection(log: skip, metric: .weighted))
        let fixed = try XCTUnwrap(SetCorrection.corrected(skip, with: .weighted(weight: 62.5, reps: 8), type: nil))
        XCTAssertEqual(RecordValue.object(fixed), ["id": "l", "setPlanId": "s", "done": true, "date": 5, "updatedAt": 5,
                                                   "actualWeight": .numeric(62.5), "actualReps": 8])
        let timed = try XCTUnwrap(SetCorrection.corrected(.object(fixed), with: .time(45), type: "failure"))
        XCTAssertNil(timed["actualWeight"])
        XCTAssertNil(timed["actualReps"])
        XCTAssertEqual(timed["actualTime"], .numeric(45))
        XCTAssertEqual(timed["type"], "failure")
        XCTAssertEqual(SetCorrection(log: .object(fixed), metric: .weighted), .weighted(weight: 62.5, reps: 8))
        XCTAssertEqual(SetCorrection(log: .object(timed), metric: .time), .time(45))
        XCTAssertFalse(SetCorrection.weighted(weight: -1, reps: 5).isValid)
        XCTAssertFalse(SetCorrection.repsOnly(.nan).isValid)
        XCTAssertFalse(SetCorrection.time(Double(Limits.value) + 1).isValid)
        XCTAssertTrue(SetCorrection.weighted(weight: 0, reps: 0).isValid)
    }

    func testPerSideChoiceKeepsOnlyMeaningfulSides() {
        XCTAssertEqual(PerSideChoice.stored(metric: "weight_reps", weight: true, amount: false),
                       ["weight": true, "amount": false])
        XCTAssertEqual(PerSideChoice.stored(metric: "time", weight: true, amount: true), ["amount": true])
        XCTAssertNil(PerSideChoice.stored(metric: "interval", weight: true, amount: true))
        XCTAssertTrue(PerSideChoice.isGuessed(exercise("ax")))
        var fields = exercise("ax").fields!
        fields["perSide"] = ["weight": false, "amount": false]
        XCTAssertFalse(PerSideChoice.isGuessed(.object(fields)))
        XCTAssertEqual(Equipment.perSide(of: .object(fields)), ["weight": false, "amount": false])
    }

    func testEarlierNoteUsesTheLastNoteBeforeThisWeek() throws {
        let other: RecordValue = ["id": "q", "name": "Old block", "isTemplate": false, "updatedAt": 1]
        let gone: RecordValue = ["id": "g", "name": "Gone", "deletedAt": 9, "updatedAt": 9]
        let exercises = [exercise("ax"), exercise("bx", program: "q"), exercise("cx", program: "g"),
                         exercise("dx", name: "Something else")]
        func note(_ id: String, _ ex: String, _ program: String, week: Int64, at: Int64, _ text: String) -> RecordValue {
            ["id": .string(id), "programId": .string(program), "exerciseId": .string(ex), "week": .integer(week),
             "text": .string(text), "updatedAt": .integer(at)]
        }
        let notes = [
            note("n1", "ax", "p", week: 1, at: 10, "Elbows in"),
            note("n2", "bx", "q", week: 3, at: 20, "Slow negatives"),
            note("n3", "ax", "p", week: 2, at: 30, "This week"),
            note("n4", "cx", "g", week: 1, at: 40, "Deleted program"),
            note("n5", "dx", "p", week: 1, at: 50, "Different exercise"),
            note("n6", "ax", "p", week: 1, at: 60, "   "),
        ]
        let programs = [program, other, gone]
        let found = try XCTUnwrap(EarlierNote.find(exercise: exercises[0], week: 2, exercises: exercises,
                                                   notes: notes, programs: programs))
        XCTAssertEqual(found, EarlierNote(text: "Slow negatives", week: 3, at: 20, programName: "Old block"))
        let same = try XCTUnwrap(EarlierNote.find(exercise: exercises[0], week: 2, exercises: exercises,
                                                  notes: Array(notes.prefix(1)), programs: programs))
        XCTAssertEqual(same, EarlierNote(text: "Elbows in", week: 1, at: 10, programName: nil))
        XCTAssertNil(EarlierNote.find(exercise: exercises[0], week: 1, exercises: exercises,
                                      notes: [notes[0], notes[2]], programs: programs))
    }

    func testHistoryFillsLastAndBestWithConventions() throws {
        let rows = [
            log("w1s1", week: 1, date: 100, weight: 60, reps: 10),
            log("w1s2", week: 1, date: 101, weight: 62, reps: 8),
            log("w1s0", week: 1, date: 99, weight: 80, reps: 1, type: "warmup"),
            log("w2s1", week: 2, date: 200, weight: 60, reps: 12),
        ]
        let histories = RepsHistory.histories(live: ["p": program], exercises: [exercise("ax")], winners: rows)
        let history = try XCTUnwrap(DoneBefore.exact(histories, name: " synthetic  PRESS", metric: "weight_reps"))
        XCTAssertEqual(HistoryFill.fills(history, unit: "kg"), [
            HistoryFill(kind: .last, weight: 60, reps: 12, time: nil),
            HistoryFill(kind: .best, weight: 62, reps: 8, time: nil),
        ])
        XCTAssertEqual(HistoryFill.fills(history, unit: "lb").map(\.weight), [132, 137])
        XCTAssertEqual(HistoryFill.weightIn(135, from: "lb", to: "kg"), 61)
        XCTAssertEqual(HistoryFill.weightIn(100, from: "kg", to: "lb"), 220)
        // A total load never fills a per-side set silently.
        let fill = try XCTUnwrap(HistoryFill.fills(history, unit: "kg").first)
        var sided = exercise("zx").fields!
        sided["perSide"] = ["weight": true, "amount": false]
        XCTAssertTrue(fill.transfers(to: exercise("zx")))
        XCTAssertFalse(fill.transfers(to: .object(sided)))
        // Outside the library the key is the name alone, as on the web. Callers check the metric.
        XCTAssertEqual(DoneBefore.exact(histories, name: "Synthetic press", metric: "reps_only")?.id, history.id)
        XCTAssertNil(DoneBefore.exact(histories, name: "  ", metric: "weight_reps"))
    }

    func testOneTapSwapUsesOnlyCompatibleLastWorkWeight() throws {
        let planned = exercise("planned", name: "Lat pulldown")
        let name = "pull-up negatives"
        let other = exercise("ax", name: name, unit: "lb")
        let rows = [
            log("w1", week: 1, date: 100, weight: 150, reps: 9),
            log("w2", week: 2, date: 200, weight: 135, reps: 12),
        ]
        func suggestion(_ source: RecordValue, _ logs: [RecordValue]) -> HistoryFill? {
            let histories = RepsHistory.histories(live: ["p": program], exercises: [source], winners: logs)
            return HistoryFill.lastSwap(name, replacing: planned, histories: histories)
        }
        let last = try XCTUnwrap(suggestion(other, rows))
        XCTAssertEqual(last.kind, .last)
        XCTAssertEqual(last.weight, 61)
        let warmup = log("w3", week: 3, date: 300, weight: 95, reps: 12, type: "warmup")
        XCTAssertNil(suggestion(other, rows + [warmup]))
        XCTAssertNil(suggestion(exercise("ax", name: name, metric: "reps_only"), rows))
        var fields = try XCTUnwrap(other.fields)
        fields["perSide"] = ["weight": true, "amount": false]
        XCTAssertNil(suggestion(.object(fields), rows))
        fields["perSide"] = ["weight": false, "amount": true]
        XCTAssertNil(suggestion(.object(fields), rows))
    }

    func testDoneBeforeSearchesNewestFirst() {
        let rows = [
            log("a1", exercise: "ax", week: 1, date: 100, weight: 60, reps: 10),
            log("b1", exercise: "bx", week: 1, date: 300, weight: 20, reps: 10),
            log("c1", exercise: "cx", week: 1, date: 200, weight: 40, reps: 10),
        ]
        let exercises = [exercise("ax"), exercise("bx", name: "Synthetic curl"), exercise("cx", name: "Synthetic row")]
        let histories = RepsHistory.histories(live: ["p": program], exercises: exercises, winners: rows)
        XCTAssertEqual(DoneBefore.search(histories, query: "  SYNTHETIC ").map(\.name),
                       ["Synthetic curl", "Synthetic row", "Synthetic press"])
        XCTAssertEqual(DoneBefore.search(histories, query: "row").map(\.name), ["Synthetic row"])
        XCTAssertEqual(DoneBefore.search(histories, query: "synthetic", limit: 1).count, 1)
        XCTAssertTrue(DoneBefore.search(histories, query: "squat").isEmpty)
    }
}
