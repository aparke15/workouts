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

    static func make(local: Bool = false, competing: Bool = false, unit: JSON = "kg") throws -> Data {
        var ex = try XCTUnwrap(exercise.fields)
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

    func testFileGoalReviewRejectsSubstitutionClockAndStaleDecision() async throws {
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
        do {
            _ = try await store.confirmPhoneRestoreWithSnapshot(preview, stamp("unused", 40), resolution: decision)
            XCTFail("the local edit would tie")
        } catch GoalReviewError.clock {}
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
