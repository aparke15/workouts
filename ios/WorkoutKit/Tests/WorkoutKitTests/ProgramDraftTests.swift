import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private struct DraftIDs: IDSource {
    func nextID() -> String { UUID().uuidString.lowercased() }
}
private func writeAt(_ time: Int64) -> TrainingWrite { TrainingWrite(at: time, ids: DraftIDs()) }
private let rowInput: RecordValue = ["name": "Row", "metric": "weight_reps", "repRange": "8-12",
    "defaultSets": 1, "startWeight": 20, "restSeconds": 0,
    "progression": ["type": "double_progression", "unit": "kg", "increment": .numeric(2.5)]]

extension WorkoutStoreTests {
    func testProgramDraftJourneyBackupRestartAndWebComparison() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let ids = try await store.command(in: .local) { tx in
            let original = try tx.beginDraft(name: DraftSource.builtInName, from: .builtIn,
                                             reviewing: tx.programLineup(), writeAt(100))
            XCTAssertTrue(try tx.programLineup().schedule.entries.isEmpty)
            let full = try tx.trainingProgram(original)
            XCTAssertEqual(full.progress.days.count, 5)
            XCTAssertEqual(full.progress.exercises.count, 29)
            XCTAssertEqual(full.allPlans.count, 582)
            XCTAssertThrowsError(try tx.startWorkout(program: original, day: full.progress.days[0].id,
                                                      week: 1, stamp("bad")))
            try tx.finishDraft(original, makeActive: true, reviewing: tx.programLineup(), writeAt(110))
            let scratch = try tx.beginDraft(name: "home block", from: .scratch(weeks: 4, type: .strength),
                                            reviewing: tx.programLineup(), writeAt(120))
            try tx.addDay(program: scratch, name: "full body", writeAt(130))
            return (original, scratch)
        }
        let (original, scratch) = ids
        let backup = try await store.exportPhoneBackup(in: .local, at: 140)
        let other = try WorkoutStore(url: temporaryStoreURL())
        let preview = try await other.previewPhoneRestore(backup, in: .local, includeAccount: false, now: 150)
        _ = try await other.confirmPhoneRestore(preview, writeAt(160))
        for writer in [other, try WorkoutStore(url: url)] {
            try await writer.command(in: .local) { tx in
                let read = try tx.trainingSnapshot(draft: scratch)
                XCTAssertEqual(read.draft?.progress.days.first?["name"], "full body")
                XCTAssertEqual(read.draft?.progress.weeks, 4)
                XCTAssertEqual(read.lineup?.drafts.map(\.id), [scratch])
                XCTAssertEqual(read.program?.program.id, original)
                XCTAssertEqual(try tx.pendingKeys(.programs).count, 2)
            }
        }
        let summer = try await store.command(in: .local) { tx in
            try tx.finishDraft(scratch, makeActive: false, reviewing: tx.programLineup(), writeAt(170))
            XCTAssertEqual(try tx.programLineup().schedule.entry(scratch)?.status, .inactive)
            XCTAssertEqual(try tx.activeProgramID(), original)
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "updatedAt": 180])
            let summer = try tx.beginDraft(name: DraftSource.builtInName, from: .builtIn,
                                           reviewing: tx.programLineup(), writeAt(190))
            try tx.renameDraft(summer, to: " summer block ", reviewing: tx.programLineup(), writeAt(200))
            try tx.resizeDraft(summer, adding: false, reviewing: tx.programLineup(), writeAt(210))
            let draft = try tx.trainingProgram(summer)
            XCTAssertEqual(draft.allPlans.count, 485)
            XCTAssertEqual(draft.progress.exercises.first { $0["metric"] == "weight_reps" }?["progression"]["increment"], .numeric(2.5))
            XCTAssertEqual(try tx.trainingProgram(original).allPlans.count, 582)
            return summer
        }
        let review = try await store.command(in: .local) { try $0.programLineup() }
        do {
            try await store.command(in: .local) { tx in
                XCTAssertThrowsError(try tx.finishDraft(summer, makeActive: true, reviewing: review, writeAt(220))) {
                    XCTAssertEqual($0 as? ProgramScheduleError, .needsConfirmation)
                }
                try tx.finishDraft(summer, makeActive: true, reviewing: review, confirmed: true, writeAt(220))
                XCTAssertEqual(try tx.activeProgramID(), summer)
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.activeProgramID(), original)
            XCTAssertNil(try tx.record(.programStates, key: summer))
            let old = try XCTUnwrap(tx.record(.programs, key: summer)?.pending)
            try tx.finishDraft(summer, makeActive: true, reviewing: review, confirmed: true, writeAt(230))
            try tx.settle(.programs, id: summer.requireString(), pending: old)
            let latest = try XCTUnwrap(tx.record(.programs, key: summer)?.pending)
            XCTAssertGreaterThan(latest, old)
            XCTAssertEqual(try tx.record(.programStates, key: original)?.pending, latest)
            XCTAssertEqual(try tx.record(.programStates, key: summer)?.pending, latest)
            XCTAssertEqual(try tx.activeProgramID(), summer)
            let maybe = try tx.beginDraft(name: "maybe later", from: .scratch(weeks: 6, type: .strength),
                                          reviewing: tx.programLineup(), writeAt(240))
            XCTAssertThrowsError(try tx.discardDraft(maybe, reviewing: tx.programLineup(), confirmed: false, writeAt(250)))
            try tx.discardDraft(maybe, reviewing: tx.programLineup(), confirmed: true, writeAt(260))
            XCTAssertNotNil(try tx.record(.programs, key: maybe)?.deletedAt)
            XCTAssertTrue(try tx.programLineup().drafts.isEmpty)
            XCTAssertEqual(try tx.programLineup().schedule.entries.count, 3)
        }
        if let path = ProcessInfo.processInfo.environment["DRAFT_REPLAY_DIR"] {
            let dir = URL(fileURLWithPath: path)
            try backup.write(to: dir.appendingPathComponent("waiting.json"))
            let final = try await store.exportPhoneBackup(in: .local, at: 300)
            try final.write(to: dir.appendingPathComponent("completed.json"))
        }
    }

    func testProgramDraftSavedTemplateOverridesCountsAndIsolation() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            _ = try tx.createProgram(name: "Source", weeks: 2, type: .cardio, stamp("t"))
            try tx.addDay(program: "t", name: "Pull", stamp("d"))
            try tx.addExercise(program: "t", day: "d", input: rowInput, stamp("row"))
            try tx.setGoal(program: "t", plan: "row:w1:s1", weight: 50, reps: 9, future: true, stamp("goal"))
            try tx.revise(.exercises, payload(tx, .exercises, "row"), stamp()) {
                $0["weekSetCounts"] = ["2": 2]
                $0["supersetId"] = "pair"
            }
            try tx.addExercise(program: "t", day: "d", input: rowInput, stamp("temporary"))
            try tx.revise(.exercises, payload(tx, .exercises, "temporary"), stamp()) {
                $0["activeUntilWeek"] = 1
            }
            try tx.regenerate("t", stamp())
            try tx.revise(.programs, payload(tx, .programs, "t"), stamp()) {
                $0["isTemplate"] = true
                $0["endedAt"] = 90
                $0["tags"] = .array(["test"])
                $0["future"] = true
            }
        }
        let review = try await store.command(in: .local) { try $0.programLineup() }
        do {
            try await store.command(in: .local) { tx in
                _ = try tx.beginDraft(name: "Collision", from: .template("t"), reviewing: review, stamp("d"))
            }
            XCTFail()
        } catch StoreError.invalidRecord {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(review.templates.map(\.id), ["t"])
            XCTAssertNil(try tx.record(.programs, id: "d"))
            let before = try tx.trainingProgram("t")
            let copy = try tx.beginDraft(name: "Copy", from: .template("t"), reviewing: review, writeAt(120))
            try tx.resizeDraft(copy, adding: true, reviewing: tx.programLineup(), writeAt(130))
            let full = try tx.trainingProgram(copy)
            XCTAssertEqual(full.program["future"], true)
            XCTAssertEqual(full.program["tags"], .array(["test"]))
            XCTAssertEqual(full.program["type"], "cardio")
            XCTAssertEqual(full.program["isTemplate"], false)
            XCTAssertFalse(full.program.has("endedAt"))
            XCTAssertEqual(full.progress.exercises.count, 1)
            let ex = try XCTUnwrap(full.progress.exercises.first)
            XCTAssertEqual(ex["supersetId"], "pair")
            XCTAssertEqual(ex.setCount(week: 3), 2)
            XCTAssertNotEqual(ex.id, "row")
            XCTAssertNotEqual(ex["dayId"], "d")
            XCTAssertEqual(full.allPlans.count, 5)
            let slot = SlotID.plan(ex.id, week: 1, set: 1)
            XCTAssertEqual(try payload(tx, .setPlans, slot)["override"]["weight"], 50)
            XCTAssertEqual(try tx.trainingProgram("t").allPlans, before.allPlans)
            XCTAssertEqual(try tx.trainingProgram("t").program, before.program)
            XCTAssertThrowsError(try tx.renameDraft("t", to: "Bad", reviewing: tx.programLineup(), stamp()))
            XCTAssertThrowsError(try tx.discardDraft("t", reviewing: tx.programLineup(), confirmed: true, stamp()))
        }
        if let path = ProcessInfo.processInfo.environment["DRAFT_REPLAY_DIR"] {
            let dir = URL(fileURLWithPath: path)
            let file = try await store.exportPhoneBackup(in: .local, at: 140)
            try file.write(to: dir.appendingPathComponent("saved.json"))
        }
    }

    func testProgramDraftStaleReviewWorkoutAndSpaceGuards() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let peer = try WorkoutStore(url: url)
        let review = try await store.command(in: .local) { tx in
            _ = try tx.beginDraft(name: "Draft", from: .scratch(weeks: 1, type: .strength),
                                  reviewing: tx.programLineup(), stamp("draft"))
            XCTAssertThrowsError(try tx.resizeDraft("draft", adding: false, reviewing: tx.programLineup(), stamp()))
            return try tx.programLineup()
        }
        try await peer.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.renameDraft("draft", to: "Wrong", reviewing: review, stamp()))
            try tx.renameDraft("draft", to: "Updated", reviewing: tx.programLineup(), stamp("new", 105))
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.discardDraft("draft", reviewing: review, confirmed: true, stamp()))
            XCTAssertThrowsError(try tx.finishDraft("draft", makeActive: true, reviewing: review, confirmed: true, stamp()))
            XCTAssertThrowsError(try tx.resizeDraft("draft", adding: true, reviewing: review, stamp()))
            try tx.startOneOff(name: "Busy", stamp("busy", 110))
            let busy = try tx.programLineup()
            XCTAssertThrowsError(try tx.finishDraft("draft", makeActive: true, reviewing: busy, stamp()))
            XCTAssertThrowsError(try tx.discardDraft("draft", reviewing: busy, confirmed: true, stamp()))
            XCTAssertThrowsError(try tx.beginDraft(name: "Blocked", from: .builtIn, reviewing: busy, writeAt(111)))
            XCTAssertEqual(try tx.session()?.dayId, "busy")
            try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), stamp("stop", 112))
        }
        let other = try await store.switchShownSpace(owner: .account("sam"), id: "same")
        try await store.command(in: other) { tx in
            XCTAssertTrue(try tx.programLineup().drafts.isEmpty)
            XCTAssertThrowsError(try tx.beginDraft(name: "Leak", from: .builtIn, reviewing: review, writeAt(120)))
            XCTAssertTrue(try tx.pendingKeys(.programs).isEmpty)
        }
        let homeAgain = try await store.switchShownSpace(owner: .anonymous, id: ShownSpace.local.id)
        try await store.command(in: homeAgain) { tx in
            XCTAssertThrowsError(try tx.renameDraft("draft", to: "Old", reviewing: review, stamp()))
            XCTAssertEqual(try tx.programLineup().drafts.first?["name"], "Updated")
        }
    }
}

extension WorkoutStoreTests {
    func testProgramDraftDisplacesQueuedKeepsHistoryOtherTypesAndPendingVersions() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            _ = try tx.createProgram(name: "Strength", weeks: 2, stamp("current"))
            try tx.activate("current", stamp())
            try tx.addDay(program: "current", name: "Lift", stamp("day"))
            try tx.addExercise(program: "current", day: "day", input: rowInput, stamp("row"))
            try tx.startWorkout(program: "current", day: "day", week: 1, stamp("start", 200))
            try tx.logSet(plan: "row:w1:s1", weight: 25, reps: 10, stamp("work", 250))
            try tx.finishWorkout(stamp("finished", 300))
            _ = try tx.createProgram(name: "Next", weeks: 2, stamp("next"))
            try tx.changeProgram("next", action: .queue, reviewing: tx.programLineup(), stamp())
            _ = try tx.createProgram(name: "Run", weeks: 2, type: .cardio, stamp("runs"))
            try tx.activate("runs", stamp())
            _ = try tx.beginDraft(name: "Fresh", from: .scratch(weeks: 2, type: .strength),
                                  reviewing: tx.programLineup(), stamp("fresh", 350))
        }
        let old = try await store.command(in: .local) { tx in
            let saved = try payload(tx, .setLogs, "work")
            let run = try payload(tx, .programStates, "runs")
            let review = try tx.programLineup()
            XCTAssertEqual(review.schedule.next(after: "current")?.id, "next")
            XCTAssertThrowsError(try tx.finishDraft("fresh", makeActive: true, reviewing: review, stamp()))
            try tx.finishDraft("fresh", makeActive: true, reviewing: review, confirmed: true, stamp("go", 400))
            return (saved, run)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let lineup = try tx.programLineup()
            XCTAssertEqual(lineup.schedule.current.map(\.id), ["fresh", "runs"])
            XCTAssertEqual(lineup.schedule.entry("next")?.status, .inactive)
            XCTAssertEqual(lineup.schedule.entry("current")?.status, .inactive)
            XCTAssertEqual(try payload(tx, .setLogs, "work"), old.0)
            XCTAssertEqual(try payload(tx, .programStates, "runs"), old.1)
            XCTAssertEqual(try tx.liveRows(.workouts, program: "current").count, 1)
            let version = try XCTUnwrap(tx.record(.programs, id: "fresh")?.pending)
            for id in ["fresh", "current", "next"] {
                XCTAssertEqual(try tx.record(.programStates, id: id)?.pending, version)
            }
            XCTAssertThrowsError(try tx.discardDraft("fresh", reviewing: lineup, confirmed: true, stamp()))
            XCTAssertThrowsError(try tx.finishDraft("fresh", makeActive: false, reviewing: lineup, stamp()))
        }
    }

    func testProgramDraftResizeForeignSlotAndOversizedCopyRollback() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            _ = try tx.beginDraft(name: "Draft", from: .scratch(weeks: 1, type: .strength),
                                  reviewing: tx.programLineup(), stamp("p"))
            try tx.addDay(program: "p", name: "Day", stamp("d"))
            try tx.addExercise(program: "p", day: "d", input: rowInput, stamp("e"))
            try tx.write(.setPlans, ["id": "e:w2:s1", "programId": "elsewhere", "exerciseId": "foreign",
                                     "week": 2, "setNumber": 1, "updatedAt": 120, "goalWeight": 99])
            try tx.resizeDraft("p", adding: true, reviewing: tx.programLineup(), stamp("safe", 140))
            XCTAssertEqual(try payload(tx, .setPlans, "e:w2:s1")["goalWeight"], 99)
            XCTAssertEqual(try payload(tx, .setPlans, "safe")["exerciseId"], "e")
            try tx.resizeDraft("p", adding: false, reviewing: tx.programLineup(), stamp("down", 150))
            XCTAssertNotNil(try tx.record(.setPlans, id: "safe")?.deletedAt)
            XCTAssertNil(try tx.record(.setPlans, id: "e:w2:s1")?.deletedAt)
            try tx.write(.programs, ["id": "t", "name": "T", "isTemplate": true, "weeks": 1,
                                    "updatedAt": 200, "notes": .string(String(repeating: "a", count: 99800))])
        }
        let review = try await store.command(in: .local) { tx in
            _ = try tx.checkedPhoneBackup(at: 300)
            return try tx.programLineup()
        }
        do {
            try await store.command(in: .local) { tx in
                _ = try tx.beginDraft(name: String(repeating: "x", count: 200),
                                      from: .template("t"), reviewing: review, stamp("copy", 301))
            }
            XCTFail()
        } catch PhoneBackupError.rowsWouldBeSkipped {}
        try await store.command(in: .local) { tx in
            XCTAssertNil(try tx.record(.programs, id: "copy"))
            try tx.checkLineup(review)
            _ = try tx.checkedPhoneBackup(at: 305)
        }
    }
}

extension WorkoutStoreTests {
    private func aheadDraftFile(at time: Double) async throws -> Data {
        let source = try WorkoutStore(url: temporaryStoreURL())
        try await source.command(in: .local) { tx in
            _ = try tx.createProgram(name: "Current", weeks: 2, stamp("current"))
            try tx.activate("current", stamp())
            _ = try tx.createProgram(name: "Next", weeks: 2, stamp("next"))
            try tx.changeProgram("next", action: .queue, reviewing: tx.programLineup(), stamp())
            for name in ["edit", "complete", "inactive", "discard"] {
                _ = try tx.beginDraft(name: name, from: .scratch(weeks: 2, type: .strength),
                                      reviewing: tx.programLineup(), stamp(name))
            }
            try tx.addDay(program: "edit", name: "Pull", stamp("day"))
            try tx.addExercise(program: "edit", day: "day", input: rowInput, stamp("row"))
            try tx.addExercise(program: "edit", day: "day", input: rowInput, stamp("pair"))
            try tx.revise(.exercises, payload(tx, .exercises, "row"), stamp()) {
                $0["weekSetCounts"] = ["1": 2]
            }
            try tx.regenerate("edit", stamp())
            for kind: RecordKind in [.programs, .days, .programStates, .exercises, .setPlans] {
                for row in try tx.programRowsForLineup(kind) {
                    var fields = try XCTUnwrap(row.fields)
                    fields["updatedAt"] = .numeric(time)
                    try tx.write(kind, .object(fields))
                }
            }
        }
        return try await source.exportPhoneBackup(in: .local, at: Int64(time))
    }

    private func replayDraft(_ file: Data, at url: URL, now: Int64, unchanged: Bool) async throws {
        let store = try WorkoutStore(url: url)
        let preview = try await store.previewPhoneRestore(file, in: .local, includeAccount: false, now: now)
        XCTAssertEqual(preview.skipped["future"], 0)
        let merged = try await store.confirmPhoneRestore(preview, writeAt(now))
        if unchanged { XCTAssertEqual(merged, 0) } else { XCTAssertGreaterThan(merged, 0) }
    }

    func testProgramDraftAheadCompletionAndDiscardSurviveReopenAndRepeatedRestore() async throws {
        let url = try temporaryStoreURL()
        let file = try await aheadDraftFile(at: 601_000)
        try await replayDraft(file, at: url, now: 1000, unchanged: false)
        let store = try WorkoutStore(url: url)
        let revision = try await store.command(in: .local) { tx in
            try tx.finishDraft("complete", makeActive: true, reviewing: tx.programLineup(),
                               confirmed: true, writeAt(1100))
            try tx.finishDraft("inactive", makeActive: false, reviewing: tx.programLineup(), writeAt(1200))
            try tx.discardDraft("discard", reviewing: tx.programLineup(), confirmed: true, writeAt(1300))
            return try XCTUnwrap(tx.record(.programs, id: "complete")?.pending)
        }
        for now: Int64 in [1400, 1500] {
            try await replayDraft(file, at: url, now: now, unchanged: true)
            let reopened = try WorkoutStore(url: url)
            try await reopened.command(in: .local) { tx in
                let review = try tx.programLineup()
                XCTAssertEqual(review.drafts.map(\.id), ["edit"])
                XCTAssertEqual(review.schedule.current(.strength)?.id, "complete")
                for key: RecordKey in ["current", "next", "inactive"] {
                    XCTAssertEqual(review.schedule.entry(key)?.status, .inactive)
                }
                XCTAssertNotNil(try tx.record(.programs, id: "discard")?.deletedAt)
                XCTAssertEqual(try tx.record(.programs, id: "complete")?.pending, revision)
                XCTAssertEqual(try tx.record(.programStates, id: "current")?.pending, revision)
            }
        }
    }

    func testProgramDraftAheadFractionalResizeReusesRemovedSlotsAndKeepsEdits() async throws {
        let url = try temporaryStoreURL()
        let file = try await aheadDraftFile(at: 601_000.875)
        try await replayDraft(file, at: url, now: 1000, unchanged: false)
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try tx.renameDraft("edit", to: "Changed", reviewing: tx.programLineup(), writeAt(1100))
            try tx.linkToNext(program: "edit", day: "day", week: 1, exercise: "row", next: "pair",
                              link: true, stamp("group", 1100))
            try tx.setGoal(program: "edit", plan: "row:w1:s1", weight: 55, reps: 9, future: true, writeAt(1100))
            XCTAssertEqual(try payload(tx, .setPlans, "row:w2:s1")["goalWeight"], 55)
        }
        let edited = try await store.exportPhoneBackup(in: .local, at: 1100)
        try await replayDraft(file, at: url, now: 1100, unchanged: true)
        try await store.command(in: .local) { tx in
            let derived = try payload(tx, .setPlans, "row:w2:s1")
            XCTAssertEqual(derived["goalWeight"], 55)
            XCTAssertGreaterThan(try XCTUnwrap(derived["updatedAt"].number), 601_000.875)
            try tx.resizeDraft("edit", adding: false, reviewing: tx.programLineup(), writeAt(1100))
        }
        let smaller = try await store.exportPhoneBackup(in: .local, at: 1100)
        try await replayDraft(edited, at: url, now: 1100, unchanged: true)
        try await replayDraft(file, at: url, now: 1100, unchanged: true)
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let draft = try tx.checkDraft("edit", reviewing: tx.programLineup())
            XCTAssertEqual(draft["name"], "Changed")
            XCTAssertEqual(draft["weeks"], 1)
            XCTAssertNotNil(try tx.record(.setPlans, id: "row:w2:s1")?.deletedAt)
            try tx.resizeDraft("edit", adding: true, reviewing: tx.programLineup(), writeAt(1100))
        }
        for old in [smaller, file, edited, smaller] {
            try await replayDraft(old, at: url, now: 1100, unchanged: true)
            let check = try WorkoutStore(url: url)
            try await check.command(in: .local) { tx in
                let draft = try tx.checkDraft("edit", reviewing: tx.programLineup())
                XCTAssertEqual(draft["weeks"], 2)
                XCTAssertEqual(try payload(tx, .exercises, "row")["weekSetCounts"]["2"], 2)
                XCTAssertEqual(try payload(tx, .exercises, "pair")["supersetId"], "group")
                XCTAssertEqual(try payload(tx, .setPlans, "row:w1:s1")["override"]["weight"], 55)
                let plan = try payload(tx, .setPlans, "row:w2:s1")
                XCTAssertFalse(plan.has("deletedAt"))
                XCTAssertEqual(plan["goalWeight"], 55)
                XCTAssertGreaterThan(try XCTUnwrap(plan["updatedAt"].number), 601_000.875)
            }
        }
    }

    func testProgramDraftAheadLimitChecksRealClockAndRollsBackActivation() async throws {
        let url = try temporaryStoreURL()
        let file = try await aheadDraftFile(at: Double(1000 + BackupRules.maxAhead))
        try await replayDraft(file, at: url, now: 1000, unchanged: false)
        let store = try WorkoutStore(url: url)
        let before = try await store.command(in: .local) { tx in
            (try tx.programLineup(), try tx.record(.programs, id: "complete")?.pending)
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.finishDraft("complete", makeActive: true, reviewing: before.0, confirmed: true, writeAt(1000))
            }
            XCTFail("A newer version no longer fits in this phone's restore window")
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) {
            XCTAssertGreaterThan(skipped["future"].int ?? 0, 0)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let review = try tx.programLineup()
            XCTAssertEqual(review.schedule, before.0.schedule)
            XCTAssertEqual(try tx.record(.programs, id: "complete")?.pending, before.1)
            XCTAssertNil(try tx.record(.programStates, id: "complete"))
            try tx.finishDraft("complete", makeActive: true, reviewing: review, confirmed: true, writeAt(1001))
        }
        try await replayDraft(file, at: url, now: 1002, unchanged: true)
    }
}
