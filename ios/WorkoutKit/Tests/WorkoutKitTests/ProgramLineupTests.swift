import XCTest
import WorkoutDomain
@testable import WorkoutStore

private func addDay(_ tx: borrowing StoreCommand, program: RecordKey, day: String) throws {
    let id = try tx.addDay(program: program, name: day, stamp(day))
    try tx.addExercise(program: program, day: id, input: [
        "name": "Row", "metric": "weight_reps", "defaultSets": 1, "repRange": "8-12",
        "startWeight": 20, "restSeconds": 0,
        "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
    ], stamp(day + "-row"))
}

extension WorkoutStoreTests {
    func testLineupIndependentProgressSessionAndViewAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let first = try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "lb", "future": true, "updatedAt": 1])
            for (id, type) in [("m", ProgramType.mobility), ("s", .strength), ("c", .cardio)] {
                let key = try tx.createProgram(name: id, weeks: 3, type: type, stamp(id))
                try tx.activate(key, stamp())
            }
            try addDay(tx, program: "s", day: "Upper")
            try addDay(tx, program: "s", day: "Lower")
            try addDay(tx, program: "c", day: "Jog")
            try tx.setWorkoutListView(.combined, reviewing: tx.programLineup(), stamp())
            return try tx.trainingSnapshot()
        }
        XCTAssertEqual(first.currentPrograms.map(\.program.id), ["s", "c", "m"])
        XCTAssertEqual(first.program?.program.id, "s")
        XCTAssertEqual(first.currentPrograms[1].progress.days.first?["type"], "cardio")
        let review = try XCTUnwrap(first.lineup)
        try await store.command(in: .local) { tx in
            try tx.checkLineup(review)
            try tx.startWorkout(program: "c", day: "Jog", week: 1, stamp())
            try tx.logSet(plan: "Jog-row:w1:s1", weight: 21, reps: 10, stamp("c-log", 110))
        }
        let resumed = try WorkoutStore(url: url)
        try await resumed.command(in: .local) { tx in
            let running = try tx.trainingSnapshot()
            XCTAssertEqual(running.program?.program.id, "c")
            XCTAssertNil(running.lineup)
            let current = try tx.programLineup()
            XCTAssertThrowsError(try tx.changeProgram("s", action: .end, reviewing: current, confirmed: true, stamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .activeWorkout)
            }
            XCTAssertThrowsError(try tx.createProgram(name: "New", weeks: 2, stamp()))
            XCTAssertThrowsError(try tx.startWorkout(program: "s", day: "Upper", week: 1, stamp()))
            try tx.finishWorkout(stamp("c-work", 150))
            try tx.startWorkout(program: "s", day: "Upper", week: 1, stamp("start", 200))
            try tx.logSet(plan: "Upper-row:w1:s1", weight: 25, reps: 11, stamp("s-log", 220))
            try tx.finishWorkout(stamp("s-work", 250))
        }
        let latest = try WorkoutStore(url: url)
        try await latest.command(in: .local) { tx in
            let snapshot = try tx.trainingSnapshot()
            XCTAssertEqual(snapshot.lineup?.view, .combined)
            let programs = snapshot.currentPrograms.map(\.progress)
            XCTAssertEqual(programs.map(\.currentWeek), [1, 2, 1])
            XCTAssertEqual(programs.map { $0.nextDay(week: $0.currentWeek)?.id }, ["Lower", "Jog", nil])
            let settings = try XCTUnwrap(tx.record(.accountSettings, id: "settings"))
            let saved = try RecordValue(json: Data(settings.payload.utf8))
            XCTAssertEqual(saved["unit"], "lb")
            XCTAssertEqual(saved["future"], true)
            XCTAssertEqual(settings.pending, 1)
            XCTAssertThrowsError(try tx.changeProgram("c", action: .end, reviewing: review, confirmed: true, stamp())) {
                XCTAssertEqual($0 as? StoreError, .wrongSpace)
            }
        }
        let entries = try await latest.programFiles(in: .local)
        XCTAssertEqual(entries.filter(\.active).count, 3)
    }

    func testLineupDisplacementRollbackStaleReviewAndHandoff() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let original = try await store.command(in: .local) { tx in
            for id in ["a", "b", "c"] { try tx.write(.programs, block(id)) }
            try tx.activate("a", stamp())
            try tx.changeProgram("b", action: .queue, reviewing: tx.programLineup(), stamp())
            try tx.write(.setLogs, ["id": "history", "exerciseId": "archived", "programId": "a",
                                    "setPlanId": "old", "date": 1, "done": true, "week": 1, "updatedAt": 1])
            return try tx.programLineup()
        }
        XCTAssertEqual(try original.schedule.transition(.makeCurrent, for: "c").displaced.map(\.id), ["a", "b"])
        XCTAssertEqual(try original.schedule.transition(.makeCurrent, for: "b").displaced.map(\.id), ["a"])
        XCTAssertEqual(try original.schedule.transition(.queue, for: "c").displaced.map(\.id), ["b"])
        try await store.command(in: .local) { tx in
            for action in [ProgramAction.queue, .makeCurrent] {
                XCTAssertThrowsError(try tx.changeProgram("c", action: action, reviewing: original, stamp())) {
                    XCTAssertEqual($0 as? ProgramScheduleError, .needsConfirmation)
                }
            }
            try tx.db.execute("""
                CREATE TEMP TRIGGER abort_next BEFORE INSERT ON records WHEN NEW.kind='programStates' AND NEW.id='c'
                BEGIN SELECT RAISE(ABORT, 'failed activation'); END
                """)
        }
        do {
            _ = try await store.command(in: .local) { tx in
                try tx.changeProgram("c", action: .makeCurrent, reviewing: original, confirmed: true, stamp())
            }
            XCTFail("expected rollback")
        } catch StoreError.sqlite {}
        try await store.withWriter { try $0.execute("DROP TRIGGER abort_next") }
        let cancelled = Task {
            try await store.command(in: .local) { tx in
                try tx.changeProgram("c", action: .makeCurrent, reviewing: original, confirmed: true, stamp())
                XCTAssertEqual(try tx.activeProgramID(), "c")
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { try await cancelled.value; XCTFail("Expected cancellation before commit") }
        catch is CancellationError {}
        let queued = try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.programSchedule(), original.schedule)
            XCTAssertEqual(try tx.record(.programStates, id: "a")?.pending, 1)
            XCTAssertNil(try tx.record(.programStates, id: "c"))
            try tx.changeProgram("c", action: .queue, reviewing: original, confirmed: true, stamp())
            XCTAssertEqual(try tx.record(.programStates, id: "b")?.pending, 2)
            XCTAssertEqual(try tx.record(.programStates, id: "c")?.pending, 2)
            return try tx.programLineup()
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeProgram("a", action: .end, reviewing: original, confirmed: true, stamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .stale)
            }
            XCTAssertThrowsError(try tx.startWorkout(program: "b", day: "missing", week: 1, stamp()))
            let started = try tx.changeProgram("a", action: .end, reviewing: queued, confirmed: true, stamp("end", 400))
            XCTAssertEqual(started, "c")
            for id in ["a", "c"] { XCTAssertEqual(try tx.record(.programStates, id: id)?.pending, 3) }
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            XCTAssertEqual(try tx.activeProgramID(.strength), "c")
            XCTAssertEqual(try tx.programSchedule().entry("a")?.endedAt, 400)
            XCTAssertEqual(try tx.record(.setLogs, id: "history")?.pending, 1)
            XCTAssertThrowsError(try tx.addDay(program: "a", name: "Blocked", stamp()))
            try tx.changeProgram("a", action: .reopen, reviewing: tx.programLineup(), stamp("reopen", 500))
            XCTAssertEqual(try tx.programSchedule().entry("a")?.status, .inactive)
        }
        let other = try await store.switchShownSpace(owner: .anonymous, id: "other")
        try await store.command(in: other) { tx in
            XCTAssertTrue(try tx.programSchedule().entries.isEmpty)
            XCTAssertThrowsError(try tx.checkLineup(queued)) { XCTAssertEqual($0 as? StoreError, .wrongSpace) }
        }
        let back = try await store.switchShownSpace(owner: .anonymous, id: "local")
        try await store.command(in: back) { tx in
            XCTAssertThrowsError(try tx.checkLineup(queued)) { XCTAssertEqual($0 as? StoreError, .wrongSpace) }
            XCTAssertEqual(try tx.activeProgramID(.strength), "c")
        }
    }

    func testLineupConflictLosersStayInactiveAndLegacyEndReopens() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            for id in ["a", "b", "c", "d", "e"] { try tx.write(.programs, block(id)) }
            for id in ["a", "b"] {
                let key = RecordValue.string(id)
                try tx.write(.programStates, ["id": key, "programId": key, "status": "active", "updatedAt": 1])
            }
            for id in ["c", "d", "e"] {
                let key = RecordValue.string(id)
                try tx.write(.programStates, ["id": key, "programId": key, "status": "next",
                                              "after": id == "e" ? "a" : "b", "updatedAt": 1])
            }
            let review = try tx.programLineup()
            XCTAssertEqual(review.schedule.current.map(\.id), ["b"])
            XCTAssertEqual(review.schedule.next(after: "b")?.id, "d")
            try tx.changeProgram("d", action: .unqueue, reviewing: review, stamp())
            try tx.changeProgram("b", action: .end, reviewing: tx.programLineup(), confirmed: true, stamp())
            XCTAssertTrue(try tx.programSchedule().current.isEmpty)
            for id in ["a", "c", "d", "e"] {
                let stored = try XCTUnwrap(tx.record(.programStates, id: id))
                XCTAssertEqual(try RecordValue(json: Data(stored.payload.utf8))["status"], "inactive")
            }
            try tx.write(.programs, ["id": "old", "isTemplate": false, "weeks": 1,
                                     "updatedAt": 1, "endedAt": 2, "name": "Old"])
            try tx.changeProgram("old", action: .reopen, reviewing: tx.programLineup(), stamp())
            try addDay(tx, program: "old", day: "First")
            try tx.startWorkout(program: "old", day: "First", week: 1, stamp())
            try tx.finishWorkout(stamp("finish", 200), skippingOpen: true)
            XCTAssertEqual(try tx.trainingSnapshot().program?.progress.logs.count, 1)
        }
    }
}

extension WorkoutStoreTests {
    func testLineupOnlyStartsSupportedPlannedDays() async throws {
        for metric in ["time", "interval"] {
            let store = try WorkoutStore(url: temporaryStoreURL())
            try await store.command(in: .local) { tx in
                _ = try tx.createProgram(name: "P", weeks: 2, stamp("p"))
                try tx.activate("p", stamp())
                try addDay(tx, program: "p", day: "mixed")
                try addDay(tx, program: "p", day: "supported")
                var input = try XCTUnwrap(exercise.fields)
                input["metric"] = .string(metric)
                if metric == "interval" {
                    input["timer"] = ["repeat": 1, "restBetween": 0,
                                      "blocks": .array([["kind": "emom", "rounds": 3, "every": 30]])]
                }
                try tx.addExercise(program: "p", day: "mixed", input: .object(input), stamp("other"))
                XCTAssertThrowsError(try tx.setGoal(program: "p", plan: "other:w1:s1", weight: 10,
                                                    reps: 8, future: true, stamp()))
                XCTAssertThrowsError(try tx.startWorkout(program: "p", day: "mixed", week: 1, stamp()), metric)
                XCTAssertNil(try tx.session())
                // An unsupported plan in week two cannot block week one of the same day.
                input["id"] = "later"
                input["dayId"] = "supported"
                input["activeFromWeek"] = 2
                try tx.write(.exercises, .object(input))
                try tx.regenerate("p", stamp())
                let full = try tx.trainingProgram("p")
                XCTAssertFalse(full.day("supported", week: 2).supportsPhoneLogging)
                XCTAssertTrue(full.day("supported", week: 1).supportsPhoneLogging)
                try tx.startWorkout(program: "p", day: "supported", week: 1, stamp())
                try tx.logSet(plan: "supported-row:w1:s1", weight: 20, reps: 8, stamp("ok"))
                try tx.finishWorkout(stamp("finish", 150))
            }
        }
    }

    func testLineupMetricChangeWhileRunningRejectsLogsAndAllowsExit() async throws {
        for discard in [false, true] {
            let url = try temporaryStoreURL()
            let store = try WorkoutStore(url: url, initialSpace: home)
            let original = try await store.command(in: home) { tx in
                try tx.acceptRemote(.programs, data: block("p"))
                try tx.acceptRemote(.days, data: day("d", "p"))
                try tx.acceptRemote(.programStates, data: ["id": "p", "programId": "p", "status": "active", "updatedAt": 1])
                try tx.acceptRemote(.exercises, data: exercise)
                try tx.regenerate("p", stamp())
                for id in try tx.pendingKeys(.setPlans) { try tx.settle(.setPlans, key: id, pending: tx.version) }
                try tx.setCursor(.space, revision: 5, knownKinds: RecordSet.space.kinds)
                try tx.startWorkout(program: "p", day: "d", week: 1, stamp())
                return try XCTUnwrap(tx.trainingSnapshot().target)
            }
            var changed = try XCTUnwrap(exercise.fields)
            changed["metric"] = "time"
            changed["updatedAt"] = 150
            try await LoadTransport([
                .pull(5, [arrival(6, .exercises, .object(changed))]), .pull(6, []),
                .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(6, []),
            ]).run(store)
            let reopened = try WorkoutStore(url: url)
            let version = try await reopened.command(in: home) { tx in
                XCTAssertEqual(try payload(tx, .exercises, "e")["metric"], "time")
                return tx.version
            }
            for explicit in [true, false] {
                do {
                    try await reopened.command(in: home) { tx in
                        if explicit {
                            try tx.logSelectedSet(original, plan: "e:w1:s2", weight: 20, reps: 8, stamp("bad", 200))
                        } else {
                            try tx.logSet(plan: "e:w1:s1", weight: 20, reps: 8, stamp("bad-next", 200))
                        }
                    }
                    XCTFail("Accepted a weight and reps log after a metric change")
                } catch WorkoutInputError.unsupportedMetric {}
            }
            try await reopened.command(in: home) { tx in
                XCTAssertEqual(tx.version, version)
                XCTAssertNotEqual(try tx.trainingSnapshot().target, original)
                XCTAssertEqual(try tx.trainingSnapshot().target?.revision, original.revision)
                XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
                XCTAssertNil(try tx.session()?.undoSequence)
                XCTAssertThrowsError(try tx.quickSwap(original, exercise: "e", name: "Press", startWeight: 10, stamp()))
                XCTAssertThrowsError(try tx.swap(original, exercise: "e", name: "Press", startWeight: 10, stamp()))
                XCTAssertThrowsError(try tx.skipSet(target: original, plan: "e:w1:s1", stamp()))
                XCTAssertThrowsError(try tx.addWorkoutExercise(original, input: ["metric": "time"], stamp()))
                XCTAssertEqual(try payload(tx, .exercises, "e")["metric"], "time")
                XCTAssertTrue(try tx.pendingKeys(.exercises).isEmpty)
                if discard {
                    try tx.discardWorkout(original, stamp("exit", 250))
                } else {
                    try tx.finishWorkout(TrainingWrite(at: 250, ids: ExitIDs()), target: original, skippingOpen: true)
                }
            }
            let final = try WorkoutStore(url: url)
            try await final.command(in: home) { tx in
                XCTAssertNil(try tx.session())
                let logs = try tx.liveRows(.setLogs, program: "p")
                XCTAssertEqual(logs.count, discard ? 0 : 2)
                XCTAssertTrue(logs.allSatisfy { $0["done"] == false && !$0.has("actualWeight") && !$0.has("actualReps") })
            }
        }
    }

    func testLineupTidyUsesEffectiveStateIDAndLeavesDuplicatesAlone() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let review = try await store.command(in: .local) { tx in
            for id in ["a", "b"] { try tx.write(.programs, block(id)) }
            _ = try tx.createProgram(name: "C", weeks: 2, type: .cardio, stamp("c"))
            try tx.write(.programStates, ["id": "x", "programId": "a", "status": "active",
                                          "createdAt": 0, "updatedAt": 1, "future": true])
            try tx.write(.programStates, ["id": "b", "programId": "b", "status": "active", "updatedAt": 2])
            return try tx.programLineup()
        }
        try await store.command(in: .local) { tx in
            try tx.changeProgram("c", action: .makeCurrent, reviewing: review, stamp())
            XCTAssertNil(try tx.record(.programStates, id: "a"))
            XCTAssertEqual(try tx.record(.programStates, id: "x")?.pending, 2)
            XCTAssertEqual(try tx.record(.programStates, id: "b")?.pending, 1)
            XCTAssertEqual(try payload(tx, .programStates, "x"),
                           ["id": "x", "programId": "a", "status": "inactive", "createdAt": 0,
                            "updatedAt": 100, "future": true])
        }
        let stale = try await store.command(in: .local) { try $0.programLineup() }
        try await store.command(in: .local) { tx in
            // The last live UTF-16 key wins for each program, regardless of time.
            try tx.write(.programStates, ["id": "a", "programId": "a", "status": "ended", "updatedAt": 500])
            try tx.write(.programStates, ["id": "z", "programId": "a", "updatedAt": 501, "deletedAt": 501])
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeProgram("a", action: .queue, reviewing: stale, stamp())) {
                XCTAssertEqual($0 as? ProgramScheduleError, .stale)
            }
            try tx.changeProgram("a", action: .queue, reviewing: tx.programLineup(), stamp("queue", 600))
            XCTAssertEqual(try payload(tx, .programStates, "x")["after"], "b")
            XCTAssertEqual(try tx.record(.programStates, id: "a")?.pending, 3)
            XCTAssertEqual(try tx.record(.programStates, id: "z")?.pending, 3)
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let schedule = try tx.programSchedule()
            XCTAssertEqual(schedule.current.map(\.id), ["b", "c"])
            XCTAssertEqual(schedule.next(after: "b")?.id, "a")
        }
    }
}

private struct ExitIDs: IDSource {
    func nextID() -> String { UUID().uuidString }
}

extension WorkoutStoreTests {
    func testLineupCanonicalKeyCollisionCannotOverwriteUnrelatedRecords() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let foreign = try await store.command(in: .local) { tx in
            for id in ["a", "b", "c"] { try tx.write(.programs, block(id)) }
            try tx.write(.programStates, ["id": "b", "programId": "a", "status": "active", "updatedAt": 1])
            try tx.write(.programStates, ["id": "c", "deletedAt": 2, "updatedAt": 2])
            try tx.settle(.programStates, key: "c", pending: tx.version, refused: "keep")
            return try XCTUnwrap(tx.record(.programStates, id: "c"))
        }
        let review = try await store.command(in: .local) { try $0.programLineup() }
        do {
            try await store.command(in: .local) { tx in
                try tx.changeProgram("b", action: .makeCurrent, reviewing: review, confirmed: true, stamp("c"))
            }
            XCTFail("A colliding ID source must roll the displacement back")
        } catch StoreError.invalidRecord {}
        let fresh = try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.programSchedule(), review.schedule)
            XCTAssertEqual(try tx.record(.programStates, id: "b")?.pending, 1)
            try tx.changeProgram("b", action: .makeCurrent, reviewing: review, confirmed: true, stamp("fresh"))
            try tx.changeProgram("c", action: .queue, reviewing: tx.programLineup(), stamp("queue"))
            XCTAssertEqual(try payload(tx, .programStates, "b")["programId"], "a")
            XCTAssertEqual(try payload(tx, .programStates, "b")["status"], "inactive")
            XCTAssertEqual(try payload(tx, .programStates, "fresh")["programId"], "b")
            XCTAssertEqual(try payload(tx, .programStates, "queue")["after"], "b")
            XCTAssertEqual(try tx.record(.programStates, id: "c"), foreign)
            return try tx.programLineup()
        }
        let other = try await store.switchShownSpace(owner: .anonymous, id: "other")
        try await store.command(in: other) { tx in
            try tx.write(.programs, block("b"))
            try tx.activate("b", stamp())
            XCTAssertEqual(try payload(tx, .programStates, "b")["programId"], "b")
            XCTAssertThrowsError(try tx.changeProgram("b", action: .end, reviewing: fresh, confirmed: true, stamp()))
        }
        let back = try await store.switchShownSpace(owner: .anonymous, id: "local")
        try await store.command(in: back) { tx in
            XCTAssertEqual(try tx.programSchedule(), fresh.schedule)
            XCTAssertEqual(try tx.record(.programStates, id: "c"), foreign)
        }
    }
}
