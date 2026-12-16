import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct ResultIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}

private func nextStamp() -> TrainingWrite { TrainingWrite(at: 800, ids: ResultIDs()) }

// Fixed synthetic input rows only. The web comparison loads these before
// running its own report, recommendations, copy and goal generation.
private func resultsInput(_ tx: borrowing StoreCommand) throws {
    _ = try tx.createProgram(name: "Winter", weeks: 2, stamp("p"))
    try tx.activate("p", stamp())
    try tx.addDay(program: "p", name: "Lift", stamp("day"))
    func add(_ id: RecordKey, _ order: Int64, _ name: String, _ sets: Int64 = 1,
             metric: String = "weight_reps", unit: String = "kg", extra: RecordValue.Fields = [:]) throws {
        var fields: RecordValue.Fields = [
            "programId": "p", "dayId": "day", "name": .string(name), "metric": .string(metric),
            "order": .integer(order), "defaultSets": .integer(sets), "activeFromWeek": 1, "weekSetCounts": [:],
            "restSeconds": 30, "repRange": "8-12",
            "progression": ["type": "none", "increment": 5, "unit": .string(unit)],
        ]
        if metric == "weight_reps" { fields["startWeight"] = 15 }
        fields.merge(extra) { _, new in new }
        try tx.insert(.exercises, stamp().newRow(fields, id: id))
    }
    try add("old", 0, "Lat pull-down", unit: "lb", extra: ["activeUntilWeek": 1, "replacedById": "new"])
    try add("new", 1, "Cable row", 4, extra: ["lastSet": "drop"])
    try add("press", 2, "Press")
    try add("hold", 3, "Hold", metric: "time", extra: ["repRange": "30s"])
    try add("reps", 4, "Push up", metric: "reps_only")
    try add("sprint", 5, "Sprint", metric: "interval", extra: [
        "repRange": "Tabata", "timer": ["repeat": 1, "restBetween": 0,
            "blocks": .array([["kind": "tabata", "work": 20, "rest": 10, "rounds": 2]])]])
    try add("absent", 6, "Fly")
    try add("clear", 7, "Curl")
    try add("removed", 8, "Press", extra: ["deletedAt": 100])
    try tx.regenerate("p", stamp())
    try tx.setGoal(program: "p", plan: "new:w2:s1", weight: 50, reps: 12, future: false, stamp())
    try tx.setGoal(program: "p", plan: "hold:w1:s1", seconds: 45, future: false, stamp())
    func log(_ id: String, _ exercise: String, _ week: Int, _ set: Int, _ actuals: RecordValue.Fields,
             at: Int64 = 300) throws {
        var fields: RecordValue.Fields = [
            "programId": "p", "exerciseId": .string(exercise), "date": 200, "done": true,
            "week": .integer(Int64(week)), "setPlanId": .string("\(exercise):w\(week):s\(set)"),
        ]
        fields.merge(actuals) { _, new in new }
        try tx.insert(.setLogs, stamp(id, at).newRow(fields))
    }
    try log("a", "old", 1, 1, ["actualWeight": 100, "actualReps": 12])
    try log("b", "new", 1, 1, ["actualWeight": 30, "actualReps": 9, "type": "failure"])
    try log("c", "new", 1, 2, ["actualWeight": 99, "actualReps": 1, "type": "warmup"])
    try log("d", "new", 1, 3, ["done": false])
    try log("e", "new", 1, 4, ["done": false])
    try log("f", "new", 2, 1, ["actualWeight": 50, "actualReps": 12, "type": "amrap"])
    try log("stale", "new", 2, 1, ["actualWeight": 500, "actualReps": 3], at: 250)
    try log("g", "new", 2, 2, ["actualWeight": 40, "actualReps": 10])
    try log("h", "new", 2, 4, ["actualWeight": 90, "actualReps": 12, "type": "drop"])
    try log("i", "press", 1, 1, ["actualWeight": 20, "actualReps": 0])
    try log("j", "hold", 1, 1, ["actualTime": 40])
    try log("k", "reps", 1, 1, ["actualReps": 9])
    try log("l", "sprint", 1, 1, ["actualRounds": 2])
    try log("m", "removed", 2, 1, ["actualWeight": 300, "actualReps": 20])
    // No visible plan for this slot. It still contributes to the top set.
    try log("n", "new", 1, 8, ["actualWeight": 32, "actualReps": 8])
    try tx.changeProgram("p", action: .end, reviewing: tx.programLineup(), confirmed: true, stamp("end", 500))
    _ = try tx.createProgram(name: "Active", weeks: 2, stamp("active"))
    try tx.activate("active", stamp())
    _ = try tx.createProgram(name: "Queued", weeks: 2, stamp("queued"))
    try tx.changeProgram("queued", action: .queue, reviewing: tx.programLineup(), stamp())
    try tx.insert(.programs, stamp("t").newRow(["isTemplate": true, "name": "Summer", "weeks": 2, "type": "strength"]))
    try tx.insert(.days, stamp("td").newRow(["programId": "t", "order": 0, "type": "strength", "name": "Upper"]))
    for (index, name) in ["LAT Pulldown", "Cable-Row", "Press"].enumerated() {
        let fields: RecordValue.Fields = [
            "name": .string(name), "programId": "t", "dayId": "td", "metric": "weight_reps",
            "order": .integer(Int64(index)), "activeFromWeek": 1, "weekSetCounts": [:], "defaultSets": 1,
            "restSeconds": 30, "repRange": "8-12", "startWeight": 10,
            "progression": ["type": "double_progression", "increment": .numeric(2.5), "unit": index == 2 ? "lb" : "kg"],
        ]
        try tx.insert(.exercises, stamp("t\(index)").newRow(fields))
    }
}

private func output(_ data: Data, _ name: String) throws {
    if let dir = ProcessInfo.processInfo.environment["RESULT_REPLAY_DIR"] {
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".json"))
    }
}

private func summary(_ counts: ProgramResults.Counts) -> RecordValue {
    .array([counts.above, counts.at, counts.below, counts.skipped, counts.warmup, counts.drop].map { .integer(Int64($0)) })
}

extension WorkoutStoreTests {
    func testProgramResultsAndNextProgramWebComparisonAfterReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { try resultsInput($0) }
        let input = try await store.exportPhoneBackup(in: .local, at: 700)
        try output(input, "input")
        let repeatID = try await store.command(in: .local) { tx in
            let lineup = try tx.programLineup()
            let report = try tx.programResults("p", reviewing: lineup)
            let rows = try XCTUnwrap(report.days.first?.rows)
            XCTAssertEqual(rows.map(\.id), ["old", "new", "press", "hold", "reps", "sprint", "absent", "clear"])
            XCTAssertEqual(report.planned, 21)
            XCTAssertEqual(summary(report.total), .array([1, 2, 5, 1, 1, 2]))
            XCTAssertEqual(report.total.percent, 38)
            XCTAssertEqual(rows[1].first?.weight, 32)
            XCTAssertEqual(rows[1].last?.weight, 50)
            let review = try tx.nextProgramReview(after: "p", from: "p", reviewing: lineup)
            XCTAssertEqual(review.items.map { $0["exercise"].id }, ["new", "press", "absent", "clear"])
            XCTAssertEqual(review.items.map { $0["rec"]["kind"] }, ["bump", "back_off", "none", "none"])
            XCTAssertEqual(review.items[0]["rec"]["weight"], 55)
            XCTAssertEqual(review.items[1]["rec"]["weight"], 15)
            let observations: RecordValue = [
                "planned": .integer(Int64(report.planned)), "total": summary(report.total),
                "rows": .array(rows.map { row in [
                    "name": row.exercise["name"], "counts": summary(row.counts),
                    "first": row.first.map { .numeric($0.weight) } ?? .null,
                    "last": row.last.map { .numeric($0.weight) } ?? .null,
                ] }), "repeat": .array(review.items),
            ]
            try output(observations.jsonData(), "results")
            return try tx.beginNextProgram(review, name: " Repeat ", edits: ["press": .set(0), "clear": .clear], nextStamp())
        }
        let reopened = try WorkoutStore(url: url)
        let savedID = try await reopened.command(in: .local) { tx in
            let review = try tx.nextProgramReview(after: "p", from: "t", reviewing: tx.programLineup())
            XCTAssertEqual(review.items.map { $0["rec"]["weight"] }, [48, .numeric(52.5), .numeric(41.5)])
            XCTAssertEqual(review.items.map { $0["converted"] }, [true, .null, true])
            try output(RecordValue.array(review.items).jsonData(), "template")
            return try tx.beginNextProgram(review, name: "From template", edits: ["t1": .set(33)], nextStamp())
        }
        let file = try await reopened.exportPhoneBackup(in: .local, at: 900)
        try output(file, "drafts")
        let restored = try WorkoutStore(url: temporaryStoreURL())
        let preview = try await restored.previewPhoneRestore(file, in: .local, includeAccount: false, now: 910)
        _ = try await restored.confirmPhoneRestore(preview, TrainingWrite(at: 920, ids: ResultIDs()))
        for writer in [reopened, restored] {
            try await writer.command(in: .local) { tx in
                let lineup = try tx.programLineup()
                XCTAssertEqual(lineup.schedule.entry("active")?.status, .active)
                XCTAssertEqual(lineup.schedule.entry("queued")?.status, .next)
                XCTAssertEqual(lineup.schedule.entry("p")?.status, .ended)
                XCTAssertEqual(lineup.templates.map(\.id), ["t"])
                XCTAssertEqual(Set(lineup.drafts.map(\.id)), [repeatID, savedID])
                for id in [repeatID, savedID] {
                    let full = try tx.trainingProgram(id)
                    XCTAssertTrue(full.progress.logs.isEmpty)
                    XCTAssertFalse(full.allPlans.contains { $0.has("override") })
                    XCTAssertNil(lineup.schedule.entry(id))
                    XCTAssertNotNil(try tx.record(.programs, key: id)?.pending)
                }
                let weights = try tx.trainingProgram(repeatID).progress.exercises.sorted { ($0["order"].int ?? 0) < ($1["order"].int ?? 0) }
                XCTAssertEqual(weights.map { $0["startWeight"] }, [55, 0, .null, .null, .null, 15, .null])
                let saved = try tx.trainingProgram(savedID).progress.exercises.sorted { ($0["order"].int ?? 0) < ($1["order"].int ?? 0) }
                XCTAssertEqual(saved.map { $0["startWeight"] }, [48, 33, .numeric(41.5)])
                XCTAssertEqual(try payload(tx, .setPlans, "new:w2:s1")["override"]["weight"], 50)
                XCTAssertEqual(try payload(tx, .setLogs, "f")["actualReps"], 12)
            }
        }
    }

    func testNextProgramStaleReviewsScopeCancellationRollbackAndRetry() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { try resultsInput($0) }
        let review = try await store.command(in: .local) { tx in
            let lineup = try tx.programLineup()
            XCTAssertThrowsError(try tx.programResults("t", reviewing: lineup))
            XCTAssertThrowsError(try tx.nextProgramReview(after: "active", from: "active", reviewing: lineup))
            XCTAssertThrowsError(try tx.nextProgramReview(after: "p", from: "queued", reviewing: lineup))
            return try tx.nextProgramReview(after: "p", from: "t", reviewing: lineup)
        }
        let peer = try WorkoutStore(url: url)
        try await peer.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.beginNextProgram(review, name: "Other", edits: [:], nextStamp()))
            try tx.revise(.exercises, payload(tx, .exercises, "t1"), stamp("edit", 710)) { $0["name"] = "Another" }
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.beginNextProgram(review, name: "Old", edits: [:], nextStamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .stale)
            }
        }
        let fresh = try await store.command(in: .local) { tx in
            try tx.nextProgramReview(after: "p", from: "t", reviewing: tx.programLineup())
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.beginNextProgram(fresh, name: "Bad", edits: ["new": .clear], nextStamp()))
            XCTAssertThrowsError(try tx.beginNextProgram(fresh, name: "Bad", edits: ["t0": .set(.nan)], nextStamp()))
        }
        let attempt = Task {
            try await store.command(in: .local) { tx in
                _ = try tx.beginNextProgram(fresh, name: "Cancelled", edits: [:], nextStamp())
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { try await attempt.value; XCTFail() } catch is CancellationError {}
        do {
            try await store.command(in: .local) { tx in
                _ = try tx.beginNextProgram(fresh, name: "Interrupted", edits: [:], nextStamp())
                throw CocoaError(.fileWriteOutOfSpace)
            }
            XCTFail()
        } catch CocoaError.fileWriteOutOfSpace {}
        try await peer.command(in: .local) { tx in
            XCTAssertTrue(try tx.programLineup().drafts.isEmpty)
            XCTAssertEqual(try tx.pendingKeys(.programs).count, 4)
        }
        try await store.command(in: .local) { tx in
            _ = try tx.beginNextProgram(fresh, name: "Retry", edits: [:], nextStamp())
            XCTAssertEqual(try tx.programLineup().drafts.map { $0["name"] }, ["Retry"])
        }
    }
}

extension WorkoutStoreTests {
    func testNextProgramEmptyWeightsDropManualGoalsAndRejectChangedHistory() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let first = try await store.command(in: .local) { tx in
            _ = try tx.createProgram(name: "Bodyweight", weeks: 1, stamp("p"))
            try tx.activate("p", stamp())
            try tx.addDay(program: "p", name: "Day", stamp("day"))
            try tx.addExercise(program: "p", day: "day", input: [
                "name": "Push up", "metric": "reps_only", "repRange": "10", "defaultSets": 1,
                "restSeconds": 30, "progression": ["type": "none", "unit": "kg", "increment": 0],
            ], stamp("reps"))
            try tx.setGoal(program: "p", plan: "reps:w1:s1", reps: 25, future: false, stamp())
            try tx.changeProgram("p", action: .end, reviewing: tx.programLineup(), confirmed: true, stamp())
            return try tx.nextProgramReview(after: "p", from: "p", reviewing: tx.programLineup())
        }
        XCTAssertTrue(first.items.isEmpty)
        try await store.command(in: .local) { tx in
            try tx.insert(.setLogs, stamp("late", 500).newRow([
                "programId": "p", "exerciseId": "reps", "setPlanId": "reps:w1:s1", "date": 200,
                "week": 1, "done": true, "actualReps": 12,
            ]))
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.beginNextProgram(first, name: "Stale", edits: [:], nextStamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .stale)
            }
            let lineup = try tx.programLineup()
            XCTAssertEqual(try tx.programResults("p", reviewing: lineup).total.below, 1)
            let review = try tx.nextProgramReview(after: "p", from: "p", reviewing: lineup)
            let draft = try tx.beginNextProgram(review, name: "Next", edits: [:], nextStamp())
            let full = try tx.trainingProgram(draft)
            XCTAssertEqual(full.allPlans.map { $0["goalReps"] }, [10])
            XCTAssertFalse(try XCTUnwrap(full.allPlans.first).has("override"))
            XCTAssertTrue(full.progress.logs.isEmpty)
            XCTAssertEqual(try payload(tx, .setPlans, "reps:w1:s1")["override"]["reps"], 25)
        }
    }
}
