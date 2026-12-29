import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct TemplateIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}
private func writeAt(_ at: Int64 = 100) -> TrainingWrite { TrainingWrite(at: at, ids: TemplateIDs()) }

extension WorkoutStoreTests {
    func testBuiltinTemplateCatalogAndFilters() throws {
        let programs = BuiltinTemplate.programs, workouts = BuiltinTemplate.workouts
        XCTAssertEqual(programs.count, 14)
        XCTAssertEqual(workouts.count, 22)
        for list in [programs, workouts] {
            XCTAssertEqual(Set(list.map(\.id)).count, list.count)
            XCTAssertEqual(Set(list.map(\.type)), Set(ProgramType.allCases))
        }
        let strength = programs.filter { $0.type == .strength }
        XCTAssertEqual(strength.filter { $0.matches(dayCount: 4) }.map(\.id), ["upper-lower-4"])
        XCTAssertFalse(programs.contains { $0.matches(dayCount: 4, gear: .dumbbells) })
        XCTAssertEqual(strength.filter { $0.matches(gear: .dumbbells) }.count, 3)
        XCTAssertEqual(strength.filter { $0.matches(dayCount: 3, gear: BuiltinTemplate.Gear.none) }.map(\.id), ["bodyweight-3"])
        XCTAssertFalse(workouts.contains { $0.matches(gear: BuiltinTemplate.Gear.none) && $0.id == "lower-body" })
        let hotel = try XCTUnwrap(workouts.first { $0.id == "hotel-room" })
        XCTAssertTrue(hotel.matches(gear: BuiltinTemplate.Gear.none))
        XCTAssertEqual(hotel.days.first?.groups.map(\.count), [2, 2, 2])
        XCTAssertFalse(hotel.matches(level: "advanced"))
        // Jumps have no weights to start from, and a throw keeps its ball in either unit.
        let jumps = try XCTUnwrap(programs.first { $0.id == "first-jumps-2" })
        XCTAssertTrue(jumps.lifts.isEmpty)
        XCTAssertTrue(jumps.matches(dayCount: 2, level: "beginner", gear: BuiltinTemplate.Gear.none))
        let throwing = try XCTUnwrap(workouts.first { $0.id == "throw-and-push" })
        XCTAssertFalse(throwing.matches(gear: BuiltinTemplate.Gear.none))
        XCTAssertEqual(throwing.equipment, ["bodyweight", "medicine ball"])
        XCTAssertFalse((programs + workouts).contains { $0.equipment.contains("other") })
        let slam = try XCTUnwrap(throwing.days.first?.moves.first { $0["name"] == "medicine ball cross slam" })
        XCTAssertEqual(BuiltinTemplate.progression(slam, unit: "kg")["increment"].number, 0)
        XCTAssertEqual(slam["perSide"]["amount"], true)
        XCTAssertFalse(workouts.allSatisfy { $0.matches(short: true) })
        XCTAssertTrue(workouts.contains { $0.matches(short: true) })
        XCTAssertEqual(BuiltinTemplate.progression(["progression": ["unit": "lb", "type": "fixed_increment", "increment": 1]],
                                                    unit: "kg")["increment"].number, 1.25)
    }

    func testBuiltinTemplateEveryProgramAndWorkout() async throws {
        let output = ProcessInfo.processInfo.environment["TEMPLATE_REPLAY_DIR"].map { URL(fileURLWithPath: $0) }
        for tpl in BuiltinTemplate.programs + BuiltinTemplate.workouts {
            let store = try WorkoutStore(url: temporaryStoreURL())
            let file = try await store.command(in: .local) { tx in
                let review = try tx.programLineup()
                let id: RecordKey
                if let weeks = tpl.weeks {
                    let weights = Dictionary(uniqueKeysWithValues: tpl.lifts.enumerated().map { ($0.element.id, Double($0.offset + 25)) })
                    id = try tx.beginDraft(name: tpl.name, from: .catalog(tpl.id, weights: weights),
                                           reviewing: review, writeAt())
                    XCTAssertEqual(try tx.programLineup().drafts.map(\.id), [id])
                    XCTAssertNil(try tx.session())
                    XCTAssertEqual(try tx.trainingProgram(id).progress.weeks, weeks)
                } else {
                    let day = try tx.startWorkoutTemplate(tpl.id, reviewing: review, writeAt())
                    id = SlotID.oneOffs
                    XCTAssertEqual(try tx.session()?.dayId, day.string)
                    XCTAssertEqual(try tx.session()?.week, 1)
                    XCTAssertThrowsError(try tx.startWorkoutTemplate("core", reviewing: review, writeAt()))
                }
                let full = try tx.trainingProgram(id)
                XCTAssertEqual(full.progress.days.count, tpl.days.count)
                XCTAssertTrue(full.progress.logs.isEmpty)
                XCTAssertTrue(try tx.programLineup().schedule.entries.isEmpty)
                XCTAssertEqual(full.progress.exercises.count, tpl.days.flatMap(\.moves).count)
                let total = tpl.days.flatMap(\.moves).compactMap { $0["defaultSets"].int }.reduce(0, +)
                XCTAssertEqual(full.allPlans.count, total * (tpl.weeks ?? 1), tpl.id)
                XCTAssertFalse(full.progress.exercises.contains { $0.has("supersetWithNext") })
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE pending IS NULL"), 0)
                let file = try tx.checkedPhoneBackup(at: 150)
                if tpl.weeks != nil && !tpl.lifts.isEmpty {
                    try tx.finishDraft(id, makeActive: true, reviewing: tx.programLineup(), writeAt(200))
                    try checkTemplateProgression(tx, full: full, id: id)
                }
                return file
            }
            if let output {
                try file.write(to: output.appendingPathComponent(tpl.id + ".json"))
                let info: RecordValue = ["duration": .string(tpl.duration),
                    "minutes": .array(tpl.days.map { .integer(Int64($0.minutes)) }),
                    "keys": .array(tpl.lifts.map { .stringUnits($0.id) }),
                    "days": .array(tpl.lifts.map { .array($0.days.map(RecordValue.string)) })]
                try info.jsonData().write(to: output.appendingPathComponent(tpl.id + "-info.json"))
            }
        }
    }

    func testBuiltinTemplateRollbackStaleAndRepeat() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let review = try await store.command(in: .local) { try $0.programLineup() }
        do {
            _ = try await store.command(in: .local) { tx in
                try tx.startWorkoutTemplate("hotel-room", reviewing: review, stamp("collision"))
            }
            XCTFail("Duplicate exercise ID must roll back")
        } catch StoreError.invalidRecord {}
        do {
            try await store.command(in: .local) { tx in
                try tx.startWorkoutTemplate("hotel-room", reviewing: review, writeAt())
                throw CancellationError()
            }
            XCTFail("Expected rollback")
        } catch is CancellationError {}
        let first = try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
            XCTAssertNil(try tx.session())
            return try tx.startWorkoutTemplate("intervals-10x1", reviewing: review, writeAt())
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.session()?.dayId, first.string)
            let plan = try XCTUnwrap(tx.trainingProgram(SlotID.oneOffs).allPlans.first)
            try tx.logSet(target: XCTUnwrap(tx.trainingSnapshot().target), plan: plan.id, interval: .time(seconds: 1500), writeAt(200))
            try tx.finishWorkout(writeAt(300), target: XCTUnwrap(tx.trainingSnapshot().target))
            XCTAssertThrowsError(try tx.startWorkoutTemplate("core", reviewing: review, writeAt(400)))
            let second = try tx.startOneOff(name: "again", from: first, writeAt(500))
            let progress = try tx.trainingProgram(SlotID.oneOffs).progress
            let day = try XCTUnwrap(progress.days.first { $0.id == second })
            XCTAssertEqual(day["type"], "cardio")
            XCTAssertTrue(day.has("notes"))
            XCTAssertEqual(day["notes"], progress.days.first?["notes"])
            XCTAssertEqual(Set(progress.exercises.map { $0["timer"] }).count, 1)
            XCTAssertEqual(progress.logs.count, 1)
        }
    }
}

// Match templates.test.ts: complete the first week at the prescribed
// loads and reps, then regenerate once for the whole program.
private func checkTemplateProgression(_ tx: borrowing StoreCommand, full: TrainingProgram, id: RecordKey) throws {
    let weighted = full.progress.exercises.filter { $0.phoneMetric == .weighted }
    let ids = Set(weighted.map(\.id))
    for plan in full.allPlans where plan["week"] == 1 && plan["exerciseId"].key.map(ids.contains) == true {
        try tx.insert(.setLogs, writeAt(300).newRow(["programId": .stringUnits(id), "exerciseId": plan["exerciseId"],
            "setPlanId": plan["id"], "week": 1, "date": 300, "done": true,
            "actualWeight": plan["goalWeight"], "actualReps": plan["goalReps"]]))
    }
    _ = try tx.regenerate(id, writeAt(400))
    let second = try tx.trainingProgram(id).allPlans.filter { $0["week"] == 2 }
    for ex in weighted {
        let goals = second.filter { $0["exerciseId"].key == ex.id }
        XCTAssertEqual(goals.count, ex["defaultSets"].int)
        let start = try XCTUnwrap(ex["startWeight"].number)
        let increment = try XCTUnwrap(ex["progression"]["increment"].number)
        for plan in goals { XCTAssertEqual(plan["goalWeight"].number, start + increment) }
    }
}

private func historyLift(_ tx: borrowing StoreCommand, name: String, weight: Int64, reps: Int64, at: Int64,
                         week: Int = 1, unit: String = "lb", each: Bool = false, deleted: Bool = false) throws {
    let id = try tx.createProgram(name: "History", weeks: 4, writeAt(at))
    let day = try tx.addDay(program: id, name: "A", writeAt(at))
    let input: RecordValue = ["name": .string(name), "metric": "weight_reps", "defaultSets": 1, "repRange": "6-10",
        "restSeconds": 0, "perSide": ["weight": .bool(each)],
        "progression": ["type": "double_progression", "unit": .string(unit), "increment": 5]]
    let ex = try tx.addExercise(program: id, day: day, input: input, writeAt(at))
    try tx.insert(.setLogs, writeAt(at).newRow(["programId": .stringUnits(id), "exerciseId": .stringUnits(ex),
        "setPlanId": .stringUnits(SlotID.plan(ex, week: week, set: 1)), "week": .integer(Int64(week)),
        "date": .integer(at), "done": true, "actualWeight": .integer(weight), "actualReps": .integer(reps)]))
    if deleted {
        let row = try tx.trainingProgram(id).program
        try tx.revise(.programs, row, writeAt(at + 1)) { $0["deletedAt"] = .integer(at + 1) }
    }
}

extension WorkoutStoreTests {
    func testBuiltinTemplateHistoryAndAutomaticOneOffWeights() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let comparisons: RecordValue = try await store.command(in: .local) { tx in
            try historyLift(tx, name: "back squat", weight: 225, reps: 10, at: 10, week: 3)
            try historyLift(tx, name: "squat", weight: 200, reps: 10, at: 20)
            try historyLift(tx, name: "back squat", weight: 222, reps: 10, at: 25, deleted: true)
            try historyLift(tx, name: "back squat", weight: 90, reps: 10, at: 30, unit: "kg")
            try historyLift(tx, name: "bench press", weight: 150, reps: 8, at: 40)
            try historyLift(tx, name: "romanian deadlift", weight: 250, reps: 3, at: 50)
            try historyLift(tx, name: "romanian deadlift", weight: 50, reps: 12, at: 60, each: true)
            let review = try tx.programLineup()
            let dumbbell = try XCTUnwrap(BuiltinTemplate.workouts.first { $0.id == "dumbbell-full-body" })
            let recs = try tx.templateRecommendations(for: dumbbell, reviewing: review)
            XCTAssertEqual(recs["romanian deadlift"]?["weight"], 55)
            let template = try XCTUnwrap(BuiltinTemplate.programs.first { $0.id == "full-body-3" })
            let program = try tx.templateRecommendations(for: template, reviewing: review)
            XCTAssertEqual(program["back squat"]?["weight"], 210)
            XCTAssertEqual(program["bench press"]?["weight"], 150)
            let workout = try XCTUnwrap(BuiltinTemplate.workouts.first { $0.id == "full-body" })
            let automatic = try tx.templateRecommendations(for: workout, reviewing: review)
            XCTAssertEqual(automatic["romanian deadlift"]?["kind"], "back_off")
            try tx.startWorkoutTemplate("full-body", reviewing: review, writeAt())
            let full = try tx.trainingProgram(SlotID.oneOffs)
            XCTAssertEqual(full.progress.exercises.filter { $0.has("startWeight") }.count, 2)
            for (name, weight) in [("back squat", 210), ("bench press", 150)] {
                let lift = try XCTUnwrap(full.progress.exercises.first { $0["name"].text == name })
                XCTAssertEqual(lift["startWeight"].int, weight)
                XCTAssertTrue(full.allPlans.filter { $0["exerciseId"].key == lift.id }.allSatisfy { $0["goalWeight"].int == weight })
            }
            return ["full-body": .object(automatic), "dumbbell-full-body": .object(recs)]
        }
        if let path = ProcessInfo.processInfo.environment["TEMPLATE_REPLAY_DIR"] {
            try comparisons.jsonData().write(to: URL(fileURLWithPath: path).appendingPathComponent("history.json"))
        }
    }

    func testBuiltinTemplateConcurrentStartAcceptsOnlyOneAndKeepsActiveWorkout() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let review = try await store.command(in: .local) { try $0.programLineup() }
        let started = try await withThrowingTaskGroup(of: Bool.self) { group in
            for workout in ["core", "hotel-room"] {
                group.addTask {
                    do {
                        _ = try await store.command(in: .local) { tx in
                            try tx.startWorkoutTemplate(workout, reviewing: review, writeAt())
                        }
                        return true
                    } catch ProgramScheduleError.activeWorkout { return false }
                }
            }
            var count = 0
            for try await success in group where success { count += 1 }
            return count
        }
        XCTAssertEqual(started, 1)
        try await store.command(in: .local) { tx in
            let days = try tx.trainingProgram(SlotID.oneOffs).progress.days
            XCTAssertEqual(days.count, 1)
            XCTAssertEqual(try tx.session()?.dayId, days.first?.id.string)
            XCTAssertThrowsError(try tx.beginDraft(name: "Blocked", from: .catalog("mobility-3", weights: [:]),
                                                  reviewing: tx.programLineup(), writeAt()))
        }
    }

    func testBuiltinTemplateSharedGoalsKgProgressionAndIndependentMobility() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let old = try await store.command(in: .local) { try $0.programLineup() }
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "createdAt": 1, "updatedAt": 1])
        }
        try await store.command(in: .local) { tx in
            let choice = DraftSource.catalog("dumbbell-full-body-3", weights: ["goblet squat": 25])
            XCTAssertThrowsError(try tx.beginDraft(name: "Stale", from: choice, reviewing: old, writeAt()))
            XCTAssertThrowsError(try tx.beginDraft(name: "Invalid", from: .catalog("mobility-3", weights: ["bad": 10]),
                                                  reviewing: tx.programLineup(), writeAt()))
            let id = try tx.beginDraft(name: "Home", from: choice, reviewing: tx.programLineup(), writeAt())
            let full = try tx.trainingProgram(id)
            let lift = try XCTUnwrap(full.progress.exercises.first { $0["name"] == "goblet squat" })
            XCTAssertEqual(lift["progression"]["increment"].number, 2.5)
            XCTAssertEqual(lift["progression"]["unit"], "kg")
            XCTAssertEqual(lift["startWeight"], 25)
            XCTAssertEqual(full.progress.exercises.filter { $0.has("startWeight") }.count, 1)
            try tx.finishDraft(id, makeActive: true, reviewing: tx.programLineup(), writeAt(110))
            let mobility = try tx.beginDraft(name: "Stretch", from: .catalog("mobility-3", weights: [:]),
                                             reviewing: tx.programLineup(), writeAt(120))
            try tx.finishDraft(mobility, makeActive: true, reviewing: tx.programLineup(), writeAt(130))
            XCTAssertEqual(try tx.activeProgramID(.strength), id)
            XCTAssertEqual(try tx.activeProgramID(.mobility), mobility)
            let day = try XCTUnwrap(lift["dayId"].key)
            try tx.startWorkout(program: id, day: day, week: 1, writeAt(140))
            for n in 1...3 {
                try tx.logSet(plan: SlotID.plan(lift.id, week: 1, set: n), weight: 25, reps: 12, writeAt(150 + Int64(n)))
            }
            let next = try tx.trainingProgram(id).allPlans.first { $0.id == SlotID.plan(lift.id, week: 2, set: 1) }
            XCTAssertEqual(next?["goalWeight"].number, 27.5)
        }
    }
}

extension WorkoutStoreTests {
    func testBuiltinTemplateRepeatLiftAcrossDaysProgressesIndependently() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            let source = DraftSource.catalog("beginner-linear-3", weights: ["back squat": 100, "bench press": 0])
            let id = try tx.beginDraft(name: "Linear", from: source, reviewing: tx.programLineup(), writeAt())
            try tx.finishDraft(id, makeActive: true, reviewing: tx.programLineup(), writeAt(110))
            let full = try tx.trainingProgram(id)
            XCTAssertFalse(full.progress.exercises.contains { $0["name"] != "back squat" && $0.has("startWeight") })
            XCTAssertEqual(full.progress.days.count, 3)
            for (i, day) in full.progress.days.enumerated() {
                let lift = try XCTUnwrap(full.progress.exercises.first { $0["name"] == "back squat" && $0["dayId"].key == day.id })
                XCTAssertEqual(lift["startWeight"], 100)
                let time = Int64(200 + i * 100)
                try tx.startWorkout(program: id, day: day.id, week: 1, writeAt(time))
                for n in 1...3 {
                    try tx.logSet(plan: SlotID.plan(lift.id, week: 1, set: n), weight: 100,
                                  reps: i == 1 && n == 3 ? 4 : 5, writeAt(time + Int64(n)))
                }
                try tx.finishWorkout(writeAt(time + 10), skippingOpen: true)
                let next = try tx.trainingProgram(id).allPlans.filter { $0["exerciseId"].key == lift.id && $0["week"] == 2 }
                XCTAssertEqual(next.map { $0["goalWeight"].int }, Array(repeating: i == 1 ? 100 : 110, count: 3))
            }
        }
    }

    func testBuiltinTemplateUsesLastOneOffInsteadOfBlendingWeekOne() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            let template = try XCTUnwrap(BuiltinTemplate.workouts.first { $0.id == "dumbbell-full-body" })
            for (i, weight) in [50, 70].enumerated() {
                let time = Int64((i + 1) * 1000)
                let day = try tx.startWorkoutTemplate(template.id, reviewing: tx.programLineup(), writeAt(time))
                let full = try tx.trainingProgram(SlotID.oneOffs)
                let squat = try XCTUnwrap(full.progress.exercises.first { $0["name"] == "goblet squat" && $0["dayId"].key == day })
                XCTAssertEqual(squat["startWeight"].int, i == 0 ? nil : 50)
                for plan in full.allPlans where plan["exerciseId"].key == squat.id {
                    try tx.logSet(plan: plan.id, weight: Double(weight), reps: 9, writeAt(time + 10))
                }
                try tx.finishWorkout(writeAt(time + 500), skippingOpen: true)
            }
            let recs = try tx.templateRecommendations(for: template, reviewing: tx.programLineup())
            XCTAssertEqual(recs["goblet squat"]?["kind"], "repeat")
            XCTAssertEqual(recs["goblet squat"]?["weight"], 70)
        }
    }
}

extension WorkoutStoreTests {
    func testBuiltinTemplateWinningLogsAndArchivedLifts() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let results: RecordValue = try await store.command(in: .local) { tx in
            try historyLift(tx, name: "bench press", weight: 180, reps: 8, at: 10)
            let exercise = try XCTUnwrap(tx.historyRows(.exercises).first)
            let first = try XCTUnwrap(tx.historyRows(.setLogs).first)
            let template = try XCTUnwrap(BuiltinTemplate.programs.first { $0.id == "full-body-3" })
            func recommendation(_ command: borrowing StoreCommand) throws -> RecordValue {
                try command.templateRecommendations(for: template, reviewing: command.programLineup())["bench press"] ?? .null
            }
            func competing(_ key: RecordKey, at: Int64, weight: Int64?) -> RecordValue {
                var fields: RecordValue.Fields = ["programId": first["programId"], "exerciseId": first["exerciseId"],
                    "setPlanId": first["setPlanId"], "week": 1, "date": 5, "done": .bool(weight != nil)]
                fields["actualWeight"] = weight.map(RecordValue.integer)
                if weight != nil { fields["actualReps"] = 8 }
                return writeAt(at).newRow(fields, id: key)
            }
            // Updated time wins over training date. At a tie the larger UTF-16
            // key wins, even if SQLite sorts the malformed key as a BLOB.
            try tx.insert(.setLogs, competing("newer", at: 20, weight: 120))
            let newer = try recommendation(tx)
            XCTAssertEqual(newer["weight"], 120)
            try tx.insert(.setLogs, competing("\u{FFFD}", at: 30, weight: 110))
            try tx.insert(.setLogs, competing(RecordKey(utf16: [0xd800]), at: 30, weight: 200))
            let tie = try recommendation(tx)
            XCTAssertEqual(tie["weight"], 110)
            try tx.revise(.exercises, exercise, writeAt(35)) { $0["deletedAt"] = 35 }
            let archived = try recommendation(tx)
            XCTAssertEqual(archived, tie)
            try tx.insert(.setLogs, competing("skip", at: 40, weight: nil))
            let skipped = try recommendation(tx)
            XCTAssertEqual(skipped, .null)
            try tx.startWorkoutTemplate("full-body", reviewing: tx.programLineup(), writeAt(50))
            let copy = try XCTUnwrap(tx.trainingProgram(SlotID.oneOffs).progress.exercises.first { $0["name"] == "bench press" })
            XCTAssertFalse(copy.has("startWeight"))
            return .array([newer, tie, archived, skipped])
        }
        if let path = ProcessInfo.processInfo.environment["TEMPLATE_REPLAY_DIR"] {
            try results.jsonData().write(to: URL(fileURLWithPath: path).appendingPathComponent("winners.json"))
        }
    }

    func testBuiltinTemplateSavedCountsAreLiveScopedAndReviewed() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let review = try await store.command(in: .local) { tx in
            for id: RecordKey in ["template", "empty"] {
                try tx.insert(.programs, writeAt().newRow(["name": "Summer", "weeks": 4, "isTemplate": true], id: id))
            }
            try tx.addDay(program: "template", name: "Lift", writeAt())
            let archived = try tx.addDay(program: "template", name: "Old", writeAt())
            let day = try XCTUnwrap(tx.liveRows(.days, program: "template").first { $0.id == archived })
            try tx.revise(.days, day, writeAt(101)) { $0["deletedAt"] = 101 }
            let lineup = try tx.programLineup()
            XCTAssertEqual(lineup.templateDayCounts, ["template": 1, "empty": 0])
            return lineup
        }
        try await store.command(in: .local) { tx in
            try tx.addDay(program: "template", name: "New", writeAt(102))
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.beginDraft(name: "Summer", from: .template("template"), reviewing: review, writeAt(103)))
            let fresh = try tx.programLineup()
            XCTAssertEqual(fresh.templateDayCounts["template"], 2)
            let copy = try tx.beginDraft(name: "Summer", from: .template("template"), reviewing: fresh, writeAt(104))
            XCTAssertEqual(try tx.trainingProgram(copy).progress.days.count, 2)
            XCTAssertEqual(try tx.programLineup().templateDayCounts, fresh.templateDayCounts)
        }
        let other = try await store.switchShownSpace(owner: .account("synthetic"), id: "other")
        try await store.command(in: other) { tx in
            try tx.insert(.programs, writeAt().newRow(["name": "Summer", "weeks": 4, "isTemplate": true], id: "template"))
            XCTAssertEqual(try tx.programLineup().templateDayCounts, ["template": 0])
        }
    }
}
