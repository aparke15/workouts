import XCTest

@testable import WorkoutDomain

final class RuleTests: XCTestCase {
    func testPerSideCatalogAndExplicitSettingsMatchWeb() {
        func side(_ name: String, _ metric: String = "weight_reps", _ explicit: RecordValue = .null) -> RecordValue {
            Equipment.perSide(of: ["name": .string(name), "metric": .string(metric), "perSide": explicit])
        }
        let weight: RecordValue = ["weight": true]
        let amount: RecordValue = ["amount": true]
        XCTAssertEqual(side("\u{feff}LATERAL\u{a0}RAISE"), weight)
        XCTAssertEqual(side("lateral raise", "weight_reps", [:]), [:])
        XCTAssertEqual(side("Bulgarian split squat"), ["weight": true, "amount": true])
        XCTAssertEqual(side("barbell Bulgarian split squat"), amount)
        XCTAssertEqual(side("one arm dumbbell row"), amount)
        XCTAssertEqual(side("dumbbell pullover"), [:])
        XCTAssertEqual(side("romanian deadlift"), [:])
        XCTAssertEqual(side("étude·DB press"), weight)
        XCTAssertEqual(side("éDB press"), weight)
        XCTAssertEqual(side("single-leg glute bridge", "reps_only"), amount)
        XCTAssertEqual(side("jump lunges", "time"), [:])
        XCTAssertEqual(side("side plank", "time"), amount)
        XCTAssertEqual(side("side plank", "interval", amount), [:])
    }

    func testNumbersMissingNullAndNestedReferences() throws {
        let raw = Data(#"{"n":9007199254740991,"v":81.35,"a":[{"keep":null,"drop":true}]}"#.utf8)
        let value = try JSON(json: raw)
        XCTAssertEqual(value["n"], .integer(9_007_199_254_740_991))
        XCTAssertEqual(value["v"], .fraction(81.35))
        XCTAssertNotEqual(JSON.null, false)
        XCTAssertNotEqual(JSON.integer(1), true)
        let refs = References(results: [1: value])
        let args: JSON = [
            "$ref": "step:1.result.a.0", "$without": .strings(["drop"]),
            "$merge": ["weight": ["$ref": "step:1.result.v"]],
        ]
        let resolved = try refs.resolve(args)
        XCTAssertEqual(resolved, ["keep": .null, "weight": .fraction(81.35)])
        XCTAssertNotEqual(resolved, ["weight": .fraction(81.35)])
        XCTAssertEqual(try refs.resolve(["$ref": "step:1.result"]), value)
        let order = BackupRules(kindOrder: ["z", "b"]).ordered(["a": 1, "b": 1, "z": 1, "c": 1])
        XCTAssertEqual(order.map(\.0), ["z", "b", "a", "c"])
    }

    func testGeneratedGoalsAgainstRecommendationJourney() throws {
        let fixture = try Fixture.load("recommendations-next-goals")
        var inputs = TrainingInputs(initial: fixture.initial)
        let program = try XCTUnwrap(inputs.programs.first)
        var checked = 0
        for action in fixture.actions {
            let a = action["args"]
            if action["op"] == "views.dayView", a["programId"] == program["id"] {
                let week = try a.requiredInt("week")
                let day = try XCTUnwrap(a["dayId"].key)
                let progress = ProgramProgress(
                    weeks: try program.requiredInt("weeks"), days: inputs.days, exercises: inputs.exercises,
                    plans: inputs.plans, logs: inputs.logs)
                let result = action["result"]
                XCTAssertEqual(progress.currentWeek, result["currentWeek"].int)
                let expected = try XCTUnwrap(result["exercises"].elements)
                let exercises = progress.sortedExercises(day: day, week: week)
                XCTAssertEqual(exercises.map(\.id), expected.map(\.id))
                for (ex, item) in zip(exercises, expected) {
                    let plans = inputs.plans.filter { $0["exerciseId"] == ex["id"] }
                    let logs = inputs.logs.filter { $0["exerciseId"] == ex["id"] }
                    let frozen = progress.frozenWeeks(for: ex.id, current: progress.currentWeek)
                    let changes = Goals.generate(
                        exercise: ex, weeks: progress.weeks, plans: plans, logs: logs, frozen: frozen,
                        current: progress.currentWeek)
                    XCTAssertTrue(changes.create.isEmpty && changes.remove.isEmpty)
                    for (id, goals) in changes.update {
                        let i = try XCTUnwrap(inputs.plans.firstIndex { $0.id == id })
                        var fields = try XCTUnwrap(inputs.plans[i].fields)
                        fields.merge(try XCTUnwrap(goals.fields)) { _, new in new }
                        inputs.plans[i] = .object(fields)
                    }
                    for set in try XCTUnwrap(item["sets"].elements) {
                        let plan = try XCTUnwrap(inputs.plans.first { $0["id"] == set["planId"] })
                        XCTAssertEqual(Goals.effective(plan), set["goal"])
                        checked += 1
                    }
                }
            }
            try inputs.observe(action.requiredString("op"), a, action["result"], at: action.ms("at"))
        }
        XCTAssertEqual(checked, 12)
    }

    func testFrozenWeekAndPropagatingOverride() throws {
        let ex: JSON = [
            "id": "e", "activeFromWeek": 1, "defaultSets": 2, "weekSetCounts": ["2": 0],
            "metric": "weight_reps", "repRange": "8-12", "progression": ["type": "fixed_increment", "increment": 5],
        ]
        let plan: JSON = [
            "id": "p", "week": 1, "setNumber": 1, "goalWeight": 20, "goalReps": 12,
            "override": ["weight": 25, "reps": 10, "propagate": true],
        ]
        let changes = Goals.generate(
            exercise: ex, weeks: 3, plans: [plan], logs: [["setPlanId": "p"]], frozen: [1], current: 1)
        XCTAssertTrue(changes.update.isEmpty && changes.remove.isEmpty)
        XCTAssertEqual(
            changes.create,
            [
                ["week": 1, "setNumber": 2, "goalWeight": 25, "goalReps": 10],
                ["week": 3, "setNumber": 1, "goalWeight": 30, "goalReps": 10],
                ["week": 3, "setNumber": 2, "goalWeight": 30, "goalReps": 10],
            ])
        XCTAssertEqual(RepRange("1-2min")?.minimum, 60)
        XCTAssertNil(RepRange("8-4"))
    }

    func testSupersetGoalsAndProgressAtCheckpoint() throws {
        let fixture = try Fixture.load("w1-superset-round-undo-retry")
        let space = try XCTUnwrap(fixture.checkpoints.first).rows["space"]
        let p = ProgramProgress(
            weeks: 2, days: try XCTUnwrap(space["days"].elements),
            exercises: try XCTUnwrap(space["exercises"].elements),
            plans: try XCTUnwrap(space["setPlans"].elements), logs: try XCTUnwrap(space["setLogs"].elements))
        let first = try XCTUnwrap(p.nextDay(week: 1))
        let day = p.sortedExercises(day: first.id, week: 1)
        let labels = Supersets.labels(day)
        XCTAssertEqual(day.compactMap { labels[$0.id] }, ["A1", "A2"])
        XCTAssertFalse(p.complete(day: first.id, week: 1))
        for log in p.logs {
            let plan = try XCTUnwrap(p.plans.first { $0["id"] == log["setPlanId"] })
            XCTAssertTrue(Goals.overridden(plan))
            XCTAssertEqual(Goals.status(metric: "weight_reps", goal: Goals.effective(plan), log: log), "hit")
        }
        let ids = Counter(offset: 0)
        let changes = Supersets.linkToNext(day, at: 0, link: false, ids: ids)
        XCTAssertEqual(changes.map(\.0), day.map(\.id))
        XCTAssertTrue(changes.allSatisfy { $0.1 == nil })
        XCTAssertTrue(ids.drawn.isEmpty)
    }

    func testQuickSwapAndGiveBackFromW3() throws {
        let fixture = try Fixture.load("w3-quick-swap-give-back-discard")
        let swap = try XCTUnwrap(fixture.actions.first { $0["op"] == "swap.quickSwap" })
        let a = swap["args"]
        let planned = try XCTUnwrap(
            fixture.initial["space"]["exercises"].elements?.first { $0["id"] == a["exerciseId"] })
        let week = try a.requiredInt("week")
        let logged = fixture.actions.prefix { $0["step"] != swap["step"] }.filter { $0["op"] == "repo.logSet" }.count
        let open = planned.setCount(week: week) - logged
        let replacement = try Swaps.today(
            planned, week: week, open: open, name: a.requiredString("name"), startWeight: a["startWeight"].number)
        let stored = try XCTUnwrap(
            fixture.expected["space"]["exercises"].elements?.first { $0["id"] == swap["result"] })
        let fields = try XCTUnwrap(stored.fields).filter {
            !["id", "createdAt", "updatedAt", "deletedAt"].contains($0.key)
        }
        XCTAssertEqual(replacement, .object(fields))
        var giver = try XCTUnwrap(planned.fields)
        giver["weekSetCounts"] = Swaps.withWeekCount(planned, week: week, count: logged)
        XCTAssertEqual(Swaps.giver(of: replacement, in: [.object(giver)])?.id, planned.id)
        XCTAssertEqual(Swaps.countsGivenBack(to: .object(giver), from: replacement), planned["weekSetCounts"])
        XCTAssertThrowsError(try Swaps.today(planned, week: week, open: 0, name: "row", startWeight: nil))
    }

    func testIntervalBoundariesAndFinalRest() throws {
        let tabata: JSON = ["kind": "tabata", "work": 20, "rest": 10, "rounds": 2, "label": " knees "]
        let timer = try XCTUnwrap(
            IntervalTimer(["blocks": .array([tabata]), "repeat": 2, "restBetween": 5], countdown: 3))
        XCTAssertEqual(
            timer.phases.map(\.kind), ["ready", "work", "rest", "work", "rest", "rest", "work", "rest", "work"])
        XCTAssertEqual(timer.seconds, 118)
        XCTAssertEqual(timer.phases[1].label, "knees")
        XCTAssertEqual(timer.position(at: 23).index, 2)
        XCTAssertEqual(timer.position(at: 117.5).remaining, 0.5)
        XCTAssertTrue(timer.position(at: 120).done)
        let long: JSON = [
            "blocks": .array([["kind": "emom", "every": 3600, "rounds": 5]]), "repeat": 1, "restBetween": 0,
        ]
        XCTAssertNil(IntervalTimer(long))
    }

    func testPlateTiesNearestLoadsAndWarmups() {
        XCTAssertEqual(PlateSet(bar: 20, plates: [20, 15]).load(for: 80), .exact([15, 15]))
        XCTAssertEqual(PlateSet.kilograms.load(for: 100), .exact([25, 15]))
        XCTAssertEqual(
            PlateSet.pounds.load(for: 137.5),
            .nearest(below: .init(total: 135, perSide: [45]), above: .init(total: 140, perSide: [45, 2.5])))
        XCTAssertEqual(PlateSet.pounds.warmupRamp(work: 225).map { $0.load.total }, [45, 110, 155, 190])
        XCTAssertEqual(PlateSet.pounds.warmupRamp(work: 65).map { $0.reps }, [10, 1])
    }

    func testStoredRowValidationAtEndOfCases() throws {
        for name in ["every-kind-written-by-the-app", "tombstones-and-deletions"] {
            let fixture = try Fixture.load(name)
            let step = try XCTUnwrap(fixture.actions.last)
            XCTAssertEqual(step["op"], "views.validateStoredRows")
            var counts = JSON.Fields()
            for kind in RecordKind.allCases {
                let rows = try XCTUnwrap(
                    fixture.expected[kind.role == nil ? "account" : "space"][kind.rawValue].elements)
                counts[kind.rawValue] = ["rows": .count(rows.count), "valid": .count(rows.filter(kind.isValid).count)]
            }
            XCTAssertEqual(JSON.object(counts), step["result"])
        }
    }
}
