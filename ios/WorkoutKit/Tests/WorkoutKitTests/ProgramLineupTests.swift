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
