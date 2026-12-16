import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private let gymLB = PlateSet(bar: 35, plates: [45, 25, 10, 5, 2.5])
private let gymKG = PlateSet(bar: 17.5, plates: [25, 20, 15, 10, 5, 2.5, 1.25])
private let gymTime: Int64 = 1_800_000_000_000

private func gymDay(_ tx: borrowing StoreCommand, start: Double? = 225) throws {
    _ = try tx.createProgram(name: "Gym", weeks: 2, stamp("p"))
    try tx.activate("p", stamp())
    try tx.addDay(program: "p", name: "Mixed", stamp("d"))
    for (name, metric, id) in [("Overhead press", PhoneMetric.weighted, "e"), ("Squat", .repsOnly, "r")] {
        let input = metric.exerciseInput(name: name, sets: 2, range: "8-12", restSeconds: 90,
            unit: "lb", increment: nil, progression: "double_progression", startWeight: start,
            repsPerSide: nil, lastSet: "", notes: "Cue", bar: metric == .weighted ? nil : "trap")
        try tx.addExercise(program: "p", day: "d", input: input, stamp(id, 120))
    }
    try tx.startWorkout(program: "p", day: "d", week: 1, stamp("session", 200))
}

private func ramp(_ snapshot: TrainingSnapshot) throws -> [WarmupStep] {
    let day = try XCTUnwrap(snapshot.workout)
    let exercise = try XCTUnwrap(day.exercises.first)
    let set = try XCTUnwrap(snapshot.equipment.plates(for: exercise))
    return try XCTUnwrap(snapshot.program).warmup(for: exercise, in: day, using: set)
}

extension WorkoutStoreTests {
    func testGymFloorSettingsOwnershipPendingRollbackRetryAndStaleEdits() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        let peer = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "countdown": 10,
                "createdAt": 5, "updatedAt": 10, "future": ["x": true], "workoutView": "combined"])
        }
        let review = try await store.command(in: home) { try $0.plateSettings() }
        XCTAssertEqual(review.unit, "kg")
        XCTAssertEqual(review.plates("lb"), .pounds)
        XCTAssertEqual(review.plates("kg"), .kilograms)
        try await peer.command(in: home) { tx in
            try tx.savePlates(["kg": gymKG], reviewing: tx.plateSettings(), stamp("a", 30))
        }
        do {
            try await store.command(in: home) { tx in
                try tx.savePlates(["lb": gymLB], reviewing: review, stamp("b", 40))
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.plateSettings().plates("lb"), .pounds)
            let earlier = try XCTUnwrap(tx.record(.accountSettings, id: "settings")?.pending)
            XCTAssertThrowsError(try tx.savePlates(["kg": .kilograms], reviewing: review, stamp()))
            for invalid in [PlateSet(bar: 0, plates: []), PlateSet(bar: 1001, plates: [10]),
                            PlateSet(bar: 0, plates: [10, 10]), PlateSet(bar: 0, plates: [0])] {
                XCTAssertThrowsError(try tx.savePlates(["lb": invalid], reviewing: review, stamp()))
            }
            try tx.savePlates(["lb": gymLB], reviewing: review, stamp("b", 40))
            try tx.settle(.accountSettings, id: "settings", pending: earlier)
            XCTAssertGreaterThan(try XCTUnwrap(tx.record(.accountSettings, id: "settings")?.pending), earlier)
            let row = try payload(tx, .accountSettings, "settings")
            XCTAssertEqual(row["createdAt"], 5)
            XCTAssertEqual(row["countdown"], 10)
            XCTAssertEqual(row["future"]["x"], true)
            XCTAssertEqual(row["workoutView"], "combined")
            XCTAssertTrue(try tx.pendingKeys(.exercises).isEmpty)
        }
        let reopened = try WorkoutStore(url: url)
        let shared = try await reopened.switchShownSpace(owner: home.owner, id: "second")
        try await reopened.command(in: shared) { tx in
            XCTAssertEqual(try tx.plateSettings().plates("lb"), gymLB)
            XCTAssertEqual(try tx.plateSettings().plates("kg"), gymKG)
            XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["settings"])
        }
        let other = try await reopened.switchShownSpace(owner: .account("lee"), id: "second")
        try await reopened.command(in: other) { tx in
            XCTAssertThrowsError(try tx.savePlates(["lb": gymLB], reviewing: review, stamp()))
            XCTAssertEqual(try tx.plateSettings().plates("lb"), .pounds)
            XCTAssertNil(try tx.settingsRow())
        }
    }

    func testGymFloorDeletedInventoryRequiresReviewAndStartsFresh() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "createdAt": 1, "updatedAt": 2,
                "plates": ["kg": ["bar": 12, "plates": .array([20, 10, .numeric(1.25)])]]])
            let review = try tx.plateSettings()
            let old = try XCTUnwrap(tx.settingsRow())
            try tx.revise(.accountSettings, old, stamp("delete", 3)) { $0["deletedAt"] = 3 }
            XCTAssertThrowsError(try tx.savePlates(["lb": gymLB], reviewing: review, stamp("edit", 4)))
            let fresh = try tx.plateSettings()
            XCTAssertEqual(fresh.unit, "lb")
            XCTAssertEqual(fresh.plates("kg"), .kilograms)
            try tx.savePlates(["lb": gymLB], reviewing: fresh, stamp("save", 5))
            let row = try XCTUnwrap(tx.settingsRow())
            XCTAssertEqual(row["createdAt"], 1)
            XCTAssertFalse(row.has("deletedAt"))
            XCTAssertFalse(row.has("unit"))
            XCTAssertFalse(row["plates"].has("kg"))
            XCTAssertEqual(try tx.plateSettings().plates("lb"), gymLB)
        }
    }

    func testGymFloorTickNavigationRelaunchAndNoTrainingWrites() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { try gymDay($0) }
        let original = try await store.command(in: .local) { try $0.trainingSnapshot() }
        let steps = try ramp(original)
        XCTAssertEqual(steps.map(\.load.total), [45, 110, 155, 190])
        XCTAssertEqual(steps.map(\.reps), [10, 5, 3, 1])
        XCTAssertEqual(steps[1].load.perSide, [25, 5, 2.5])
        let target = try XCTUnwrap(original.target)
        do {
            try await store.command(in: .local) { tx in
                try tx.toggleWarmup(0, exercise: "e", steps: steps, target: target)
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.session()?.ticks(for: "e"), [])
            try tx.toggleWarmup(0, exercise: "e", steps: steps, target: target)
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.toggleWarmup(0, exercise: "e", steps: steps, target: target))
            try tx.toggleWarmup(1, exercise: "e", steps: steps, target: XCTUnwrap(tx.trainingSnapshot().target))
        }
        try await store.command(in: .local) { tx in
            try tx.focusExercise("r", target: XCTUnwrap(tx.trainingSnapshot().target))
            let snapshot = try tx.trainingSnapshot()
            XCTAssertEqual(snapshot.workout?.next?["exerciseId"], "r")
            XCTAssertNil(snapshot.equipment.plates(for: try XCTUnwrap(snapshot.workout?.exercises.last)))
            XCTAssertFalse(try payload(tx, .exercises, "r").has("bar"))
            XCTAssertEqual(snapshot.session?.ticks(for: "r"), [])
            XCTAssertThrowsError(try tx.toggleWarmup(1, exercise: "r", steps: steps, target: XCTUnwrap(snapshot.target)))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            try tx.focusExercise("e", target: XCTUnwrap(tx.trainingSnapshot().target))
            let snapshot = try tx.trainingSnapshot()
            XCTAssertEqual(snapshot.session?.ticks(for: "e"), [0, 1])
            XCTAssertEqual(snapshot.program?.allPlans, original.program?.allPlans)
            XCTAssertEqual(snapshot.program?.recommendations, original.program?.recommendations)
            XCTAssertNil(snapshot.session?.undoSequence)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            XCTAssertTrue(try tx.pendingKeys(.workouts).isEmpty)
            XCTAssertNil(try tx.settingsRow())
        }
        try await reopened.command(in: .local) { tx in
            let state = try tx.trainingSnapshot()
            try tx.logSet(target: state.target, plan: XCTUnwrap(state.workout?.next?.id), weight: 225,
                          reps: 12, stamp("work", 1000))
            XCTAssertTrue(try ramp(tx.trainingSnapshot()).isEmpty)
            XCTAssertEqual(try tx.pendingKeys(.setLogs), ["work"])
            XCTAssertEqual(try payload(tx, .setLogs, "work")["actualWeight"], 225)
        }
        try await reopened.command(in: .local) { tx in
            try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), stamp("discard", 1200))
        }
        let file = try await reopened.exportPhoneBackup(in: .local, at: 1500)
        XCTAssertFalse(String(decoding: file, as: UTF8.self).contains("warmupTicks"))
        try await reopened.command(in: .local) { tx in
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("session", 1600))
            XCTAssertEqual(try tx.session()?.ticks(for: "e"), [])
        }
    }
}

extension WorkoutStoreTests {
    func testGymFloorOverrideRecomputesAndRejectsStaleLoadOrTick() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { try gymDay($0, start: nil) }
        let before = try await store.command(in: .local) { try $0.trainingSnapshot() }
        XCTAssertTrue(try ramp(before).isEmpty)
        let target = try XCTUnwrap(before.target)
        let ex = try XCTUnwrap(before.workout?.exercises.first)
        XCTAssertFalse(ex.has("bar"))
        XCTAssertEqual(Equipment.bar(of: ex), "barbell")
        let original = try await store.command(in: .local) { tx in
            try tx.editLoad(target, exercise: ex, unit: "lb", bar: nil, startWeight: 225, stamp("edit", 220))
            return try tx.trainingSnapshot()
        }
        let steps = try ramp(original)
        XCTAssertEqual(steps.count, 4)
        let current = try XCTUnwrap(original.target)
        let updated = try XCTUnwrap(original.workout?.exercises.first)
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.editLoad(target, exercise: ex, unit: "lb", bar: "none", startWeight: 10, stamp()))
            try tx.savePlates(["lb": gymLB], reviewing: original.equipment, stamp("change", 230))
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.toggleWarmup(1, exercise: "e", steps: steps, target: current))
            try tx.editLoad(current, exercise: updated, unit: "kg", bar: "ez", startWeight: 60, stamp("edit", 240))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let snapshot = try tx.trainingSnapshot()
            let exercise = try XCTUnwrap(snapshot.workout?.exercises.first)
            XCTAssertEqual(exercise["bar"], "ez")
            XCTAssertEqual(exercise["notes"], "Cue")
            XCTAssertEqual(exercise["progression"]["unit"], "kg")
            XCTAssertEqual(try payload(tx, .exercises, "e")["startWeight"], 60)
            let set = try XCTUnwrap(snapshot.equipment.plates(for: exercise))
            XCTAssertEqual(set.load(for: 60), .exact([25]))
            XCTAssertEqual(set.load(for: 62.5), .exact([25, 1.25]))
            XCTAssertEqual(try ramp(snapshot).first?.load.total, 10)
            let plan = try XCTUnwrap(snapshot.workout?.next)
            XCTAssertEqual(Goals.effective(plan)["weight"], 60)
            try tx.revise(.exercises, exercise, stamp("remote", 250)) { $0["bar"] = "none" }
            XCTAssertThrowsError(try tx.editLoad(XCTUnwrap(snapshot.target), exercise: exercise,
                                                 unit: "lb", bar: "trap", startWeight: 20, stamp()))
            XCTAssertThrowsError(try tx.logSet(target: snapshot.target, plan: plan.id, weight: 60, reps: 10, stamp()))
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
        }
    }

    func testGymFloorOneOffBarAndStartingWeightAcrossRepeat() async throws {
        struct IDs: IDSource { func nextID() -> String { UUID().uuidString } }
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try tx.startOneOff(name: "Gym", stamp("d"))
            let input = PhoneMetric.weighted.exerciseInput(name: "Custom", sets: 1, range: "5", restSeconds: 0,
                unit: "lb", increment: 5, progression: "fixed_increment", startWeight: 145,
                repsPerSide: nil, lastSet: "", notes: "", bar: "trap")
            try tx.addWorkoutExercise(XCTUnwrap(tx.trainingSnapshot().target), input: input, stamp("e", 110))
            let snapshot = try tx.trainingSnapshot()
            let steps = try ramp(snapshot)
            XCTAssertEqual(steps.first?.load.total, 55)
            try tx.toggleWarmup(0, exercise: "e", steps: steps, target: XCTUnwrap(snapshot.target))
            try tx.logSet(plan: "e:w1:s1", weight: 155, reps: 5, stamp("work", 120))
            try tx.finishWorkout(stamp("finish", 140))
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            try tx.startOneOff(name: "Again", from: "d", TrainingWrite(at: 180, ids: IDs()))
            let snapshot = try tx.trainingSnapshot()
            let exercise = try XCTUnwrap(snapshot.workout?.exercises.first)
            XCTAssertEqual(exercise["bar"], "trap")
            XCTAssertEqual(exercise["startWeight"], 155)
            XCTAssertEqual(try ramp(snapshot).first?.load.total, 55)
            XCTAssertEqual(snapshot.session?.ticks(for: "e"), [])
            XCTAssertEqual(snapshot.session?.ticks(for: exercise.id), [])
            XCTAssertEqual(try tx.pendingKeys(.setLogs), ["work"])
        }
    }

    func testGymFloorEquipmentAndWarmupEligibility() throws {
        for metric in ["interval", "time", "reps_only"] {
            let row: RecordValue = ["name": "Squat", "bar": "barbell", "metric": .string(metric)]
            XCTAssertFalse(Equipment.usesBar(row))
        }
        let side: RecordValue = ["name": "Press", "bar": "barbell", "metric": "weight_reps", "perSide": ["weight": true]]
        XCTAssertFalse(Equipment.usesBar(side))
        let ex: RecordValue = ["id": "e", "dayId": "d", "metric": "weight_reps", "name": "Squat"]
        let slot: RecordValue = ["id": "s", "exerciseId": "e", "week": 2, "setNumber": 1, "goalWeight": 180,
                                 "override": ["weight": 225, "propagate": false]]
        let empty: RecordValue = ["id": "s", "exerciseId": "e", "week": 2, "setNumber": 1]
        let previous: RecordValue = ["id": "old", "week": 1, "exerciseId": "e", "setPlanId": "old",
                                     "date": 10, "actualWeight": 135, "done": true]
        func weights(_ plan: RecordValue, _ logs: [RecordValue]) -> [Double] {
            let full = TrainingProgram(program: ["id": "p", "weeks": 2], days: [["id": "d"]], exercises: [ex],
                                       plans: [plan], logs: logs)
            return full.warmup(for: ex, in: full.day("d", week: 2), using: .pounds).map(\.load.total)
        }
        XCTAssertEqual(weights(slot, [previous]), [45, 110, 155, 190])
        XCTAssertEqual(weights(empty, [previous]), [45, 65, 90, 110])
        let skipped: RecordValue = ["id": "skip", "exerciseId": "e", "setPlanId": "s", "done": false]
        XCTAssertEqual(weights(slot, [skipped]), [])
        let warm: RecordValue = ["id": "warm", "exerciseId": "e", "setPlanId": "s", "type": "warmup", "done": true]
        XCTAssertEqual(weights(slot, [warm]), [45, 110, 155, 190])
    }
}

private func gymObservations() -> RecordValue {
    func numbers(_ values: [Double]) -> RecordValue { .array(values.map(RecordValue.numeric)) }
    func load(_ value: PlateSet.Load) -> RecordValue {
        ["total": .numeric(value.total), "perSide": numbers(value.perSide)]
    }
    func result(_ value: PlateSet.Result) -> RecordValue {
        switch value {
        case .exact(let side): return ["kind": "exact", "perSide": numbers(side)]
        case .underBar(let bar): return ["kind": "underBar", "bar": .numeric(bar)]
        case .nearest(let below, let above):
            var fields: RecordValue.Fields = ["kind": "nearest", "below": load(below)]
            fields["above"] = above.map(load)
            return .object(fields)
        }
    }
    var cases: [RecordValue] = ["Overhead press", "Dumbbell back squat", "EZ-bar curl", "Hex bar deadlift",
                                 "Air squat", "OHP", "矢squat", "Custom"].map {
        ["name": .string($0), "metric": "weight_reps"]
    }
    cases += [
        ["name": "Custom", "metric": "weight_reps", "bar": "ez"],
        ["name": "Squat", "metric": "weight_reps", "bar": "none"],
        ["name": "Squat", "metric": "weight_reps", "perSide": ["weight": true]],
        ["name": "Squat", "metric": "reps_only", "bar": "barbell"],
        ["name": "Squat", "metric": "time", "bar": "trap"],
        ["name": "Squat", "metric": "interval", "bar": "ez"],
    ]
    let guesses: [RecordValue] = cases.map {
        ["bar": .string(Equipment.bar(of: $0)), "show": .bool(Equipment.usesBar($0))]
    }
    var loads = [RecordValue]()
    for (lb, kg) in [(PlateSet.pounds, PlateSet.kilograms), (gymLB, gymKG)] {
        for (unit, base) in [("lb", lb), ("kg", kg)] {
            for kind in ["barbell", "ez", "trap"] {
                let set = base.withBar(kind, unit: unit)
                for weight in [0.0, 40, 45, 60, 62.5, 65, 135, 137.5, 140, 225, 2001] {
                    let ramp: [RecordValue] = set.warmupRamp(work: weight).map { step in
                        ["weight": .numeric(step.load.total), "reps": .integer(Int64(step.reps)),
                         "perSide": numbers(step.load.perSide)]
                    }
                    loads.append(["set": ["bar": .numeric(set.bar), "plates": numbers(set.plates)],
                                  "weight": .numeric(weight), "result": result(set.load(for: weight)), "ramp": .array(ramp)])
                }
            }
        }
    }
    return ["guesses": .array(guesses), "loads": .array(loads),
            "bars": ["lb": numbers(PlateSet.commonBars("lb")), "kg": numbers(PlateSet.commonBars("kg"))],
            "choices": ["lb": numbers(PlateSet.choices("lb")), "kg": numbers(PlateSet.choices("kg"))]]
}

extension WorkoutStoreTests {
    func testGymFloorFilesAndWebReplay() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "countdown": 3,
                "createdAt": .integer(gymTime), "updatedAt": .integer(gymTime)])
            try tx.savePlates(["lb": gymLB], reviewing: tx.plateSettings(), stamp("lb", gymTime + 10))
            try tx.savePlates(["kg": gymKG], reviewing: tx.plateSettings(), stamp("kg", gymTime + 20))
            try gymDay(tx, start: nil)
        }
        try await store.command(in: .local) { tx in
            let snapshot = try tx.trainingSnapshot()
            try tx.editLoad(XCTUnwrap(snapshot.target), exercise: XCTUnwrap(snapshot.workout?.exercises.first),
                            unit: "kg", bar: "ez", startWeight: 60, stamp("edit", 300))
        }
        try await store.command(in: .local) { tx in
            try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), stamp("discard", 400))
        }
        let native = try await store.exportPhoneBackup(in: .local, at: gymTime + 100)
        let dir = ProcessInfo.processInfo.environment["GYM_REPLAY_DIR"].map { URL(fileURLWithPath: $0) }
        if let dir {
            try gymObservations().jsonData().write(to: dir.appendingPathComponent("swift.json"))
            try native.write(to: dir.appendingPathComponent("native.json"))
        }
        let data = try dir.map { try Data(contentsOf: $0.appendingPathComponent("web.json")) } ?? native
        let restored = try WorkoutStore(url: temporaryStoreURL())
        let review = try await restored.previewPhoneRestore(data, in: .local, includeAccount: true, now: gymTime + 150)
        _ = try await restored.confirmPhoneRestore(review, stamp("restore", gymTime + 160))
        let returned = try await restored.exportPhoneBackup(in: .local, at: gymTime + 180)
        XCTAssertEqual(try RecordValue(json: returned)["account"], try RecordValue(json: native)["account"])
        if let dir { try returned.write(to: dir.appendingPathComponent("web-return.json")) }
        try await restored.command(in: .local) { tx in
            let settings = try tx.plateSettings()
            XCTAssertEqual(settings.plates("lb"), gymLB)
            XCTAssertEqual(settings.plates("kg"), gymKG)
            XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["settings"])
        }
    }
}
