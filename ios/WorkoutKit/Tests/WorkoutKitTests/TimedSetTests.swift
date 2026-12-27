import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct TimedIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

private let hold = PhoneMetric.time.exerciseInput(
    name: "Hold", sets: 3, range: "30s-45s", restSeconds: 90, unit: "kg", increment: nil,
    progression: "double_progression", startWeight: 42, repsPerSide: true, lastSet: "failure", notes: "Steady")

private func createTimedDay(_ tx: borrowing StoreCommand) throws {
    _ = try tx.createProgram(name: "Timed", weeks: 2, stamp("p"))
    try tx.activate("p", stamp())
    try tx.addDay(program: "p", name: "Mixed", stamp("d"))
    try tx.addExercise(program: "p", day: "d", input: hold, stamp("hold", 110))
    let reps = PhoneMetric.repsOnly.exerciseInput(
        name: "Chin-up", sets: 1, range: "8-15", restSeconds: 90, unit: "kg", increment: nil,
        progression: "double_progression", startWeight: nil, repsPerSide: nil, lastSet: "", notes: "")
    try tx.addExercise(program: "p", day: "d", input: reps, stamp("r", 120))
    try tx.linkToNext(program: "p", day: "d", week: 1, exercise: "hold", next: "r", link: true, stamp("pair", 130))
    let row = PhoneMetric.weighted.exerciseInput(
        name: "Row", sets: 1, range: "8-12", restSeconds: 90, unit: "kg", increment: nil,
        progression: "double_progression", startWeight: 20, repsPerSide: nil, lastSet: "", notes: "")
    try tx.addExercise(program: "p", day: "d", input: row, stamp("w", 140))
}

extension WorkoutStoreTests {
    func testTimedSetClockDoesNotCompleteAtGoalAndFillsOnlyOnStop() {
        var timer = SetTimer()
        XCTAssertNil(timer.stop(at: 100))
        XCTAssertEqual(timer.start(at: 100, countdown: 5, goal: 1.5), [])
        XCTAssertEqual(timer.tick(at: 2100, goal: 1.5), [.ready(3)])
        XCTAssertEqual(timer.tick(at: 2150, goal: 1.5), [])
        XCTAssertEqual(timer.tick(at: 3101, goal: 1.5), [.ready(2)])
        XCTAssertEqual(timer.tick(at: 5099, goal: 1.5), [.ready(1)])
        XCTAssertNil(timer.stop(at: 5099))
        XCTAssertEqual(timer.start(at: 10000, countdown: 3, goal: 1.5), [.ready(3)])
        XCTAssertEqual(timer.tick(at: 13000, goal: 1.5), [.start])
        XCTAssertEqual(timer.tick(at: 14999, goal: 1.5), [])
        XCTAssertEqual(timer.tick(at: 15000, goal: 1.5), [.goal])
        XCTAssertTrue(timer.running)
        XCTAssertEqual(timer.tick(at: 80000, goal: 1.5), [])
        XCTAssertEqual(timer.stop(at: 80999), 67)
        XCTAssertFalse(timer.running)
        XCTAssertEqual(timer.start(at: 90000, countdown: 0, goal: 0), [.goal])
        XCTAssertEqual(timer.stop(at: 90001), 0)
        XCTAssertEqual(timer.start(at: 99999, countdown: 0, goal: nil), [])
        XCTAssertEqual(timer.tick(at: 120000, goal: nil), [])
        XCTAssertEqual(SetTimer.actual(draft: nil, goal: 12.3456), 12.3456)
        XCTAssertEqual(SetTimer.actual(draft: "12,3456", goal: nil), 12.35)
        XCTAssertEqual(SetTimer.actual(draft: "", goal: 45), 0)
        XCTAssertNil(SetTimer.actual(draft: "100001", goal: 45))
        XCTAssertEqual(SetTimer.step(4, up: false), 0)
        XCTAssertEqual(SetTimer.step(20.127, up: true), 25.13)
        XCTAssertEqual(SetTimer.step(99999, up: true), 100000)
        XCTAssertEqual(RepRange("1m-2m")?.maximum, 120)
        XCTAssertEqual(RepRange("30–45s")?.seconds, true)
    }

    func testTimedSetNativeAndImportedWebReplay() async throws {
        let directory = ProcessInfo.processInfo.environment["REPS_REPLAY_DIR"].map { URL(fileURLWithPath: $0) }
        let url = try temporaryStoreURL()
        let native = try WorkoutStore(url: url)
        try await native.command(in: .local) { try createTimedDay($0) }
        let data: Data
        if let directory {
            data = try Data(contentsOf: directory.appendingPathComponent("timed-web.json"))
        } else {
            let files = try await native.programFiles(in: .local)
            data = try await native.exportProgram(XCTUnwrap(files.first), at: 150)
        }
        let importedURL = try temporaryStoreURL()
        let imported = try WorkoutStore(url: importedURL)
        let preview = try await imported.previewProgramImport(data, in: .local)
        let copy = try await imported.confirmProgramImport(preview, TrainingWrite(at: 160, ids: TimedIDs())).id
        try await imported.command(in: .local) { tx in
            XCTAssertNil(try tx.trainingSnapshot().program)
            try tx.activate(copy, stamp("activate", 170))
        }
        for (id, source, name) in [(RecordKey("p"), url, "timed-native"), (copy, importedURL, "timed-import")] {
            let store = try WorkoutStore(url: source)
            try await store.command(in: .local) { tx in
                let progress = try tx.trainingProgram(id).progress
                let ex = try XCTUnwrap(progress.exercises.first { $0.phoneMetric == .time })
                XCTAssertFalse(ex.has("startWeight") || ex.has("bar"))
                XCTAssertEqual(Equipment.perSide(of: ex)["amount"], true)
                func slot(_ n: Int, _ week: Int = 1) -> RecordKey { SlotID.plan(ex.id, week: week, set: n) }
                XCTAssertEqual(try payload(tx, .setPlans, slot(1))["goalTime"], 45)
                try tx.setGoal(program: id, plan: slot(1, 2), seconds: 7, future: false, stamp("later", 180))
                try tx.setGoal(program: id, plan: slot(1), seconds: 0, future: true, stamp("zero", 190))
                XCTAssertEqual(try payload(tx, .setPlans, slot(1, 2))["goalTime"], 0)
                XCTAssertFalse(try payload(tx, .setPlans, slot(1, 2)).has("override"))
                try tx.clearGoal(program: id, plan: slot(1), metric: .time, stamp("reset", 200))
                XCTAssertEqual(try payload(tx, .setPlans, slot(1, 2))["goalTime"], 45)
                try tx.setGoal(program: id, plan: slot(1), seconds: 30.5, future: true, stamp("chosen", 210))
                try tx.startWorkout(program: id, day: XCTUnwrap(progress.days.first).id, week: 1, stamp("start", 220))
                try tx.logSet(plan: slot(1), seconds: 0, stamp("zero", 230))
                XCTAssertNil(try tx.session()?.rest)
                let reps = try XCTUnwrap(progress.exercises.first { $0.phoneMetric == .repsOnly })
                try tx.logSet(plan: SlotID.plan(reps.id, week: 1, set: 1), reps: 8, stamp("count", 240))
                XCTAssertNotNil(try tx.session()?.runningRest)
                try tx.skipSet(plan: slot(2), stamp("skip", 250))
                try tx.logSet(plan: slot(3), seconds: 61.25, stamp("held", 260))
                let row = try XCTUnwrap(progress.exercises.first { $0.phoneMetric == .weighted })
                try tx.logSet(plan: SlotID.plan(row.id, week: 1, set: 1), weight: 20, reps: 12, stamp("load", 270))
                try tx.finishWorkout(stamp("finish", 280))
                XCTAssertEqual(try tx.trainingProgram(id).progress.currentWeek, 2)
                XCTAssertEqual(try payload(tx, .setPlans, slot(1, 2))["goalTime"].number, 30.5)
                XCTAssertThrowsError(try tx.setGoal(program: id, plan: slot(1), seconds: 9, future: false, stamp()))
                XCTAssertEqual(try payload(tx, .setLogs, "held")["type"], "failure")
                for key: RecordKey in ["zero", "skip", "held"] {
                    let log = try payload(tx, .setLogs, key)
                    XCTAssertEqual(log["done"] == true, key != "skip")
                    XCTAssertEqual(log.has("actualTime"), key != "skip")
                    XCTAssertFalse(log.has("actualWeight") || log.has("actualReps") || log.has("actualRounds"))
                }
                XCTAssertEqual(try tx.pendingKeys(.setLogs).count, 5)
            }
            let reopened = try WorkoutStore(url: source)
            try await reopened.command(in: .local) { tx in
                let history = try tx.workoutHistory(LocalDates(calendar: .current))
                let item = try XCTUnwrap(history.exerciseHistories.first { $0.metric == "time" })
                XCTAssertEqual(item.sessions.first?.logs.map { $0["actualTime"].number }, [0, 61.25])
                XCTAssertEqual(item.timeSuggestions.last, 61.25)
                XCTAssertNil(item.timeSuggestions.best)
                XCTAssertNil(item.suggestions.last)
            }
            let entries = try await reopened.programFiles(in: .local)
            let file = try await reopened.exportProgram(XCTUnwrap(entries.first), at: 300)
            if let directory { try file.write(to: directory.appendingPathComponent(name + ".json")) }
        }
    }
}

extension WorkoutStoreTests {
    func testTimedSetRollbackRetryStaleTargetPauseUndoAndIsolation() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let first: RecordKey = "hold:w1:s1", later: RecordKey = "hold:w1:s3"
        let before = try await store.command(in: .local) { tx in
            try tx.insert(.accountSettings, ["id": "settings", "updatedAt": 1, "countdown": 5])
            try createTimedDay(tx)
            for n in [-1.0, 100001, .nan, .infinity] {
                XCTAssertThrowsError(try tx.setGoal(program: "p", plan: first, seconds: n, future: false, stamp()))
            }
            XCTAssertThrowsError(try tx.setGoal(program: "p", plan: first, reps: 3, future: false, stamp()))
            XCTAssertThrowsError(try tx.setGoal(program: "p", plan: "r:w1:s1", seconds: 3, future: false, stamp()))
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 150))
            let snapshot = try tx.trainingSnapshot()
            XCTAssertEqual(snapshot.countdown, 5)
            return try XCTUnwrap(snapshot.target)
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.logSet(target: before, plan: first, seconds: 12, stamp("fail", 200))
                throw Interrupted.offline
            }
            XCTFail("Expected rollback")
        } catch Interrupted.offline {}
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.trainingSnapshot().target, before)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            for n in [-1.0, 100001, .nan, .infinity] {
                XCTAssertThrowsError(try tx.logSet(target: before, plan: first, seconds: n, stamp()))
            }
            let wrong = WorkoutTarget(space: home, revision: before.revision)
            XCTAssertThrowsError(try tx.logSelectedSet(wrong, plan: first, seconds: 9, stamp())) {
                XCTAssertEqual($0 as? StoreError, .wrongSpace)
            }
            try tx.logSet(target: before, plan: first, seconds: 12, stamp("retry", 210))
            XCTAssertThrowsError(try tx.logSet(target: before, plan: first, seconds: 12, stamp()))
            try tx.logSet(plan: "r:w1:s1", reps: 10, stamp("reps", 220))
            let rest = try XCTUnwrap(tx.session()?.rest)
            try tx.pauseWorkout(stamp("pause", 230))
            let paused = try XCTUnwrap(tx.trainingSnapshot().target)
            XCTAssertThrowsError(try tx.logSelectedSet(paused, plan: later, seconds: 12, stamp()))
            try tx.resumeWorkout(stamp("resume", 1230))
            XCTAssertEqual(try tx.session()?.rest?.deadline, rest.deadline + 1000)
            let fresh = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.logSelectedSet(fresh, plan: later, seconds: 100000, stamp("selected", 1300))
        }
        let again = try WorkoutStore(url: url)
        try await again.command(in: .local) { tx in
            XCTAssertEqual(try payload(tx, .setLogs, "selected")["actualTime"], 100000)
            try tx.undoLastSet(sequence: XCTUnwrap(tx.session()?.undoSequence), stamp("undo", 1400))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.logs.count, 2)
            XCTAssertNil(try tx.trainingSnapshot().workout?.logs[later])
            try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), stamp("discard", 1500))
            XCTAssertNil(try tx.session())
        }
    }

    func testTimedSetChangedPlanSameIDAndMetricBothDirections() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let plan: RecordKey = "hold:w1:s1"
        let old = try await store.command(in: .local) { tx in
            try createTimedDay(tx)
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 150))
            let old = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.revise(.setPlans, payload(tx, .setPlans, plan), stamp("edit", 160)) {
                $0["override"] = ["time": 62, "propagate": false]
            }
            return old
        }
        let again = try WorkoutStore(url: url)
        try await again.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.logSet(target: old, plan: plan, seconds: 45, stamp()))
            XCTAssertThrowsError(try tx.logSelectedSet(old, plan: plan, seconds: 45, stamp()))
            XCTAssertThrowsError(try tx.skipSet(target: old, plan: plan, stamp()))
            for metric: RecordValue in ["reps_only", "time", "weight_reps", "time"] {
                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                try tx.revise(.exercises, payload(tx, .exercises, "hold"), stamp("changed", 170)) {
                    $0["metric"] = metric
                }
                XCTAssertThrowsError(try tx.logSet(target: target, plan: plan, seconds: 1, stamp()))
                XCTAssertThrowsError(try tx.logSet(target: target, plan: plan, reps: 1, stamp()))
                XCTAssertThrowsError(try tx.logSelectedSet(target, plan: plan, weight: 1, reps: 1, stamp()))
                XCTAssertThrowsError(try tx.logSelectedSet(target, plan: plan, seconds: 1, stamp()))
                XCTAssertThrowsError(try tx.skipSet(target: target, plan: plan, stamp()))
                XCTAssertThrowsError(try tx.quickSwap(target, exercise: "hold", name: "Other", startWeight: nil, stamp()))
                XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            }
            let fresh = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.logSet(target: fresh, plan: plan, seconds: 62, stamp("good", 210))
            XCTAssertEqual(try payload(tx, .setLogs, "good")["actualTime"], 62)
        }
    }

    func testTimedSetOneOffGiveBackRepeatAndHistory() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Core", stamp("core"))
            try tx.addWorkoutExercise(XCTUnwrap(tx.trainingSnapshot().target), input: hold, stamp("hold"))
            try tx.logSet(plan: "hold:w1:s1", seconds: 77, stamp("best", 110))
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            XCTAssertThrowsError(try tx.quickSwap(target, exercise: "hold", name: "Plank", startWeight: 5, stamp()))
            try tx.quickSwap(target, exercise: "hold", name: "Plank", startWeight: nil, stamp("plank", 120))
            XCTAssertEqual(try payload(tx, .exercises, "plank").phoneMetric, .time)
            try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "plank", TrainingWrite(at: 130, ids: TimedIDs()))
            try tx.skipSet(plan: XCTUnwrap(tx.trainingSnapshot().workout?.next).id, stamp("skip", 140))
            try tx.logSet(plan: XCTUnwrap(tx.trainingSnapshot().workout?.next).id, seconds: 0, stamp("attempt", 150))
            try tx.finishWorkout(stamp("finish", 160))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let source = try XCTUnwrap(tx.pastOneOffs().first?["dayId"].key)
            try tx.startOneOff(name: "Again", from: source, TrainingWrite(at: 180, ids: TimedIDs()))
            let today = try XCTUnwrap(tx.trainingSnapshot().workout)
            XCTAssertEqual(today.exercises.first?.phoneMetric, .time)
            XCTAssertEqual(today.exercises.first?["perSide"]["amount"], true)
            XCTAssertEqual(today.next?["goalTime"], 45)
            try tx.logSet(plan: XCTUnwrap(today.next).id, seconds: 32, stamp("last", 190))
            try tx.logSet(plan: XCTUnwrap(tx.trainingSnapshot().workout?.next).id, seconds: 90, stamp("warm", 200))
            try tx.revise(.setLogs, payload(tx, .setLogs, "warm"), stamp("changed", 210)) { $0["type"] = "warmup" }
            try tx.skipSet(plan: XCTUnwrap(tx.trainingSnapshot().workout?.next).id, stamp("skip2", 220))
            try tx.finishWorkout(stamp("finish2", 230))
            let item = try XCTUnwrap(tx.workoutHistory(LocalDates(calendar: .current)).exerciseHistories.first)
            XCTAssertEqual(item.sessions.count, 2)
            XCTAssertEqual(item.timeSuggestions.last, 32)
            XCTAssertEqual(item.timeSuggestions.best, 77)
        }
    }
}

extension WorkoutStoreTests {
    func testTimedSetMissedCountdownCuesOnlyStartInFirstSecond() {
        for ms in [0, 999, 1000, 15000] {
            var timer = SetTimer()
            XCTAssertEqual(timer.start(at: 0, countdown: 5, goal: 10), [])
            XCTAssertEqual(timer.tick(at: 2000, goal: 10), [.ready(3)])
            let now = 5000 + Int64(ms)
            let cues: [SetTimer.Cue] = ms < 1000 ? [.start] : ms >= 10000 ? [.goal] : []
            XCTAssertEqual(timer.tick(at: now, goal: 10), cues, "\(ms) ms after countdown")
            XCTAssertEqual(timer.elapsed, ms / 1000)
            XCTAssertEqual(timer.tick(at: now + 1, goal: 10), [])
            XCTAssertEqual(timer.tick(at: 22000, goal: 10), ms >= 10000 ? [] : [.goal])
            XCTAssertEqual(timer.stop(at: 22000), 17)
        }
        var timer = SetTimer()
        XCTAssertEqual(timer.start(at: 0, countdown: 0, goal: 4), [])
        XCTAssertEqual(timer.tick(at: 15000, goal: 4), [.goal])
        XCTAssertEqual(timer.tick(at: 16000, goal: 4), [])
    }

    func testTimedSetSiblingRemovalAdditionAndUnchangedTypeOnRetry() async throws {
        for explicit in [false, true] {
            for change in ["remove", "add", "edit"] {
                try await checkSiblingChange(change, explicit: explicit)
            }
        }
    }

    private func checkSiblingChange(_ change: String, explicit: Bool) async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        let plan: RecordKey = "hold:w1:s2", third: RecordKey = "hold:w1:s3"
        let (review, sibling) = try await store.command(in: home) { tx in
            _ = try tx.createProgram(name: "Timed", weeks: 1, stamp("p"))
            try tx.activate("p", stamp())
            try tx.addDay(program: "p", name: "Core", stamp("d"))
            try tx.addExercise(program: "p", day: "d", input: hold, stamp("hold"))
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 110))
            if !explicit { try tx.logSet(plan: "hold:w1:s1", seconds: 10, stamp("first", 120)) }
            let sibling = try payload(tx, .setPlans, third)
            if change == "add" {
                var fields = try XCTUnwrap(sibling.fields)
                fields["deletedAt"] = 130
                fields["updatedAt"] = 130
                try tx.acceptRemote(.setPlans, data: .object(fields))
            }
            let snapshot = try tx.trainingSnapshot()
            XCTAssertEqual(snapshot.workout?.next?.id, explicit ? "hold:w1:s1" : plan)
            return (try XCTUnwrap(snapshot.target), sibling)
        }
        @Sendable func submit(_ tx: borrowing StoreCommand, _ target: WorkoutTarget) throws {
            if explicit {
                try tx.logSelectedSet(target, plan: plan, seconds: 21, stamp("second", 150))
            } else {
                try tx.logSet(target: target, plan: plan, seconds: 21, stamp("second", 150))
            }
        }
        do {
            try await store.command(in: home) { tx in
                try submit(tx, review)
                XCTAssertEqual(try payload(tx, .setLogs, "second").has("type"), change == "add")
                throw Interrupted.offline
            }
            XCTFail("Expected rollback")
        } catch Interrupted.offline {}

        let (session, pending, fresh) = try await store.command(in: home) { tx in
            XCTAssertNil(try tx.record(.setLogs, id: "second"))
            XCTAssertEqual(try tx.trainingSnapshot().target, review)
            var fields = try XCTUnwrap(sibling.fields)
            fields["updatedAt"] = 140
            if change == "remove" { fields["deletedAt"] = 140 }
            if change == "edit" { fields["goalTime"] = 33 }
            try tx.acceptRemote(.setPlans, data: .object(fields))
            let current = try XCTUnwrap(tx.trainingSnapshot().target)
            XCTAssertEqual(review.revision, current.revision)
            return (try tx.session(), try tx.pendingKeys(.setLogs), current)
        }
        let reopened = try WorkoutStore(url: url)
        if change != "edit" {
            do {
                try await reopened.command(in: home) { tx in
                    try submit(tx, review)
                    let log = try payload(tx, .setLogs, "second")
                    XCTFail("Stale \(change), explicit \(explicit) committed type \(log["type"].text ?? "normal")")
                    throw Interrupted.offline
                }
                XCTFail("Stale submission succeeded")
            } catch WorkoutInputError.staleSet {} catch Interrupted.offline {}
        }
        try await reopened.command(in: home) { tx in
            XCTAssertEqual(try tx.session(), session)
            XCTAssertEqual(try tx.pendingKeys(.setLogs), pending)
            XCTAssertNil(try tx.record(.setLogs, id: "second"))
            // An unrelated sibling edit must still permit the original retry.
            try submit(tx, change == "edit" ? review : fresh)
            let log = try payload(tx, .setLogs, "second")
            XCTAssertEqual(log["type"].text, change == "remove" ? "failure" : nil)
            XCTAssertEqual(log["actualTime"], 21)
        }
    }
}
