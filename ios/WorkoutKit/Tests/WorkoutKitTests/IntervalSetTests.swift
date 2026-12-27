import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct IntervalIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

private let tabata: RecordValue = ["repeat": 1, "restBetween": 0, "blocks": .array([
    ["kind": "tabata", "work": 20, "rest": 10, "rounds": 2],
])]
private let emom: RecordValue = ["repeat": 2, "restBetween": 10, "blocks": .array([
    ["kind": "emom", "every": 30, "rounds": 3],
])]
private let amrap: RecordValue = ["repeat": 1, "restBetween": 0, "blocks": .array([
    ["kind": "amrap", "time": 480],
])]
private let hiit: RecordValue = ["repeat": 2, "restBetween": 10, "blocks": .array([
    ["kind": "work", "time": 45, "label": "Step"], ["kind": "rest", "time": 15],
    ["kind": "amrap", "time": 60], ["kind": "rest", "time": 30],
])]

private func prescription(_ timer: RecordValue, name: String = "Circuit", sets: Int = 1) -> RecordValue {
    PhoneMetric.interval.exerciseInput(name: name, sets: sets, range: "8-12", restSeconds: 90,
                                       unit: "kg", increment: nil, progression: "double_progression",
                                       startWeight: 45, repsPerSide: true, lastSet: "failure", notes: "", timer: timer)
}

private func reviewed(_ tx: borrowing StoreCommand) throws -> WorkoutTarget {
    try XCTUnwrap(tx.trainingSnapshot().target)
}

extension WorkoutStoreTests {
    func testIntervalClockCountdownPauseSkipAndNoMissedCues() throws {
        let timer = try XCTUnwrap(IntervalTimer(tabata, countdown: 3))
        XCTAssertEqual(timer.phases.map(\.kind), ["ready", "work", "rest", "work"])
        XCTAssertEqual(timer.seconds, 53)
        var run = IntervalRun(at: 1000)
        var cues = IntervalCues()
        XCTAssertEqual(cues.observe(run.reading(timer, at: 1000)), [.count(3)])
        XCTAssertEqual(cues.observe(run.reading(timer, at: 1200)), [])
        XCTAssertEqual(cues.observe(run.reading(timer, at: 4000)), [.work])
        XCTAssertTrue(run.apply(.pause, timer: timer, at: 4500))
        XCTAssertEqual(run.reading(timer, at: 64500).left, 20)
        XCTAssertTrue(run.apply(.resume, timer: timer, at: 64500))
        XCTAssertEqual(run.reading(timer, at: 83999).left, 1)
        XCTAssertEqual(cues.observe(run.reading(timer, at: 84000)), [.rest])
        XCTAssertFalse(run.apply(.skip(index: 1), timer: timer, at: 84001))
        XCTAssertTrue(run.apply(.skip(index: 2), timer: timer, at: 84001))
        let work = run.reading(timer, at: 84001)
        XCTAssertEqual(work.phase.round, 2)
        XCTAssertEqual(work.left, 20)
        XCTAssertEqual(cues.observe(work), [.work])
        XCTAssertEqual(cues.observe(run.reading(timer, at: 101001)), [.count(3)])
        let done = run.reading(timer, at: 104001)
        XCTAssertTrue(done.completed)
        XCTAssertEqual(done.seconds, 50)
        XCTAssertTrue(run.observeFinish(timer, at: 104001))
        XCTAssertEqual(cues.observe(done), [.finish])
        XCTAssertEqual(cues.observe(run.reading(timer, at: 500000)), [])
        XCTAssertFalse(run.apply(.pause, timer: timer, at: 500000))
        var resumed = IntervalCues()
        XCTAssertEqual(resumed.observe(work, silent: true), [])
        XCTAssertEqual(resumed.observe(work), [])
        XCTAssertEqual(resumed.observe(done, silent: true), [])
        XCTAssertEqual(resumed.observe(done), [])
        XCTAssertEqual(run.reading(timer, at: 500000).seconds, 50)
    }

    func testIntervalFormatsBoundsAndResults() throws {
        for text in ["90", "1:30", "90s", "1.5 min", "90 seconds"] {
            XCTAssertEqual(IntervalTimer.duration(text), 90)
        }
        for text in ["1:60", "1:3", "1.5s", "-1", "nan"] { XCTAssertNil(IntervalTimer.duration(text)) }
        XCTAssertNil(IntervalTimer(["repeat": 5, "restBetween": 0,
                                    "blocks": .array([["kind": "work", "time": 3600]])]))
        XCTAssertEqual(prescription(tabata)["repRange"], "tabata 20/10 × 2")
        XCTAssertEqual(prescription(amrap)["repRange"], "AMRAP 8 min")
        let mixed = try XCTUnwrap(IntervalTimer(hiit))
        XCTAssertEqual(mixed.resultKind, "time")
        XCTAssertEqual(mixed.seconds, 280)
        XCTAssertEqual(mixed.phases.last?.kind, "amrap")
        XCTAssertEqual(mixed.phases.last?.repetition, 2)
        XCTAssertEqual(mixed.phases[4].label, "rest between rounds")
        XCTAssertEqual(IntervalActual(defaults: mixed), .time(seconds: 280))
        let every = try XCTUnwrap(IntervalTimer(emom, countdown: 5))
        XCTAssertEqual(IntervalActual(defaults: every), .emom(rounds: 6))
        var run = IntervalRun(at: 0)
        XCTAssertEqual(run.reading(every, at: 34999).emomRounds, 0)
        XCTAssertEqual(run.reading(every, at: 35000).emomRounds, 1)
        XCTAssertEqual(run.reading(every, at: 100000).emomRounds, 3)
        XCTAssertTrue(run.apply(.pause, timer: every, at: 140500))
        XCTAssertTrue(run.apply(.end, timer: every, at: 250000))
        let result = run.reading(every, at: 300000)
        XCTAssertTrue(result.finished)
        XCTAssertFalse(result.completed)
        XCTAssertEqual(result.emomRounds, 4)
        XCTAssertEqual(result.seconds, 136)
        XCTAssertEqual(IntervalActual(defaults: every).filling(from: run, at: result), .emom(rounds: 4))
        XCTAssertEqual(IntervalActual.tabata(lowest: 8).filling(from: run, at: result), .tabata(lowest: 8))
    }

    func testIntervalOneOffReopenPauseCountFillRollbackRetryAndUndo() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let id: RecordKey = "e:w1:s1"
        let start = try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Test", stamp("today"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(amrap, sets: 2), stamp("e"))
            return try reviewed(tx)
        }
        let running = try await store.command(in: .local) { tx in
            try tx.interval(.start(.amrap(rounds: 0, extraReps: 2), countdown: 5),
                            target: start, plan: id, at: 1000)
            XCTAssertNil(try tx.session()?.rest)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            return try reviewed(tx)
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.interval(.control(.end), target: start, plan: id, at: 2000))
            XCTAssertThrowsError(try tx.interval(.useResult, target: running, plan: id, at: 2000))
            XCTAssertThrowsError(try tx.skipSet(target: running, plan: id, stamp()))
            try tx.interval(.control(.pause), target: running, plan: id, at: 10000)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let saved = try XCTUnwrap(tx.session()?.interval)
            let timer = try XCTUnwrap(IntervalTimer(amrap, countdown: saved.countdown))
            XCTAssertEqual(saved.run?.reading(timer, at: 70000).seconds, 4)
            XCTAssertNil(try tx.session()?.pausedAt)
            try tx.interval(.control(.resume), target: reviewed(tx), plan: id, at: 70000)
        }
        for action: IntervalRun.Action in [.addRound, .addRound, .addRound, .addRound, .subtractRound] {
            try await reopened.command(in: .local) { tx in
                try tx.interval(.control(action), target: reviewed(tx), plan: id, at: 71000)
            }
        }
        let expired = try WorkoutStore(url: url)
        let editor = try await expired.command(in: .local) { tx in
            XCTAssertEqual(try tx.session()?.interval?.run?.rounds, 3)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            try tx.interval(.observeFinish, target: reviewed(tx), plan: id, at: 546000)
            try tx.interval(.useResult, target: reviewed(tx), plan: id, at: 546100)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            return try reviewed(tx)
        }
        let actual = IntervalActual.amrap(rounds: 3, extraReps: 2)
        do {
            try await expired.command(in: .local) { tx in
                try tx.logSet(target: editor, plan: id, interval: actual, stamp("log", 547000))
                throw Interrupted.offline
            }
            XCTFail("Expected rollback")
        } catch Interrupted.offline {}
        let retry = try WorkoutStore(url: url)
        let next = try await retry.command(in: .local) { tx in
            XCTAssertEqual(try tx.session()?.interval?.draft, actual)
            XCTAssertNil(try tx.session()?.interval?.run)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            try tx.logSet(target: editor, plan: id, interval: actual, stamp("log", 547000))
            XCTAssertNil(try tx.session()?.interval)
            XCTAssertEqual(try payload(tx, .setLogs, "log")["actualRounds"], 3)
            XCTAssertNotNil(try tx.session()?.runningRest)
            return try reviewed(tx)
        }
        try await retry.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.logSet(target: editor, plan: id, interval: actual, stamp()))
            try tx.interval(.start(actual), target: next, plan: "e:w1:s2", at: 548000)
            XCTAssertNil(try tx.session()?.rest)
        }
        let second = try await retry.command(in: .local) { tx in
            let active = try reviewed(tx)
            try tx.undoLastSet(sequence: XCTUnwrap(tx.session()?.undoSequence), stamp("undo", 549000))
            XCTAssertNil(try tx.session()?.interval)
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, id)
            return active
        }
        try await retry.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.interval(.control(.end), target: second, plan: "e:w1:s2", at: 550000))
            try tx.interval(.start(actual), target: reviewed(tx), plan: id, at: 550000)
        }
        try await retry.command(in: .local) { tx in
            try tx.discardWorkout(reviewed(tx), TrainingWrite(at: 551000, ids: IntervalIDs()))
            XCTAssertNil(try tx.session())
            XCTAssertThrowsError(try tx.interval(.useResult, target: second, plan: id, at: 552000))
        }
    }
}

private let timers = [("Bike", tabata), ("Minute", emom), ("Circuit", amrap), ("Mixed", hiit)]

extension WorkoutStoreTests {
    func testCorrectionIntervalShapesAndAmounts() throws {
        let results: [IntervalActual] = [.tabata(lowest: 0), .emom(rounds: 4),
                                         .amrap(rounds: 3, extraReps: 7), .time(seconds: 62.5)]
        for ((_, raw), result) in zip(timers, results) {
            let timer = try XCTUnwrap(IntervalTimer(raw))
            let stored = RecordValue.object(result.fields)
            XCTAssertEqual(SetCorrection(log: stored, metric: .interval, timer: timer), .interval(result))
            XCTAssertEqual(SetCorrection.interval(result).fields, result.fields)
            XCTAssertTrue(result.isValid(for: timer))
            XCTAssertNil(SetCorrection(log: ["done": false], metric: .interval, timer: timer))
        }
        let timer = try XCTUnwrap(IntervalTimer(amrap))
        XCTAssertEqual(SetCorrection(log: ["actualRounds": 2], metric: .interval, timer: timer),
                       .interval(.amrap(rounds: 2, extraReps: 0)))
        XCTAssertNil(IntervalActual(timer: timer, rounds: 1, reps: nil, seconds: nil))
        XCTAssertNil(IntervalActual(timer: timer, rounds: -1, reps: 3, seconds: nil))
        XCTAssertFalse(SetCorrection.interval(.emom(rounds: .infinity)).isValid)
        XCTAssertFalse(SetCorrection.interval(.tabata(lowest: Double(Limits.value) + 1)).isValid)
        XCTAssertFalse(SetCorrection.interval(.amrap(rounds: 1, extraReps: .nan)).isValid)
        XCTAssertFalse(SetCorrection.interval(.time(seconds: -1)).isValid)
    }

    func testCorrectionIntervalEditClearUndoAndFinishedReview() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let slot: RecordKey = "e:w1:s1"
        let original = try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Mixed", stamp("d"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(amrap), stamp("e"))
            try tx.skipSet(target: reviewed(tx), plan: slot, stamp("result", 150))
            return try XCTUnwrap(tx.trainingSnapshot().workout?.logs[slot])
        }
        let corrected = try await store.command(in: .local) { tx in
            let target = try reviewed(tx)
            let valid = SetCorrection.interval(.amrap(rounds: 4, extraReps: 2))
            let before = try tx.record(.setLogs, id: "result")
            XCTAssertThrowsError(try tx.correct(.editWorkoutSet(target, plan: slot, .interval(.emom(rounds: 4)),
                                                               type: nil), stamp()))
            XCTAssertThrowsError(try tx.correct(.editWorkoutSet(target, plan: slot, valid, type: "amrap"), stamp()))
            XCTAssertEqual(try tx.record(.setLogs, id: "result"), before)
            let receipt = try XCTUnwrap(tx.correct(.editWorkoutSet(target, plan: slot, valid, type: nil), stamp("edit", 175)))
            XCTAssertEqual(receipt.kind, .setCorrected)
            let log = try XCTUnwrap(tx.trainingSnapshot().workout?.logs[slot])
            XCTAssertEqual(log.id, original.id)
            XCTAssertEqual(log["date"], original["date"])
            XCTAssertEqual(log["done"], true)
            XCTAssertEqual(log["actualRounds"], 4)
            XCTAssertEqual(log["actualReps"], 2)
            XCTAssertFalse(log.has("type"))
            XCTAssertFalse(log.has("actualTime"))
            let clear = try XCTUnwrap(tx.correct(.clearWorkoutSet(reviewed(tx), plan: slot), stamp("clear", 180)))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, slot)
            _ = try tx.correct(.undo(clear), stamp("undo", 185))
            let restored = try XCTUnwrap(tx.trainingSnapshot().workout?.logs[slot])
            XCTAssertEqual(restored["actualRounds"], 4)
            XCTAssertEqual(restored["actualReps"], 2)
            _ = try tx.finishWorkout(stamp("finished", 60100), target: reviewed(tx))
            return restored
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let review = try XCTUnwrap(tx.completedSet(for: corrected))
            XCTAssertNil(review.blocked)
            let result = SetCorrection.interval(.amrap(rounds: 5, extraReps: 0))
            _ = try tx.correct(.editSet(review, result, type: nil), stamp("history", 60200))
            let saved = try payload(tx, .setLogs, "result")
            XCTAssertEqual(saved["actualRounds"], 5)
            XCTAssertEqual(saved["actualReps"], 0)
            XCTAssertEqual(saved["date"], original["date"])
            XCTAssertNil(try tx.completedSet(for: corrected))
            XCTAssertThrowsError(try tx.correct(.clearSet(review), stamp("stale", 60300)))
            XCTAssertEqual(try payload(tx, .setLogs, "result"), saved)
        }
    }

    func testCorrectionProtectsAcceptedIntervalOnAnotherSetAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let first: RecordKey = "e:w1:s1", second: RecordKey = "e:w1:s2"
        let original = try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Mixed", stamp("d"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(amrap, sets: 2), stamp("e"))
            try tx.logSet(target: reviewed(tx), plan: first, interval: .amrap(rounds: 2, extraReps: 3), stamp("a", 120))
            try tx.interval(.start(.amrap(rounds: 0, extraReps: 2), countdown: 0),
                            target: reviewed(tx), plan: second, at: 1000)
            try tx.interval(.control(.addRound), target: reviewed(tx), plan: second, at: 12000)
            try tx.interval(.useResult, target: reviewed(tx), plan: second, at: 500000)
            return try tx.record(.setLogs, id: "a")
        }
        try await store.command(in: .local) { tx in
            let target = try reviewed(tx)
            let before = try tx.session()?.interval
            XCTAssertEqual(before?.draft, .amrap(rounds: 1, extraReps: 2))
            XCTAssertThrowsError(try tx.correct(.clearWorkoutSet(target, plan: first), stamp("clear", 500020))) {
                XCTAssertEqual($0 as? CorrectionError, .unavailable)
            }
            XCTAssertThrowsError(try tx.correct(.replaceInWorkout(target, exercise: "e", name: "Changed",
                                                                 startWeight: nil), stamp("replacement", 500040)))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, second)
            XCTAssertEqual(try tx.session()?.interval, before)
            XCTAssertEqual(try tx.record(.setLogs, id: "a"), original)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let draft = try XCTUnwrap(tx.trainingSnapshot().session?.interval?.draft)
            XCTAssertEqual(draft, .amrap(rounds: 1, extraReps: 2))
            let discard = try XCTUnwrap(tx.correct(.discardWorkout(reviewed(tx)), stamp("discard", 500041)))
            XCTAssertNil(try tx.session())
            try tx.correct(.undo(discard), stamp("undo", 500045))
            let restored = try tx.trainingSnapshot()
            XCTAssertNil(restored.session?.interval?.run)
            XCTAssertEqual(restored.session?.interval?.draft, draft)
            XCTAssertEqual(restored.workout?.next?.id, second)
            try tx.logSet(target: reviewed(tx), plan: second, interval: draft, stamp("b", 500050))
            _ = try tx.correct(.clearWorkoutSet(reviewed(tx), plan: first), stamp("clear", 500060))
            let snapshot = try tx.trainingSnapshot()
            XCTAssertEqual(snapshot.workout?.next?.id, first)
            XCTAssertEqual(snapshot.workout?.logs[second]?["actualRounds"], 1)
            XCTAssertEqual(snapshot.workout?.logs[second]?["actualReps"], 2)
        }
    }
}

private func createIntervals(_ tx: borrowing StoreCommand) throws {
    _ = try tx.createProgram(name: "Intervals", weeks: 2, stamp("p"))
    try tx.activate("p", stamp())
    try tx.addDay(program: "p", name: "Mixed", stamp("d"))
    for (name, timer) in timers {
        let input = prescription(timer, name: name, sets: name == "Mixed" ? 2 : 1)
        try tx.addExercise(program: "p", day: "d", input: input, stamp(name))
    }
    for (name, metric, range) in [("Row", PhoneMetric.weighted, "8-12"), ("Chin-up", .repsOnly, "8-15"),
                                  ("Hold", .time, "30s-45s")] {
        let input = metric.exerciseInput(name: name, sets: 1, range: range, restSeconds: 90, unit: "kg",
                                         increment: nil, progression: "double_progression", startWeight: 20,
                                         repsPerSide: nil, lastSet: "", notes: "")
        try tx.addExercise(program: "p", day: "d", input: input, stamp(name))
    }
}

private struct Step: Codable, Sendable {
    let at: Int64
    let action: String
    init(_ at: Int64, _ action: String) { self.at = at; self.action = action }
}

// Send only clock readings and button presses to the web component.
// The two platforms separately build prescriptions and calculate results.
private let scripts: [String: [Step]] = [
    "Bike": [Step(3000, "tick"), Step(5000, "pause"), Step(6000, "skip"), Step(11000, "resume"),
             Step(41000, "tick"), Step(490000, "accept")],
    "Minute": [Step(140000, "end"), Step(490000, "accept")],
    "Circuit": [Step(5000, "+1 round"), Step(8000, "+1 round"), Step(9000, "+1 round"),
                Step(12000, "+1 round"), Step(14000, "one round less"), Step(483000, "tick"), Step(490000, "accept")],
    "OnTime": [Step(283000, "tick"), Step(495000, "accept")],
    "Mixed": [Step(490000, "tick"), Step(495000, "accept")],
]

private struct Observation: Codable, Sendable {
    let completed: Bool
    let seconds, rounds, emomRounds: Int
}

private func drive(_ tx: borrowing StoreCommand, _ key: String, raw: RecordValue, slot: RecordKey,
                   at start: Int64) throws -> Observation {
    let timer = try XCTUnwrap(IntervalTimer(raw, countdown: 3))
    let initial = IntervalActual(defaults: try XCTUnwrap(IntervalTimer(raw)))
    try tx.interval(.start(initial, countdown: 3), target: reviewed(tx), plan: slot, at: start)
    for step in try XCTUnwrap(scripts[key]) {
        let time = start + step.at
        let run = try XCTUnwrap(tx.session()?.interval?.run)
        let p = run.reading(timer, at: time)
        let command: IntervalCommand
        switch step.action {
        case "tick":
            if !p.completed { continue }
            command = .observeFinish
        case "end": command = .control(.end)
        case "pause": command = .control(.pause)
        case "skip": command = .control(.skip(index: p.index))
        case "resume": command = .control(.resume)
        case "+1 round": command = .control(.addRound)
        case "one round less": command = .control(.subtractRound)
        case "accept":
            try tx.interval(.useResult, target: reviewed(tx), plan: slot, at: time)
            return Observation(completed: p.completed, seconds: p.seconds, rounds: run.rounds, emomRounds: p.emomRounds)
        default: throw StoreError.invalidRecord
        }
        try tx.interval(command, target: reviewed(tx), plan: slot, at: time)
    }
    throw StoreError.invalidRecord
}

private func exportClocks(_ directory: URL) throws {
    try JSONEncoder().encode(scripts).write(to: directory.appendingPathComponent("actions.json"))
    var result = [String: Any]()
    for (name, raw) in timers {
        let timer = try XCTUnwrap(IntervalTimer(raw, countdown: 3))
        let phases = timer.phases.map { p in
            var fields: [String: Any] = ["kind": p.kind, "seconds": p.seconds, "block": p.block,
                                         "repeat": p.repetition, "repeats": p.repeats]
            fields["label"] = p.label
            fields["round"] = p.round
            fields["rounds"] = p.rounds
            return fields
        }
        let run = IntervalRun(at: 0)
        let samples = (0...(timer.seconds + 1)).map { i in
            let p = run.reading(timer, at: Int64(i * 1000))
            return [p.index, p.left, p.remaining, p.completed ? 1 : 0]
        }
        result[name] = ["phases": phases, "samples": samples, "kind": timer.resultKind, "rounds": timer.emomRounds]
    }
    try JSONSerialization.data(withJSONObject: result).write(to: directory.appendingPathComponent("clocks.json"))
}

extension WorkoutStoreTests {
    func testIntervalNativeAndImportedWebReplay() async throws {
        let directory = ProcessInfo.processInfo.environment["INTERVAL_REPLAY_DIR"].map { URL(fileURLWithPath: $0) }
        let url = try temporaryStoreURL()
        let native = try WorkoutStore(url: url)
        try await native.command(in: .local) { try createIntervals($0) }
        let data: Data
        if let directory {
            try exportClocks(directory)
            data = try Data(contentsOf: directory.appendingPathComponent("web.json"))
        } else {
            let files = try await native.programFiles(in: .local)
            data = try await native.exportProgram(XCTUnwrap(files.first), at: 150)
        }
        let importedURL = try temporaryStoreURL()
        let imported = try WorkoutStore(url: importedURL)
        let preview = try await imported.previewProgramImport(data, in: .local)
        let copy = try await imported.confirmProgramImport(preview, TrainingWrite(at: 160, ids: IntervalIDs())).id
        try await imported.command(in: .local) { tx in
            XCTAssertNil(try tx.trainingSnapshot().program)
            try tx.activate(copy, stamp("activate", 170))
        }
        for (id, source, name) in [(RecordKey("p"), url, "native"), (copy, importedURL, "imported")] {
            let store = try WorkoutStore(url: source)
            let observations = try await store.command(in: .local) { tx in
                var observations = [String: Observation]()
                let progress = try tx.trainingProgram(id).progress
                try tx.startWorkout(program: id, day: XCTUnwrap(progress.days.first).id, week: 1, stamp("start", 200))
                for (index, pair) in timers.enumerated() {
                    let (title, raw) = pair
                    let ex = try XCTUnwrap(progress.exercises.first { $0["name"].text == title })
                    XCTAssertEqual(ex["timer"], raw)
                    XCTAssertFalse(ex.has("startWeight") || ex.has("perSide") || ex.has("lastSet"))
                    let slot = SlotID.plan(ex.id, week: 1, set: 1)
                    let time = Int64(index + 1) * 600000 + (title == "Mixed" ? 600000 : 0)
                    if title == "Mixed" {
                        observations["OnTime"] = try drive(tx, "OnTime", raw: raw, slot: slot, at: time - 600000)
                        XCTAssertEqual(try tx.session()?.interval?.draft, .time(seconds: 280))
                    }
                    observations[title] = try drive(tx, title, raw: raw, slot: slot, at: time)
                    let draft = try XCTUnwrap(tx.session()?.interval?.draft)
                    let actual: IntervalActual
                    switch draft {
                    case .tabata: actual = .tabata(lowest: 12)
                    case .amrap(let rounds, _): actual = .amrap(rounds: rounds, extraReps: 2)
                    default: actual = draft
                    }
                    try tx.logSet(target: reviewed(tx), plan: slot, interval: actual, stamp("log-\(index)", time + 500000))
                    if title == "Mixed" {
                        try tx.skipSet(plan: SlotID.plan(ex.id, week: 1, set: 2), stamp("skip", time + 510000))
                    }
                }
                for (index, ex) in try progress.sortedExercises(day: XCTUnwrap(progress.days.first).id, week: 1).enumerated()
                    where ex.phoneMetric != .interval {
                    let slot = SlotID.plan(ex.id, week: 1, set: 1)
                    let write = stamp("other-\(index)", 3600000 + Int64(index))
                    switch ex.phoneMetric {
                    case .weighted: try tx.logSet(plan: slot, weight: 20, reps: 12, write)
                    case .repsOnly: try tx.logSet(plan: slot, reps: 8, write)
                    case .time: try tx.logSet(plan: slot, seconds: 45, write)
                    default: XCTFail()
                    }
                }
                try tx.finishWorkout(stamp("finish", 3700000))
                XCTAssertEqual(try tx.trainingProgram(id).progress.currentWeek, 2)
                XCTAssertEqual(try tx.pendingKeys(.setLogs).count, 8)
                return observations
            }
            if let directory {
                try JSONEncoder().encode(observations).write(to: directory.appendingPathComponent(name + "-results.json"))
            }
            let reopened = try WorkoutStore(url: source)
            try await reopened.command(in: .local) { tx in
                let items = try tx.workoutHistory(LocalDates(calendar: .current)).exerciseHistories
                XCTAssertEqual(items.first { $0.name == "Bike" }?.best, 12)
                XCTAssertEqual(items.first { $0.name == "Minute" }?.bestRounds?.rounds, 4)
                XCTAssertEqual(items.first { $0.name == "Circuit" }?.bestRounds?.rounds, 3)
                XCTAssertEqual(items.first { $0.name == "Circuit" }?.bestRounds?.extra, 2)
                XCTAssertEqual(items.first { $0.name == "Mixed" }?.longest, 487)
            }
            let entries = try await reopened.programFiles(in: .local)
            let file = try await reopened.exportProgram(XCTUnwrap(entries.first), at: 3800000)
            if let directory { try file.write(to: directory.appendingPathComponent(name + ".json")) }
        }
    }
}

extension WorkoutStoreTests {
    func testIntervalChangedTimerPlanMetricAndSpaceCannotStartFillOrSubmit() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let writer = try WorkoutStore(url: url)
        let id: RecordKey = "e:w1:s1"
        let first = try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Timer", stamp("day"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(tabata), stamp("e"))
            let target = try reviewed(tx)
            let foreign = WorkoutTarget(space: home, revision: target.revision)
            XCTAssertThrowsError(try tx.interval(.start(.tabata(lowest: 1)), target: foreign, plan: id, at: 120))
            XCTAssertThrowsError(try tx.interval(.start(.tabata(lowest: 1), countdown: 4), target: target, plan: id, at: 120))
            XCTAssertThrowsError(try tx.interval(.start(.emom(rounds: 1)), target: target, plan: id, at: 120))
            try tx.interval(.start(.tabata(lowest: 1)), target: target, plan: id, at: 120)
            return try reviewed(tx)
        }
        try await writer.command(in: .local) { tx in
            try tx.revise(.exercises, payload(tx, .exercises, "e"), stamp("edit", 200)) { $0["timer"] = emom }
        }
        let next = try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.interval(.useResult, target: first, plan: id, at: 100000))
            let next = try reviewed(tx)
            XCTAssertNil(try tx.session()?.interval)
            XCTAssertThrowsError(try tx.logSelectedSet(first, plan: id, interval: .tabata(lowest: 4), stamp()))
            XCTAssertThrowsError(try tx.logSet(target: next, plan: id, interval: .tabata(lowest: 4), stamp()))
            XCTAssertThrowsError(try tx.logSet(target: next, plan: id, seconds: 4, stamp()))
            for n in [-1, 100001, Double.nan, Double.infinity] {
                XCTAssertThrowsError(try tx.logSelectedSet(next, plan: id, interval: .emom(rounds: n), stamp()))
            }
            try tx.interval(.start(.emom(rounds: 6)), target: next, plan: id, at: 110000)
            return try reviewed(tx)
        }
        try await writer.command(in: .local) { tx in
            try tx.revise(.setPlans, payload(tx, .setPlans, id), stamp("edit", 120000)) { $0["goalTime"] = 10 }
        }
        let reopened = try WorkoutStore(url: url)
        let changed = try await reopened.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.interval(.control(.pause), target: next, plan: id, at: 121000))
            let target = try reviewed(tx)
            XCTAssertNil(try tx.session()?.interval)
            try tx.interval(.start(.emom(rounds: 5)), target: target, plan: id, at: 122000)
            try tx.interval(.cancel, target: reviewed(tx), plan: id, at: 123000)
            XCTAssertEqual(try tx.session()?.interval?.draft, .emom(rounds: 5))
            return try reviewed(tx)
        }
        try await writer.command(in: .local) { tx in
            try tx.revise(.exercises, payload(tx, .exercises, "e"), stamp("edit", 124000)) {
                $0["timer"] = nil
                $0["metric"] = "time"
            }
        }
        try await reopened.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.interval(.start(.emom(rounds: 6)), target: changed, plan: id, at: 125000))
            XCTAssertThrowsError(try tx.logSelectedSet(changed, plan: id, interval: .emom(rounds: 5), stamp()))
            XCTAssertThrowsError(try tx.logSet(target: changed, plan: id, seconds: 20, stamp()))
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            try tx.logSet(target: reviewed(tx), plan: id, seconds: 20, stamp("timed", 126000))
            XCTAssertNil(try tx.session()?.interval)
        }
    }

    func testIntervalRepeatOneOffAndRankRoundsBeforeExtrasWithoutCountingThemAsReps() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let day = try await store.command(in: .local) { tx in
            let day = try tx.startOneOff(name: "AMRAP", stamp("day"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(amrap, sets: 5), stamp("e"))
            for (i, score) in [(3, 1), (3, 4), (2, 70), (0, 0)].enumerated() {
                let slot = SlotID.plan("e", week: 1, set: i + 1)
                try tx.logSelectedSet(reviewed(tx), plan: slot,
                                      interval: .amrap(rounds: Double(score.0), extraReps: Double(score.1)),
                                      stamp("log-\(i)", Int64(120 + i)))
            }
            try tx.skipSet(plan: "e:w1:s5", stamp("skip", 140))
            XCTAssertFalse(try payload(tx, .setLogs, "skip").has("actualRounds"))
            XCTAssertEqual(try payload(tx, .setLogs, "log-3")["actualReps"], 0)
            XCTAssertEqual(try payload(tx, .setLogs, "log-3")["actualRounds"], 0)
            try tx.finishWorkout(stamp("finish", 150))
            return day
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let item = try XCTUnwrap(tx.workoutHistory(LocalDates(calendar: .current)).exerciseHistories.first)
            XCTAssertEqual(item.bestRounds?.rounds, 3)
            XCTAssertEqual(item.bestRounds?.extra, 4)
            XCTAssertNil(item.best)
            try tx.startOneOff(name: "Again", from: day, TrainingWrite(at: 200, ids: IntervalIDs()))
            let snapshot = try tx.trainingSnapshot()
            XCTAssertEqual(snapshot.workout?.exercises.first?["timer"], amrap)
            XCTAssertNotEqual(snapshot.workout?.exercises.first?.id, "e")
            XCTAssertNil(snapshot.session?.interval)
            XCTAssertEqual(snapshot.workout?.logs.count, 0)
        }
    }
}

extension WorkoutStoreTests {
    func testIntervalDelayedWakeAndPausedSkipCue() throws {
        let mixed = try XCTUnwrap(IntervalTimer(hiit, countdown: 3))
        var run = IntervalRun(at: 0)
        let late = run.reading(mixed, at: 490000)
        XCTAssertEqual(late.seconds, 487)
        XCTAssertEqual(late.remaining, 0)
        XCTAssertEqual(late.index, mixed.phases.count - 1)
        let timer = try XCTUnwrap(IntervalTimer(tabata))
        var cues = IntervalCues()
        XCTAssertEqual(cues.observe(run.reading(timer, at: 0)), [.work])
        XCTAssertTrue(run.apply(.pause, timer: timer, at: 1000))
        XCTAssertEqual(cues.observe(run.reading(timer, at: 1000)), [])
        XCTAssertTrue(run.apply(.skip(index: 0), timer: timer, at: 2000))
        XCTAssertEqual(cues.observe(run.reading(timer, at: 2000)), [])
        XCTAssertEqual(cues.observe(run.reading(timer, at: 2500), silent: true), [])
        XCTAssertTrue(run.apply(.resume, timer: timer, at: 3000))
        XCTAssertEqual(cues.observe(run.reading(timer, at: 3000)), [.rest])
        XCTAssertEqual(cues.observe(run.reading(timer, at: 3100)), [])
        // Resume the app during the second work interval. Don't play
        // a missed phase transition or countdown on the next refresh.
        XCTAssertEqual(cues.observe(run.reading(timer, at: 30000), silent: true), [])
        XCTAssertEqual(cues.observe(run.reading(timer, at: 30100)), [])
    }
}

extension WorkoutStoreTests {
    func testIntervalFirstFinishRollsBackRetriesAndFreezesAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let id: RecordKey = "e:w1:s1"
        let running = try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Test", stamp("day"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(hiit), stamp("e"))
            try tx.interval(.start(.time(seconds: 250), countdown: 3), target: reviewed(tx), plan: id, at: 1000)
            return try reviewed(tx)
        }
        do {
            try await store.command(in: .local) { tx in
                XCTAssertThrowsError(try tx.interval(.observeFinish, target: running, plan: id, at: 283999))
                try tx.interval(.observeFinish, target: running, plan: id, at: 491000)
                throw Interrupted.offline
            }
            XCTFail("Finish should roll back")
        } catch Interrupted.offline {}
        let retry = try WorkoutStore(url: url)
        let finished = try await retry.command(in: .local) { tx in
            XCTAssertEqual(try reviewed(tx), running)
            XCTAssertEqual(try tx.session()?.interval?.run?.stopped, false)
            try tx.interval(.observeFinish, target: running, plan: id, at: 491000)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            return try reviewed(tx)
        }
        let reopened = try WorkoutStore(url: url)
        let editor = try await reopened.command(in: .local) { tx in
            let timer = try XCTUnwrap(IntervalTimer(hiit, countdown: 3))
            let run = try XCTUnwrap(tx.session()?.interval?.run)
            XCTAssertEqual(run.reading(timer, at: 0).seconds, 487)
            XCTAssertEqual(run.reading(timer, at: 900000).seconds, 487)
            XCTAssertThrowsError(try tx.interval(.observeFinish, target: finished, plan: id, at: 900000))
            XCTAssertThrowsError(try tx.interval(.useResult, target: running, plan: id, at: 900000))
            try tx.interval(.useResult, target: finished, plan: id, at: 900000)
            XCTAssertEqual(try tx.session()?.interval?.draft, .time(seconds: 487))
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            return try reviewed(tx)
        }
        let noted = try await reopened.command(in: .local) { tx in
            try tx.setWorkoutNote(editor, exercise: "e", text: "Note", stamp("note", 901000))
            XCTAssertEqual(try tx.session()?.interval?.draft, .time(seconds: 487))
            return try reviewed(tx)
        }
        try await reopened.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.logSet(target: editor, plan: id, interval: .time(seconds: 487), stamp()))
            try tx.logSet(target: noted, plan: id, interval: .time(seconds: 487), stamp("logged", 902000))
            XCTAssertEqual(try payload(tx, .setLogs, "logged")["actualTime"], 487)
        }
    }

    func testIntervalLongInterruptionCanDiscardOrCorrectBeforeLogging() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let id: RecordKey = "e:w1:s1"
        try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Test", stamp("day"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(hiit), stamp("e"))
            try tx.interval(.start(.time(seconds: 180)), target: reviewed(tx), plan: id, at: 1000)
            try tx.interval(.observeFinish, target: reviewed(tx), plan: id, at: Int64.max)
            try tx.interval(.cancel, target: reviewed(tx), plan: id, at: Int64.max)
            XCTAssertEqual(try tx.session()?.interval?.draft, .time(seconds: 180))
            try tx.interval(.start(.time(seconds: 180), countdown: 0), target: reviewed(tx), plan: id, at: 2000)
            try tx.interval(.observeFinish, target: reviewed(tx), plan: id, at: 100003000)
            try tx.interval(.useResult, target: reviewed(tx), plan: id, at: 100005000)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let draft = try XCTUnwrap(tx.session()?.interval?.draft)
            XCTAssertEqual(draft, .time(seconds: 100001))
            XCTAssertThrowsError(try tx.logSet(target: reviewed(tx), plan: id, interval: draft, stamp()))
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            try tx.logSet(target: reviewed(tx), plan: id, interval: .time(seconds: 280), stamp("log", 100006000))
            XCTAssertEqual(try payload(tx, .setLogs, "log")["actualTime"], 280)
        }
    }
}

extension WorkoutStoreTests {
    func testGymFloorFocusCannotSilentlyDiscardIntervalResult() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let plan: RecordKey = "e:w1:s1"
        try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Mixed", stamp("d"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(amrap), stamp("e"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(amrap, name: "Other", sets: 2), stamp("other"))
            try tx.interval(.start(.amrap(rounds: 0, extraReps: 2)), target: reviewed(tx), plan: plan, at: 1000)
            XCTAssertNil(try tx.trainingSnapshot().intervalDeparture(to: "other"))
            XCTAssertThrowsError(try tx.focusExercise("other", target: reviewed(tx)))
            try tx.interval(.control(.addRound), target: reviewed(tx), plan: plan, at: 12000)
            try tx.interval(.useResult, target: reviewed(tx), plan: plan, at: 500000)
        }
        let reopened = try WorkoutStore(url: url)
        let review = try await reopened.command(in: .local) { tx in
            let target = try reviewed(tx)
            XCTAssertThrowsError(try tx.focusExercise("other", target: target))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, plan)
            XCTAssertEqual(try tx.session()?.interval?.draft, .amrap(rounds: 1, extraReps: 2))
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            XCTAssertNil(try tx.trainingSnapshot().intervalDeparture(to: "e"))
            return try XCTUnwrap(tx.trainingSnapshot().intervalDeparture(to: "other"))
        }

        // Roll back after changing focus. Reopen and retry against the original result.
        do {
            try await reopened.command(in: .local) { tx in
                try tx.discardIntervalAndFocus(review)
                XCTAssertNil(try tx.session()?.interval)
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        let retry = try WorkoutStore(url: url)
        try await retry.command(in: .local) { tx in
            XCTAssertEqual(try tx.session()?.interval?.draft, .amrap(rounds: 1, extraReps: 2))
            try tx.discardIntervalAndFocus(review)
            let other = try tx.trainingSnapshot()
            XCTAssertEqual(other.workout?.next?.id, "other:w1:s1")
            XCTAssertNil(other.session?.interval)
            try tx.focusExercise("e", target: XCTUnwrap(other.target))
            XCTAssertNil(try tx.trainingSnapshot().session?.interval)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
        }
    }

    func testGymFloorDepartureRetryRejectsChangedSourceDestinationAndNewDraft() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let plan: RecordKey = "e:w1:s1"
        let review = try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Mixed", stamp("d"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(amrap), stamp("e"))
            try tx.addWorkoutExercise(reviewed(tx), input: prescription(amrap, name: "Other", sets: 2), stamp("other"))
            try tx.interval(.start(.amrap(rounds: 0, extraReps: 2)), target: reviewed(tx), plan: plan, at: 1000)
            try tx.interval(.useResult, target: reviewed(tx), plan: plan, at: 500000)
            return try XCTUnwrap(tx.trainingSnapshot().intervalDeparture(to: "other"))
        }
        // Remote changes need not bump the local workout revision. In
        // particular, removing s1 must not redirect confirmation to s2.
        for id in ["e:w1:s1", "other:w1:s1"] {
            do {
                try await store.command(in: .local) { tx in
                    try tx.revise(.setPlans, payload(tx, .setPlans, RecordKey(id)), stamp("changed", 501000)) {
                        if id == "other:w1:s1" { $0["deletedAt"] = 501000 }
                    }
                    XCTAssertThrowsError(try tx.discardIntervalAndFocus(review))
                    XCTAssertEqual(try tx.session()?.interval?.draft, .amrap(rounds: 0, extraReps: 2))
                    throw Interrupted.offline
                }
                XCTFail()
            } catch Interrupted.offline {}
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.discardIntervalAndFocus(review)
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        let peer = try WorkoutStore(url: url)
        try await peer.command(in: .local) { tx in
            try tx.interval(.start(.amrap(rounds: 0, extraReps: 7)), target: reviewed(tx), plan: plan, at: 510000)
            XCTAssertThrowsError(try tx.discardIntervalAndFocus(review))
            try tx.interval(.useResult, target: reviewed(tx), plan: plan, at: 1000000)
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.discardIntervalAndFocus(review))
            let latest = try tx.trainingSnapshot()
            XCTAssertEqual(latest.workout?.next?.id, plan)
            XCTAssertEqual(latest.session?.interval?.draft, .amrap(rounds: 0, extraReps: 7))
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
        }
        // Commit a source change independently. A stale confirmation cannot
        // move focus, but reloading retires the now-incompatible draft.
        let current = try await store.command(in: .local) { tx in
            try XCTUnwrap(tx.trainingSnapshot().intervalDeparture(to: "other"))
        }
        try await peer.command(in: .local) { tx in
            try tx.revise(.setPlans, payload(tx, .setPlans, plan), stamp("changed", 1001000)) { _ in }
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.discardIntervalAndFocus(current))
            XCTAssertEqual(try tx.session()?.interval?.draft, .amrap(rounds: 0, extraReps: 7))
            let refreshed = try tx.trainingSnapshot()
            XCTAssertNil(refreshed.session?.interval)
            XCTAssertEqual(refreshed.workout?.next?.id, plan)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
        }
    }
}
