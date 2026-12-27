import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private func seedEditor(_ tx: borrowing StoreCommand) throws {
    _ = try tx.createProgram(name: "Block", weeks: 2, stamp("p"))
    try tx.activate("p", stamp())
    try tx.addDay(program: "p", name: "Lift", stamp("a"))
    try tx.addDay(program: "p", name: "Pull", stamp("b"))
    for (name, day) in [("Press", "a"), ("Curl", "a"), ("Row", "b")] {
        let input: RecordValue = ["name": .string(name), "metric": "weight_reps", "defaultSets": 1,
            "repRange": "8-12", "startWeight": 20, "restSeconds": 0,
            "progression": ["type": "double_progression", "unit": "kg", "increment": 2]]
        _ = try tx.addExercise(program: "p", day: RecordKey(day), input: input, stamp(name))
    }
    try tx.revise(.exercises, payload(tx, .exercises, "Press"), stamp()) {
        $0["weekSetCounts"] = ["2": 2]
        $0["custom"] = "untouched"
    }
    try tx.regenerate("p", stamp())
    try tx.setGoal(program: "p", plan: "Row:w2:s1", weight: 45, reps: 8, future: true, stamp())
    for name in ["Press", "Curl", "Row"] {
        try tx.logOutsideWorkout(program: "p", plan: RecordKey(name + ":w1:s1"),
                                 weight: 20, reps: 12, stamp("log" + name, 120))
    }
}

private func editBlock(_ tx: borrowing StoreCommand) throws -> ProgramEdit {
    try tx.programEdit("p", reviewing: tx.programLineup())
}

// Compare the visible schedule as well as all logs, including those hidden
// by a soft deletion. The peer replay reads only the original backup.
private func observeEdit(_ tx: borrowing StoreCommand) throws -> RecordValue {
    let full = try tx.trainingProgram("p"), p = full.program, progress = full.progress
    let days = progress.days.map { day -> RecordValue in
        let names = progress.exercises.filter { $0["dayId"].key == day.id }
            .sorted { $0["order"].number! < $1["order"].number! }.map { $0["name"] }
        return .array([day["name"], day["type"], day["notes"], .array(names)])
    }
    let plans = progress.plans.sorted { $0.id < $1.id }.map {
        RecordValue.array([$0["id"], $0["goalWeight"], $0["goalReps"], $0["override"]])
    }
    let logs = try tx.liveRows(.setLogs, program: "p").map {
        RecordValue.array([$0["setPlanId"], $0["actualWeight"], $0["actualReps"]])
    }
    return [
        "name": p["name"], "notes": p["notes"], "tags": p["tags"], "weeks": p["weeks"], "cycle": p["cycleWeeks"],
        "week": .integer(Int64(progress.currentWeek)), "done": .array(progress.completedWeeks.sorted().map { .integer(Int64($0)) }),
        "days": .array(days), "plans": .array(plans), "logs": .array(logs),
        "counts": try payload(tx, .exercises, "Press")["weekSetCounts"],
    ]
}

extension WorkoutStoreTests {
    func testProgramEditingWebReplayCycleOrderArchiveRestoreAndHistory() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { try seedEditor($0) }
        let input = try await store.exportPhoneBackup(in: .local, at: 160)
        let actual = try await store.command(in: .local) { tx in
            var observations = [try observeEdit(tx)]
            let history = try tx.liveRows(.setLogs, program: "p")
            let loggedPlan = try payload(tx, .setPlans, "Press:w1:s1")
            let goal = try payload(tx, .setPlans, "Row:w2:s1")
            var edit = try editBlock(tx)
            edit.name = "  Summer  "
            edit.notes = "Slow tempo\nKeep one in reserve."
            for tag in ["  Home\u{feff} gym  ", "HOME GYM", "   ", "Base"] { edit.addTag(tag) }
            edit.days[0].name = " Push "
            edit.days[0].notes = "Warm up"
            edit.days[0].type = .cardio
            edit.days[0].moveExercise("Curl", to: 0)
            edit.days.swapAt(0, 1)
            try tx.saveProgramEdit(edit, stamp("metadata", 200))
            observations.append(try observeEdit(tx))
            XCTAssertEqual(try tx.trainingProgram("p").progress.days.map(\.id), ["b", "a"])
            XCTAssertEqual(try tx.trainingProgram("p").day("a", week: 2).exercises.map(\.id), ["Curl", "Press"])
            XCTAssertEqual(try tx.programLineup().schedule.entry("p")?.tags, ["home gym", "base"])

            edit = try editBlock(tx)
            edit.length = .addCycles(2)
            try tx.saveProgramEdit(edit, stamp("cycles", 300))
            observations.append(try observeEdit(tx))
            XCTAssertEqual(try payload(tx, .exercises, "Press")["weekSetCounts"], ["2": 2, "4": 2, "6": 2])
            XCTAssertEqual(try payload(tx, .setPlans, "Row:w6:s1")["goalWeight"], 45)
            XCTAssertEqual(try payload(tx, .setPlans, "Press:w2:s1")["goalWeight"], 22)
            edit = try editBlock(tx)
            XCTAssertEqual(edit.cycle, 2)
            edit.length = .addCycles(1)
            try tx.saveProgramEdit(edit, stamp("repeat", 400))
            observations.append(try observeEdit(tx))
            edit = try editBlock(tx)
            XCTAssertEqual(edit.weeks, 8)
            edit.length = .weeks(9)
            try tx.saveProgramEdit(edit, stamp("week", 500))
            XCTAssertEqual(try payload(tx, .exercises, "Press")["weekSetCounts"]["9"], 2)
            observations.append(try observeEdit(tx))
            edit = try editBlock(tx)
            edit.length = .weeks(8)
            XCTAssertThrowsError(try tx.saveProgramEdit(edit, stamp("shrink", 600))) {
                XCTAssertEqual($0 as? ProgramScheduleError, .needsConfirmation)
            }
            try tx.saveProgramEdit(edit, confirmed: true, stamp("shrink", 600))
            observations.append(try observeEdit(tx))
            edit = try editBlock(tx)
            edit.days[1].archive("Press")
            XCTAssertEqual(edit.archivedExercises, 1)
            XCTAssertThrowsError(try tx.saveProgramEdit(edit, stamp()))
            try tx.saveProgramEdit(edit, confirmed: true, stamp("archive", 700))
            XCTAssertEqual(try tx.trainingProgram("p").progress.logs.count, 2)
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p"), history)
            observations.append(try observeEdit(tx))
            edit = try editBlock(tx)
            edit.days[1].restore("Press")
            try tx.saveProgramEdit(edit, stamp("restore", 800))
            observations.append(try observeEdit(tx))
            XCTAssertEqual(try payload(tx, .setPlans, "Press:w1:s1"), loggedPlan)
            XCTAssertEqual(try payload(tx, .setPlans, "Row:w2:s1"), goal)
            XCTAssertEqual(try payload(tx, .exercises, "Press")["custom"], "untouched")
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p"), history)
            return observations
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try observeEdit(tx), actual.last)
            XCTAssertEqual(try tx.trainingProgram("p").progress.completedWeeks, [1])
        }
        if let dir = ProcessInfo.processInfo.environment["PROGRAM_EDIT_REPLAY_DIR"] {
            let root = URL(fileURLWithPath: dir)
            try input.write(to: root.appendingPathComponent("input.json"))
            try RecordValue.array(actual).jsonData().write(to: root.appendingPathComponent("results.json"))
        }
    }

    func testProgramEditingWeekSelectionSkipRulesAndShorteningWithLoggedFutureWork() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedEditor(tx)
            var edit = try editBlock(tx)
            edit.length = .weeks(4)
            try tx.saveProgramEdit(edit, stamp("longer", 180))
        }
        let pin = try await store.command(in: .local) { tx in
            let full = try tx.trainingProgram("p")
            XCTAssertEqual(full.progress.currentWeek, 2)
            XCTAssertEqual(full.progress.completedWeeks, [1])
            for week in [-1, 0, 2, 5] { XCTAssertNil(WeekSelection(week, in: full)) }
            XCTAssertEqual(WeekSelection(1, in: full)?.week, 1)
            let selected = try XCTUnwrap(WeekSelection(4, in: full))
            XCTAssertTrue(selected.applies(to: full))
            XCTAssertEqual(full.progress.skipState(day: "a", week: 4), .unavailable)
            XCTAssertThrowsError(try tx.changeWorkoutSkip(.skip(program: "p", day: "a", week: 4),
                                                         reviewing: tx.programLineup(), stamp()))
            XCTAssertEqual(tx.snapshotRevision, tx.version - 1)
            try tx.startWorkout(program: "p", day: "b", week: selected.week, stamp("begin", 200))
            let snapshot = try tx.trainingSnapshot()
            XCTAssertEqual(snapshot.session?.week, 4)
            let plan = try XCTUnwrap(snapshot.workout?.next)
            XCTAssertEqual(plan["week"], 4)
            try tx.logSet(plan: plan.id, weight: 30, reps: 11, stamp("future", 300))
            try tx.finishWorkout(stamp("finish", 90_200))
            return selected
        }
        try await store.command(in: .local) { tx in
            let log = try payload(tx, .setLogs, "future")
            let key = try XCTUnwrap(log["setPlanId"].key)
            let old = try payload(tx, .setPlans, key)
            var edit = try editBlock(tx)
            edit.length = .weeks(2)
            try tx.saveProgramEdit(edit, confirmed: true, stamp("short", 90_300))
            let shorter = try tx.trainingProgram("p")
            XCTAssertFalse(pin.applies(to: shorter))
            XCTAssertFalse(shorter.progress.plans.contains { $0.id == key })
            XCTAssertEqual(try payload(tx, .setPlans, key), old)
            XCTAssertEqual(try payload(tx, .setLogs, "future"), log)
            edit = try editBlock(tx)
            edit.length = .weeks(4)
            try tx.saveProgramEdit(edit, stamp("long", 90_400))
            XCTAssertEqual(try tx.trainingProgram("p").day("b", week: 4).logs[key], log)
            XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 2)
        }
    }

    func testProgramEditingRollbackRetryPendingClockAndStaleSelection() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let changes = try await store.command(in: .local) { tx in
            try seedEditor(tx)
            let fractional = RecordValue.numeric(82_000.75)
            try tx.revise(.programs, payload(tx, .programs, "p"), stamp()) { $0["notes"] = "old" }
            for (kind, key) in [(RecordKind.programs, "p"), (.exercises, "Press"), (.days, "a")] {
                var row = try XCTUnwrap(payload(tx, kind, RecordKey(key)).fields)
                row["updatedAt"] = fractional
                try tx.write(kind, .object(row))
            }
            var edit = try editBlock(tx)
            edit.name = "Edited"
            edit.days[0].archive("Press")
            edit.days[0].notes = "Saved"
            edit.length = .weeks(3)
            return edit
        }
        let before = try await store.exportPhoneBackup(in: .local, at: 200)
        do {
            try await store.command(in: .local) { tx in
                try tx.saveProgramEdit(changes, confirmed: true, stamp("change", 300))
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        let rolledBack = try await store.exportPhoneBackup(in: .local, at: 200)
        XCTAssertEqual(rolledBack, before)
        try await store.command(in: .local) { tx in
            try tx.saveProgramEdit(changes, confirmed: true, stamp("change", 400))
            for (kind, key) in [(RecordKind.programs, "p"), (.exercises, "Press"), (.days, "a")] {
                XCTAssertEqual(try payload(tx, kind, RecordKey(key))["updatedAt"], 82_001)
                XCTAssertEqual(try tx.record(kind, id: key)?.pending, tx.version)
            }
            XCTAssertEqual(try payload(tx, .exercises, "Press")["deletedAt"], 400)
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.saveProgramEdit(changes, confirmed: true, stamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .stale)
            }
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.saveProgramEdit(changes, confirmed: true, stamp())) {
                XCTAssertEqual($0 as? StoreError, .wrongSpace)
            }
            XCTAssertEqual(try editBlock(tx).name, "Edited")
        }
    }

    func testProgramEditingDisplacementRemovalRestoreAndInvalidTargets() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedEditor(tx)
            for id in ["current", "next"] {
                _ = try tx.createProgram(name: "Run", weeks: 1, type: .cardio, stamp(id))
            }
            try tx.activate("current", stamp())
            try tx.changeProgram("next", action: .queue, reviewing: tx.programLineup(), stamp())
            var edit = try editBlock(tx)
            edit.type = .cardio
            edit.days[0].removed = true
            XCTAssertEqual(edit.displaced.map(\.id), ["current", "next"])
            XCTAssertThrowsError(try tx.saveProgramEdit(edit, stamp()))
            try tx.saveProgramEdit(edit, confirmed: true, stamp("change", 200))
            XCTAssertEqual(try tx.programSchedule().current(.cardio)?.id, "p")
            XCTAssertEqual(try tx.programSchedule().entry("next")?.status, .inactive)
            XCTAssertEqual(try tx.trainingProgram("p").progress.days.map(\.id), ["b"])
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").count, 3)
            edit = try editBlock(tx)
            let index = try XCTUnwrap(edit.days.firstIndex { $0.id == "a" })
            edit.days[index].removed = false
            edit.days[index].moveExercise("Curl", to: 0)
            edit.addDay()
            edit.days[2].name = "Finisher"
            try tx.saveProgramEdit(edit, stamp("c", 300))
            XCTAssertEqual(try tx.trainingProgram("p").progress.days.map(\.id), ["a", "b", "c"])
            XCTAssertEqual(try tx.trainingProgram("p").progress.logs.count, 3)
            XCTAssertEqual(try payload(tx, .days, "c")["type"], "cardio")
            edit = try editBlock(tx)
            edit.days.append(edit.days[0])
            XCTAssertThrowsError(try tx.saveProgramEdit(edit, confirmed: true, stamp()))
            edit = try editBlock(tx)
            edit.days.removeLast()
            XCTAssertThrowsError(try tx.saveProgramEdit(edit, confirmed: true, stamp()))
            try tx.changeProgram("p", action: .end, reviewing: tx.programLineup(), confirmed: true, stamp())
            XCTAssertThrowsError(try editBlock(tx))
            XCTAssertThrowsError(try tx.programEdit(SlotID.oneOffs, reviewing: tx.programLineup()))
        }
    }

    func testProgramEditingRemovedDayReturnsToItsPositionAfterReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try seedEditor(tx)
            var edit = try editBlock(tx)
            edit.addDay()
            edit.days[2].removed = true
            XCTAssertFalse(edit.hasChanges)
            edit.days.swapAt(0, 1)
            try tx.saveProgramEdit(edit, stamp("reorder", 200))
            let untouched = try payload(tx, .days, "a")
            edit = try editBlock(tx)
            XCTAssertEqual(edit.days[0].id, "b")
            edit.days[0].removed = true
            try tx.saveProgramEdit(edit, confirmed: true, stamp("remove", 300))
            XCTAssertEqual(try payload(tx, .days, "a"), untouched)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            var edit = try editBlock(tx)
            let index = try XCTUnwrap(edit.days.firstIndex { $0.id == "b" })
            XCTAssertTrue(edit.days[index].wasRemoved)
            edit.days[index].removed = false
            try tx.saveProgramEdit(edit, stamp("restore", 400))
            let full = try tx.trainingProgram("p")
            XCTAssertEqual(full.progress.days.map(\.id), ["b", "a"])
            XCTAssertEqual(full.progress.logs.count, 3)
            XCTAssertEqual(full.progress.completedWeeks, [1])
        }
    }

    func testProgramEditingRefusesAnActiveWorkoutEvenWithConfirmation() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let pending = try await store.command(in: .local) { tx in
            try seedEditor(tx)
            var edit = try editBlock(tx)
            edit.days[0].removed = true
            try tx.startWorkout(program: "p", day: "a", week: 2, stamp("session", 160))
            return edit
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try editBlock(tx)) {
                XCTAssertEqual($0 as? ProgramScheduleError, .activeWorkout)
            }
            XCTAssertThrowsError(try tx.saveProgramEdit(pending, confirmed: true, stamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .activeWorkout)
            }
            XCTAssertEqual(try tx.trainingSnapshot().session?.week, 2)
            XCTAssertEqual(try tx.trainingProgram("p").progress.days.count, 2)
        }
    }

    func testProgramEditingDoesNotAttachImportedHistoryToNewDaysOrWeeks() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedEditor(tx)
            try tx.write(.workouts, ["id": "old", "programId": "p", "dayId": "missing",
                "week": 1, "startedAt": 100, "endedAt": 120, "activeMs": 20, "updatedAt": 130])
            for key in ["Press:w3:s1", "taken"] {
                try tx.write(.setLogs, ["id": .string("log-" + key), "setPlanId": .string(key),
                    "programId": "p", "exerciseId": "Row", "week": 1, "done": true, "actualWeight": 99,
                    "date": 130, "updatedAt": 130])
            }
        }
        let before = try await store.exportPhoneBackup(in: .local, at: 200)
        for key in ["missing", "taken"] {
            do {
                try await store.command(in: .local) { tx in
                    var edit = try editBlock(tx)
                    edit.name = "Should roll back"
                    if key == "missing" {
                        edit.addDay()
                        edit.days[2].name = "New"
                    } else {
                        edit.length = .weeks(3)
                    }
                    try tx.saveProgramEdit(edit, stamp(key, 200))
                }
                XCTFail("A reference to \(key) was still in use")
            } catch StoreError.invalidRecord {}
            let after = try await store.exportPhoneBackup(in: .local, at: 200)
            XCTAssertEqual(after, before)
        }
        try await store.command(in: .local) { tx in
            let logs = try tx.liveRows(.setLogs, program: "p")
            var edit = try editBlock(tx)
            edit.length = .weeks(3)
            try tx.saveProgramEdit(edit, stamp("safe", 300))
            XCTAssertEqual(try payload(tx, .setPlans, "safe")["exerciseId"], "Press")
            XCTAssertNil(try tx.record(.setPlans, id: "Press:w3:s1"))
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p"), logs)
            XCTAssertTrue(try tx.trainingProgram("p").day("a", week: 3).logs.isEmpty)
        }
    }

    func testProgramEditingCombinedChangesAdvanceOnceAndRespectTheBackupWindow() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let ceiling = 1000 + BackupRules.maxAhead
        try await store.command(in: .local) { tx in
            try seedEditor(tx)
            for (kind, key) in [(RecordKind.programs, "p"), (.exercises, "Press")] {
                var fields = try XCTUnwrap(payload(tx, kind, RecordKey(key)).fields)
                fields["updatedAt"] = .numeric(Double(ceiling) - 0.5)
                try tx.write(kind, .object(fields))
            }
            var edit = try editBlock(tx)
            edit.name = "Combined"
            edit.type = .cardio
            edit.length = .weeks(3)
            edit.days[0].moveExercise("Curl", to: 0)
            try tx.saveProgramEdit(edit, stamp("combine", 1000))
            XCTAssertEqual(try payload(tx, .programs, "p")["updatedAt"].number, Double(ceiling))
            let press = try payload(tx, .exercises, "Press")
            XCTAssertEqual(press["updatedAt"].number, Double(ceiling))
            XCTAssertEqual(press["order"], 1)
            XCTAssertEqual(press["weekSetCounts"]["3"], 2)
        }
        let before = try await store.exportPhoneBackup(in: .local, at: 1000)
        do {
            try await store.command(in: .local) { tx in
                var edit = try editBlock(tx)
                edit.notes = "Too far ahead"
                edit.days[1].notes = "Rollback"
                try tx.saveProgramEdit(edit, stamp("limit", 1000))
            }
            XCTFail("A write that cannot round-trip must fail")
        } catch PhoneBackupError.rowsWouldBeSkipped(let skipped) {
            XCTAssertGreaterThan(skipped["future"].int ?? 0, 0)
        }
        let after = try await store.exportPhoneBackup(in: .local, at: 1000)
        XCTAssertEqual(after, before)
    }

    func testProgramEditingReopeningACycleRetainsItsCustomSetCount() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedEditor(tx)
            var edit = try editBlock(tx)
            edit.length = .addCycles(1)
            try tx.saveProgramEdit(edit, stamp("first", 200))
            try tx.revise(.exercises, payload(tx, .exercises, "Press"), stamp("custom", 300)) {
                $0["weekSetCounts"] = ["2": 2, "4": 3]
            }
            try tx.regenerate("p", stamp("custom-goals", 300))
            edit = try editBlock(tx)
            edit.length = .weeks(2)
            try tx.saveProgramEdit(edit, confirmed: true, stamp("shorter", 400))
            edit = try editBlock(tx)
            edit.length = .addCycles(1)
            try tx.saveProgramEdit(edit, stamp("again", 500))
            XCTAssertEqual(try payload(tx, .exercises, "Press")["weekSetCounts"], ["2": 2, "4": 3])
            let plans = try tx.trainingProgram("p").progress.plans
            XCTAssertEqual(plans.filter { $0["exerciseId"] == "Press" && $0["week"] == 4 }.count, 3)
        }
    }

    func testProgramEditingLastWeekCanFinishWhileAnEarlierWeekIsOpen() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try seedEditor(tx)
            var edit = try editBlock(tx)
            edit.length = .weeks(3)
            try tx.saveProgramEdit(edit, stamp("extension", 200))
            let open = try tx.trainingProgram("p").progress
            XCTAssertFalse(open.finalWeekComplete)
            for plan in open.plans where plan["week"] == 3 {
                let key = try XCTUnwrap(plan.id.string)
                try tx.logOutsideWorkout(program: "p", plan: plan.id, weight: 20, reps: 10,
                                         stamp("log-" + key, 300))
            }
            let finished = try tx.trainingProgram("p").progress
            XCTAssertEqual(finished.currentWeek, 2)
            XCTAssertEqual(finished.completedWeeks, [1, 3])
            XCTAssertTrue(finished.finalWeekComplete)
            edit = try editBlock(tx)
            edit.length = .addCycles(1)
            try tx.saveProgramEdit(edit, stamp("cycle", 400))
            let extended = try tx.trainingProgram("p").progress
            XCTAssertEqual(extended.currentWeek, 2)
            XCTAssertEqual(extended.completedWeeks, [1, 3])
            XCTAssertFalse(extended.finalWeekComplete)
        }
    }

    func testProgramEditingBoundsTagsDraftAndEmptyWeeks() async throws {
        XCTAssertNil(ProgramLength.addCycles(Int.max).total(from: 1, cycle: 1))
        XCTAssertNil(ProgramLength.addCycles(0).total(from: 1, cycle: 1))
        XCTAssertNil(ProgramLength.weeks(105).total(from: 1, cycle: 1))
        XCTAssertNil(ProgramLength.weeks(0).total(from: 1, cycle: 1))
        XCTAssertEqual(ProgramLength.addCycles(51).total(from: 2, cycle: 2), 104)
        XCTAssertEqual(ProgramTags.clean([" A\u{200a} b ", "A b", "", "Á", "A\u{301}"]).count, 3)
        XCTAssertEqual(ProgramTags.clean((0...12).map(String.init)).count, 10)
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            _ = try tx.beginDraft(name: "Draft", from: .scratch(weeks: 1, type: .strength),
                                  reviewing: tx.programLineup(), stamp("p"))
            var edit = try editBlock(tx)
            edit.length = .weeks(0)
            XCTAssertThrowsError(try tx.saveProgramEdit(edit, confirmed: true, stamp()))
            edit.length = .weeks(104)
            edit.notes = String(repeating: "x", count: Limits.notes + 1)
            XCTAssertThrowsError(try tx.saveProgramEdit(edit, stamp()))
            edit.notes = "Target"
            edit.type = .mobility
            edit.addTag(String(repeating: "x", count: 31))
            edit.addTag("tag")
            edit.removeTag("tag")
            XCTAssertEqual(edit.tags.first?.units.count, 30)
            try tx.saveProgramEdit(edit, stamp("change", 200))
            let progress = try tx.trainingProgram("p").progress
            XCTAssertTrue(progress.completedWeeks.isEmpty)
            XCTAssertEqual(progress.currentWeek, 1)
            XCTAssertEqual(try tx.programLineup().drafts.first?["type"], "mobility")
            XCTAssertTrue(try tx.programLineup().schedule.entries.isEmpty)
        }
    }
}
