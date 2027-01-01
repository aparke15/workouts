import XCTest
import WorkoutDomain
import WorkoutStore

private typealias JSON = RecordValue

// Exercise only the public, anonymous phone API. The logged first set
// holds the week. A local deletion on set 2 is newer than the backup
// unless the file really does carry a competing version of that log.
private enum GoalFile {
    static let logged: JSON = [
        "id": "first", "programId": "p", "exerciseId": "e", "setPlanId": "e:w1:s1",
        "week": 1, "date": 20, "done": true, "actualWeight": 60, "actualReps": 5, "updatedAt": 20,
    ]
    static let deleted: JSON = [
        "id": "second", "programId": "p", "exerciseId": "e", "setPlanId": "e:w1:s2",
        "week": 1, "date": 22, "done": true, "actualWeight": 45, "actualReps": 5, "updatedAt": 50, "deletedAt": 50,
    ]

    static func make(local: Bool = false, competing: Bool = false, unit: JSON = "kg",
                     name: JSON = "Row", metric: JSON = "weight_reps", perSide: JSON? = nil) throws -> Data {
        var ex = try XCTUnwrap(exercise.fields)
        ex["name"] = name
        ex["metric"] = metric
        ex["perSide"] = perSide
        if metric == "interval" {
            ex["timer"] = ["blocks": .array([["kind": "work", "time": 20]]), "repeat": 1, "restBetween": 0]
        }
        if !local && perSide != nil { ex["updatedAt"] = 40 }
        ex["progression"] = ["type": "double_progression", "unit": unit, "increment": 2]
        var first = try XCTUnwrap(manual.fields)
        first["createdAt"] = 1
        first["updatedAt"] = local ? 10 : 40
        first["goalWeight"] = local ? 40 : 45
        first["override"] = ["weight": local ? 60 : 80, "propagate": .bool(local)]
        let second: JSON = [
            "id": "e:w1:s2", "programId": "p", "exerciseId": "e", "week": 1, "setNumber": 2,
            "createdAt": 1, "updatedAt": 10, "goalWeight": 45, "goalReps": 12,
        ]
        var live = try XCTUnwrap(deleted.fields)
        live["deletedAt"] = nil
        live["updatedAt"] = competing ? 51 : 22
        return try BackupRules.phoneSnapshot([
            .programs: [block("p")], .days: [day("d", "p")], .exercises: [.object(ex)],
            .programStates: [["id": "p", "programId": "p", "status": "active", "updatedAt": 1]],
            .setPlans: [.object(first), second], .setLogs: local ? [logged, deleted] : [.object(live)],
        ], at: 60).jsonData()
    }

    static func seed(_ url: URL) async throws -> WorkoutStore {
        let store = try WorkoutStore(url: url)
        let first = try await store.previewPhoneRestore(make(local: true), in: .local, includeAccount: false, now: 100)
        let count = try await store.confirmPhoneRestore(first, stamp())
        XCTAssertEqual(count, 8)
        return store
    }

    static func review(_ store: WorkoutStore, _ preview: PhoneRestorePreview) async throws -> GoalConflict {
        do {
            _ = try await store.confirmPhoneRestoreWithSnapshot(preview, stamp())
            XCTFail("history was merged without a choice")
            throw StoreError.invalidRecord
        } catch let conflict as GoalConflict {
            return conflict
        }
    }

    static func exported(_ store: WorkoutStore) async throws -> JSON {
        let data = try await store.exportPhoneBackup(in: .local, at: 200)
        return try XCTUnwrap(JSON(json: data)["spaces"].elements?.first?["records"])
    }
}

extension WorkoutStoreTests {
    func testFileGoalReviewExcludesOlderLogButBlocksCompetingVersionAndRetainsActuals() async throws {
        for side in [GoalSide.local, .incoming] {
            let url = try temporaryStoreURL()
            let store = try await GoalFile.seed(url)
            let before = try await GoalFile.exported(store)
            let proposal = try await store.previewPhoneRestore(
                GoalFile.make(), in: .local, includeAccount: false, now: 100)
            XCTAssertEqual(proposal.changes, 1)
            XCTAssertEqual(proposal.spaceCounts["keptNewer"], 1)
            let review = try await GoalFile.review(store, proposal)
            XCTAssertNil(review.blocked)
            XCTAssertEqual(review.groups.count, 1)
            let group = try XCTUnwrap(review.groups.first)
            XCTAssertEqual(group.programName, "p")
            XCTAssertEqual(group.exerciseName, "Row")
            XCTAssertEqual(group.week, 1)
            let local = try XCTUnwrap(group.goals(for: .local).first)
            XCTAssertEqual(local.unit, "kg")
            XCTAssertEqual(local.generated.weight, 40)
            XCTAssertEqual(local.manual?.weight, 60)
            XCTAssertNil(local.manual?.reps)
            XCTAssertEqual(local.effective.reps, 12)
            XCTAssertTrue(local.continues)
            XCTAssertNil(review.resolution([:]))
            XCTAssertNil(review.resolution([1: .local]))
            let decision = try XCTUnwrap(review.resolution([0: side]))

            let competitor = try await store.previewPhoneRestore(
                GoalFile.make(competing: true), in: .local, includeAccount: false, now: 100)
            XCTAssertEqual(competitor.changes, 2)
            let blocked = try await GoalFile.review(store, competitor)
            XCTAssertEqual(blocked.blocked, .incompatible)
            XCTAssertNil(blocked.resolution([0: side]))
            do {
                _ = try await store.confirmPhoneRestoreWithSnapshot(competitor, stamp(), resolution: decision)
                XCTFail("a valid goal choice must never authorize a competing log")
            } catch let conflict as GoalConflict {
                XCTAssertEqual(conflict.blocked, .incompatible)
            }
            let unchanged = try await GoalFile.exported(store)
            XCTAssertEqual(unchanged, before)

            let result = try await store.confirmPhoneRestoreWithSnapshot(proposal, stamp(), resolution: decision)
            XCTAssertEqual(result.merged, 1)
            let chosen: JSON = side == .local ? 60 : 80
            let program = try XCTUnwrap(result.snapshot.program)
            XCTAssertEqual(program.progress.logs, [GoalFile.logged])
            XCTAssertEqual(program.progress.plans.first?["override"]["weight"], chosen)

            let reopened = try WorkoutStore(url: url)
            let after = try await GoalFile.exported(reopened)
            XCTAssertEqual(after["setLogs"], .array([GoalFile.logged, GoalFile.deleted]))
            let plan = try XCTUnwrap(after["setPlans"].elements?.first)
            XCTAssertEqual(plan["override"]["weight"], chosen)
            XCTAssertEqual(plan["goalWeight"], side == .local ? 40 : 45)
            XCTAssertEqual(plan["updatedAt"], side == .local ? 100 : 40)
            let again = try await reopened.previewPhoneRestore(
                GoalFile.make(), in: .local, includeAccount: false, now: 100)
            XCTAssertEqual(again.changes, 0)
        }
    }

    func testFileGoalReviewComparesEffectivePerSideAndRejectsSubstitutedDecision() async throws {
        let neither: JSON = ["weight": false, "amount": false]
        let weight: JSON = ["weight": true]
        let amount: JSON = ["amount": true]
        let both: JSON = ["weight": true, "amount": true]
        let cases: [(JSON, JSON, JSON?, JSON?, JSON?, JSON)] = [
            // Name, metric, local setting, compatible file, conflicting file, effective local.
            ("Press", "weight_reps", neither, [:], weight, neither),
            ("Press", "weight_reps", nil, neither, amount, neither),
            ("lateral raise", "weight_reps", nil, weight, [:], weight),
            ("lateral raise", "weight_reps", [:], neither, nil, neither),
            ("Bulgarian split squat", "weight_reps", both, nil, weight, both),
            ("side plank", "time", nil, amount, neither, amount),
            ("side plank", "interval", both, neither, nil, neither),
        ]
        for (name, metric, here, match, mismatch, expected) in cases {
            let url = try temporaryStoreURL()
            let store = try WorkoutStore(url: url)
            func preview(_ setting: JSON?, local: Bool = false) async throws -> PhoneRestorePreview {
                let file = try GoalFile.make(local: local, name: name, metric: metric, perSide: setting)
                return try await store.previewPhoneRestore(file, in: .local, includeAccount: false, now: 100)
            }
            _ = try await store.confirmPhoneRestore(preview(here, local: true), stamp())
            let before = try await GoalFile.exported(store)
            let compatible = try await preview(match)
            let review = try await GoalFile.review(store, compatible)
            XCTAssertNil(review.blocked, "\(name)")
            let group = try XCTUnwrap(review.groups.first)
            let local = try XCTUnwrap(group.goals(for: .local).first)
            XCTAssertEqual(local.effective.weight, 60)
            XCTAssertEqual(local.perSide.weight, expected["weight"] == true, "\(name)")
            XCTAssertEqual(local.perSide.amount, expected["amount"] == true, "\(name)")
            XCTAssertEqual(group.goals(for: .incoming).first?.perSide, local.perSide)
            let decision = try XCTUnwrap(review.resolution([0: .incoming]))
            if metric != "interval" {
                let incompatible = try await preview(mismatch)
                let blocked = try await GoalFile.review(store, incompatible)
                XCTAssertEqual(blocked.blocked, .perSide, "\(name)")
                XCTAssertNotEqual(blocked.groups.first?.goals(for: .incoming).first?.perSide, local.perSide)
                XCTAssertNil(blocked.resolution([0: .incoming]))
                XCTAssertNil(blocked.resolution([0: .local]))
                do {
                    _ = try await store.confirmPhoneRestoreWithSnapshot(incompatible, stamp(), resolution: decision)
                    XCTFail("choices must not authorize different counting rules")
                } catch let error as GoalConflict { XCTAssertEqual(error.blocked, .perSide) }
            }
            let unchanged = try await GoalFile.exported(WorkoutStore(url: url))
            XCTAssertEqual(unchanged, before)
            let result = try await store.confirmPhoneRestoreWithSnapshot(compatible, stamp(), resolution: decision)
            XCTAssertEqual(result.snapshot.program?.progress.logs, [GoalFile.logged])
            XCTAssertEqual(result.snapshot.program?.progress.plans.first?["override"]["weight"], 80)
        }
    }

    func testFileGoalReviewPositionsFollowLoggerAfterFullSwap() async throws {
        func file(local: Bool) throws -> Data {
            var program = try XCTUnwrap(block("p").fields)
            program["weeks"] = 2
            var earlier = try XCTUnwrap(day("earlier", "p").fields)
            earlier["order"] = -1
            var giver = try XCTUnwrap(exercise.fields)
            giver["id"] = "giver"
            giver["name"] = "Pull"
            giver["defaultSets"] = 1
            giver["weekSetCounts"] = ["1": 0]
            var rows: [RecordKind: [JSON]] = [
                .programs: [.object(program)], .days: [day("d", "p"), .object(earlier)],
                .programStates: [["id": "p", "programId": "p", "status": "active", "updatedAt": 1]],
                .exercises: [.object(giver)],
                .setPlans: [["id": "giver:w1:s1", "programId": "p", "exerciseId": "giver",
                             "week": 1, "setNumber": 1, "deletedAt": 10, "updatedAt": 10]],
            ]
            // File order and primary key order both put the second Row first.
            for id in ["a", "z"] {
                var ex = try XCTUnwrap(exercise.fields)
                ex["id"] = .string(id)
                ex["defaultSets"] = 1
                ex["order"] = id == "a" ? 1 : .fraction(0.5)
                if id == "z" {
                    ex["swapOf"] = "giver"
                    ex["activeUntilWeek"] = 1
                }
                rows[.exercises, default: []].append(.object(ex))
                var plan = try XCTUnwrap(manual.fields)
                plan["id"] = .string("\(id):w1:s1")
                plan["exerciseId"] = .string(id)
                plan["updatedAt"] = local ? 10 : 40
                plan["override"] = ["weight": local ? (id == "a" ? 60 : 65) : 80, "propagate": false]
                rows[.setPlans, default: []].append(.object(plan))
                if local {
                    var log = try XCTUnwrap(GoalFile.logged.fields)
                    log["id"] = .string("log-\(id)")
                    log["exerciseId"] = .string(id)
                    log["setPlanId"] = plan["id"]
                    rows[.setLogs, default: []].append(.object(log))
                }
            }
            return try BackupRules.phoneSnapshot(rows, at: 60).jsonData()
        }

        let store = try WorkoutStore(url: temporaryStoreURL())
        let local = try await store.previewPhoneRestore(file(local: true), in: .local, includeAccount: false, now: 100)
        let seed = try await store.confirmPhoneRestoreWithSnapshot(local, stamp())
        let program = try XCTUnwrap(seed.snapshot.program)
        let logger = program.day("d", week: 1).exercises
        XCTAssertEqual(logger.map(\.id), ["z", "a"])
        XCTAssertEqual(program.day("d", week: 2).exercises.map(\.id), ["giver", "a"])
        let preview = try await store.previewPhoneRestore(file(local: false), in: .local, includeAccount: false, now: 100)
        let review = try await GoalFile.review(store, preview)
        XCTAssertNil(review.blocked)
        XCTAssertEqual(review.groups.map(\.exerciseName), ["Row", "Row"])
        var choices = [Int: GoalSide]()
        for (index, group) in review.groups.enumerated() {
            let location = try XCTUnwrap(group.location)
            XCTAssertEqual(location.dayNumber, 2)
            XCTAssertEqual(location.dayName, "A")
            let id: RecordKey = group.goals(for: .local).first?.effective.weight == 65 ? "z" : "a"
            XCTAssertEqual(location.exerciseNumber, try XCTUnwrap(logger.firstIndex { $0.id == id }) + 1)
            choices[index] = location.exerciseNumber == 1 ? .incoming : .local
        }
        let result = try await store.confirmPhoneRestoreWithSnapshot(
            preview, stamp(), resolution: XCTUnwrap(review.resolution(choices)))
        let resolved = try XCTUnwrap(result.snapshot.program).day("d", week: 1)
        XCTAssertEqual(resolved.plans.map { $0["override"]["weight"] }, [80, 60])
        XCTAssertEqual(resolved.logs.count, 2)
    }

    /// This clock is behind the file's goal, and the choice still counts as the later one.
    func testFileGoalReviewKeepsLocalGoalsOnASlowClock() async throws {
        let store = try await GoalFile.seed(temporaryStoreURL())
        let preview = try await store.previewPhoneRestore(GoalFile.make(), in: .local, includeAccount: false, now: 100)
        let review = try await GoalFile.review(store, preview)
        let decision = try XCTUnwrap(review.resolution([0: .local]))
        _ = try await store.confirmPhoneRestoreWithSnapshot(preview, stamp("unused", 30), resolution: decision)
        let after = try await GoalFile.exported(store)
        let plan = try XCTUnwrap(after["setPlans"].elements?.first)
        XCTAssertEqual(plan["override"]["weight"], 60)
        XCTAssertEqual(plan["overrideAt"], 30)
        XCTAssertEqual(plan["updatedAt"], 41)
        let again = try await store.previewPhoneRestore(GoalFile.make(), in: .local, includeAccount: false, now: 100)
        XCTAssertEqual(again.changes, 0)
    }

    func testFileGoalReviewRejectsSubstitutionAndStaleDecision() async throws {
        let store = try await GoalFile.seed(temporaryStoreURL())
        let before = try await GoalFile.exported(store)
        let preview = try await store.previewPhoneRestore(GoalFile.make(), in: .local, includeAccount: false, now: 100)
        let review = try await GoalFile.review(store, preview)
        let decision = try XCTUnwrap(review.resolution([0: .local]))
        let other = try await store.previewPhoneRestore(GoalFile.make(), in: .local, includeAccount: false, now: 100)
        do {
            _ = try await store.confirmPhoneRestoreWithSnapshot(other, stamp(), resolution: decision)
            XCTFail("different preview")
        } catch GoalReviewError.changed {}
        let changedUnit = try await store.previewPhoneRestore(
            GoalFile.make(unit: "lb"), in: .local, includeAccount: false, now: 100)
        let unsafe = try await GoalFile.review(store, changedUnit)
        XCTAssertEqual(unsafe.blocked, .incompatible)
        XCTAssertEqual(unsafe.groups.first?.goals(for: .local).first?.unit, "kg")
        XCTAssertEqual(unsafe.groups.first?.goals(for: .incoming).first?.unit, "lb")
        let unchanged = try await GoalFile.exported(store)
        XCTAssertEqual(unchanged, before)
        try await store.command(in: .local) { tx in
            try tx.put(.accountSettings, payload: #"{"id":"settings","updatedAt":101}"#)
        }
        do {
            _ = try await store.confirmPhoneRestoreWithSnapshot(preview, stamp(), resolution: decision)
            XCTFail("store revision changed")
        } catch PhoneBackupError.stalePreview {}
        let newPreview = try await store.previewPhoneRestore(GoalFile.make(), in: .local, includeAccount: false, now: 101)
        do {
            _ = try await store.confirmPhoneRestoreWithSnapshot(newPreview, stamp(), resolution: decision)
            XCTFail("stale decision on refreshed preview")
        } catch GoalReviewError.changed {}
        let after = try await GoalFile.exported(store)
        XCTAssertEqual(after, before)
    }
}
