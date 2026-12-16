import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private func named(_ preset: TimerPreset, _ name: String) -> TimerDraft {
    var draft = TimerDraft(preset)
    draft.name = name
    return draft
}

private extension WorkoutStore {
    func library(_ space: ShownSpace = .local) throws -> TimerLibrary {
        try command(in: space) { try $0.timerLibrary() }
    }

    @discardableResult
    func timer(_ action: TimerAction, _ at: Int64, id: String = "id", in space: ShownSpace = .local) throws -> TimerLibrary {
        try command(in: space) { tx in
            try tx.changeTimer(action, reviewing: tx.timerLibrary(), stamp(id, at))
        }
    }
}

extension WorkoutStoreTests {
    func testStandaloneTimerOwnershipStaleEditPendingVersionsAndUndo() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        let reader = try WorkoutStore(url: url)
        let first = try await store.timer(.save(named(.tabata, "  Bike ")), 100, in: home)
        let saved = try XCTUnwrap(first.editor)
        XCTAssertEqual(saved.name, "Bike")
        let initialVersion = try await store.command(in: home) { tx in
            try XCTUnwrap(tx.record(.timers, id: "id")?.pending)
        }
        let current = try await reader.library(home)
        var change = try XCTUnwrap(current.saved.first)
        change.name = "Spin"
        change.timer = TimerPreset.emom.timer
        try await reader.timer(.save(change), 110, in: home)
        try await store.command(in: home) { tx in
            for action: TimerAction in [.delete("id"), .save(saved), .start(saved, fromEditor: false)] {
                XCTAssertThrowsError(try tx.changeTimer(action, reviewing: first, stamp()))
            }
            XCTAssertThrowsError(try tx.changeTimer(.save(saved), reviewing: tx.timerLibrary(), stamp()))
            try tx.settle(.timers, id: "id", pending: initialVersion)
            let row = try XCTUnwrap(tx.record(.timers, id: "id"))
            XCTAssertGreaterThan(try XCTUnwrap(row.pending), initialVersion)
            XCTAssertEqual(try payload(tx, .timers, "id")["createdAt"], 100)
        }
        let deleted = try await store.timer(.delete("id"), 120, in: home)
        XCTAssertTrue(deleted.saved.isEmpty)
        let pending = try await store.command(in: home) { tx in
            XCTAssertEqual(try payload(tx, .timers, "id")["deletedAt"], 120)
            return try XCTUnwrap(tx.record(.timers, id: "id")?.pending)
        }
        let undone = try await store.command(in: home) { tx in
            try tx.changeTimer(.undoDelete, reviewing: deleted, stamp("undo", 130))
        }
        XCTAssertEqual(undone.saved.first?.name, "Spin")
        try await store.command(in: home) { tx in
            XCTAssertThrowsError(try tx.changeTimer(.undoDelete, reviewing: deleted, stamp()))
            let row = try payload(tx, .timers, "id")
            XCTAssertEqual(row["updatedAt"], 130)
            XCTAssertFalse(row.has("deletedAt"))
            XCTAssertGreaterThan(try XCTUnwrap(tx.record(.timers, id: "id")?.pending), pending)
        }
        let otherSpace = try await store.switchShownSpace(owner: home.owner, id: "second")
        let shared = try await store.library(otherSpace)
        XCTAssertEqual(shared.saved.first?.name, "Spin")
        let other = try await store.switchShownSpace(owner: .account("different"), id: home.id)
        let empty = try await store.library(other)
        XCTAssertTrue(empty.saved.isEmpty)
        try await store.timer(.save(named(.emom, "Spin")), 100, in: other)
        try await store.command(in: other) { tx in
            XCTAssertThrowsError(try tx.changeTimer(.delete("id"), reviewing: shared, stamp()))
            XCTAssertThrowsError(try tx.changeTimer(.save(saved), reviewing: tx.timerLibrary(), stamp()))
        }
        let back = try await store.switchShownSpace(owner: home.owner, id: home.id)
        try await store.command(in: back) { tx in
            XCTAssertThrowsError(try tx.changeTimer(.delete("id"), reviewing: undone, stamp()))
            XCTAssertEqual(try payload(tx, .timers, "id")["updatedAt"], 130)
        }
    }

    func testStandaloneTimerCountdownAndStaleRunAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let initial = try await store.library()
        XCTAssertEqual(initial.countdown, 5)
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "workoutView": "combined",
                                            "updatedAt": 20, "createdAt": 10, "future": ["a": 3]])
        }
        let updated = try await store.timer(.countdown(3), 25)
        XCTAssertEqual(updated.countdown, 3)
        let saved = try await store.timer(.save(named(.tabata, "Bike")), 30)
        let draft = try XCTUnwrap(saved.editor)
        let started = try await store.timer(.start(draft, fromEditor: true), 1000)
        let running = try XCTUnwrap(started.running)
        XCTAssertEqual(running.timeline.seconds, 233)
        XCTAssertEqual(running.clock.reading(running.timeline, at: 3999).phase.kind, "ready")
        let paused = try await store.timer(.run(.control(.pause)), 4100)
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeTimer(.run(.cancel), reviewing: started, stamp()))
            XCTAssertThrowsError(try tx.changeTimer(.delete("id"), reviewing: paused, stamp()))
            XCTAssertNil(try tx.activeSession())
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            let settings = try payload(tx, .accountSettings, "settings")
            XCTAssertEqual(settings["createdAt"], 10)
            XCTAssertEqual(settings["future"]["a"], 3)
            XCTAssertEqual(settings["unit"], "kg")
            XCTAssertEqual(settings["workoutView"], "combined")
            try tx.revise(.timers, payload(tx, .timers, "id"), stamp("edit", 4200)) { $0["name"] = "Other" }
        }
        let retry = try WorkoutStore(url: url)
        let after = try await retry.library()
        let resumed = try XCTUnwrap(after.running)
        XCTAssertTrue(resumed.clock.paused)
        XCTAssertEqual(resumed.title, "Bike")
        XCTAssertEqual(resumed.clock.reading(resumed.timeline, at: 64100).left, 20)
        try await retry.timer(.run(.control(.skip(index: 1))), 64100)
        try await retry.timer(.run(.control(.resume)), 65100)
        let finished = try await retry.timer(.run(.observeFinish), 300100)
        XCTAssertEqual(finished.running?.clock.reading(running.timeline, at: 500100).seconds, 255)
        let reopened = try WorkoutStore(url: url)
        let returned = try await reopened.timer(.run(.useResult), 700000)
        XCTAssertNil(returned.running)
        XCTAssertNil(returned.editor?.id)
        XCTAssertEqual(returned.editor?.name, "Bike")
        XCTAssertEqual(returned.saved.first?.name, "Other")
        try await reopened.command(in: .local) { tx in
            XCTAssertNil(try tx.resumedTimers())
            try tx.startOneOff(name: "Separate", stamp("day", 701000))
            XCTAssertEqual(try tx.trainingSnapshot().countdown, 3)
        }
        try await reopened.command(in: .local) { tx in
            let before = try tx.activeSession()
            XCTAssertThrowsError(try tx.changeTimer(.start(TimerDraft(.emom), fromEditor: true),
                                                   reviewing: tx.timerLibrary(), stamp()))
            XCTAssertEqual(try tx.activeSession(), before)
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
        }
    }

    func testStandaloneTimerRollbackCancellationRetryCollisionAndIsolation() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let draft = named(.amrap, "Circuit")
        let review = try await store.library()
        do {
            try await store.command(in: .local) { tx in
                try tx.changeTimer(.save(draft), reviewing: review, stamp("id", 100))
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        let saved = try await store.command(in: .local) { tx in
            XCTAssertTrue(try tx.pendingKeys(.timers).isEmpty)
            for action: TimerAction in [.countdown(4), .save(TimerDraft(.tabata)),
                                        .save(named(.emom, String(repeating: "a", count: 201)))] {
                XCTAssertThrowsError(try tx.changeTimer(action, reviewing: review, stamp()))
            }
            return try tx.changeTimer(.save(draft), reviewing: review, stamp("id", 100))
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeTimer(.save(draft), reviewing: saved, stamp("id", 110)))
        }
        let task = Task {
            try await store.command(in: .local) { tx in
                try tx.changeTimer(.delete("id"), reviewing: saved, stamp("delete", 120))
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do { try await task.value; XCTFail() } catch is CancellationError {}
        let started = try await store.timer(.start(draft, fromEditor: true), 1000)
        do {
            try await store.command(in: .local) { tx in
                try tx.changeTimer(.run(.control(.addRound)), reviewing: started, stamp("x", 7000))
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.resumedTimers()?.running?.clock.rounds, 0)
            try tx.changeTimer(.run(.control(.addRound)), reviewing: started, stamp("x", 7000))
        }
        let other = try await store.switchShownSpace(owner: .account("secret-free"), id: "other")
        let separate = try await store.library(other)
        XCTAssertNil(separate.running)
        XCTAssertTrue(separate.saved.isEmpty)
        let back = try await store.switchShownSpace(owner: .anonymous, id: "local")
        let active = try await store.library(back)
        XCTAssertEqual(active.running?.clock.rounds, 1)
        let cancelled = try await store.timer(.run(.cancel), 8000, in: back)
        XCTAssertNil(cancelled.running)
        XCTAssertEqual(cancelled.saved.first?.name, "Circuit")
    }

    func testStandaloneTimerConcurrentWorkoutAndUndoCannotOverwriteNewState() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let other = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            _ = try tx.createProgram(name: "Cardio", weeks: 1, stamp("p"))
            try tx.activate("p", stamp())
            try tx.addDay(program: "p", name: "Monday", stamp("d"))
            let input = PhoneMetric.interval.exerciseInput(name: "Intervals", sets: 1, range: "8-12",
                restSeconds: 90, unit: "kg", increment: nil, progression: "double_progression",
                startWeight: nil, repsPerSide: nil, lastSet: "", notes: "", timer: TimerPreset.emom.timer)
            try tx.addExercise(program: "p", day: "d", input: input, stamp("e"))
        }
        try await store.timer(.save(named(.emom, "Minute")), 200)
        let deleted = try await store.timer(.delete("id"), 300)
        try await other.command(in: .local) { tx in
            try tx.revise(.timers, payload(tx, .timers, "id"), stamp("external", 400)) {
                $0["deletedAt"] = nil
                $0["name"] = "Latest"
            }
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeTimer(.undoDelete, reviewing: deleted, stamp("undo", 500)))
            XCTAssertEqual(try tx.timerLibrary().saved.first?.name, "Latest")
        }
        let started = try await store.timer(.start(TimerDraft(.emom), fromEditor: false), 600)
        try await other.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.startWorkout(program: "p", day: "d", week: 1, stamp()))
            XCTAssertThrowsError(try tx.startOneOff(name: "Busy", stamp()))
            XCTAssertNil(try tx.activeSession())
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
            XCTAssertEqual(try tx.pendingKeys(.programs), ["p"])
            XCTAssertTrue(try tx.hasStandaloneRun)
        }
        try await store.command(in: .local) { tx in
            _ = try tx.changeTimer(.run(.cancel), reviewing: started, stamp("close", 700))
        }
        try await other.command(in: .local) { tx in
            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("workout", 800))
            XCTAssertNotNil(try tx.activeSession())
            XCTAssertNil(try tx.resumedTimers())
        }
    }

    func testStandaloneTimerUpgradeFromElevenAndRecovery() async throws {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        for (index, migrate) in Database.migrations.prefix(11).enumerated() {
            try migrate(db, .local)
            try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
        }
        let tx = StoreCommand(db: db, space: .local, version: 1, loading: nil, receiving: nil)
        try tx.write(.timers, ["id": "keep", "name": "Legacy", "timer": TimerPreset.emom.timer, "updatedAt": 40])
        try db.execute("CREATE TABLE standalone_runs (collision INTEGER)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 11)
        try db.execute("DROP TABLE standalone_runs")
        let store = try WorkoutStore(url: url)
        let backup = try Database(url: url.appendingPathExtension("v11.recovery"), readOnly: true)
        XCTAssertEqual(try backup.integer("SELECT max(version) FROM migrations"), 11)
        XCTAssertEqual(try backup.integer("SELECT count(*) FROM records"), 1)
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT max(version) FROM migrations"), 12)
            XCTAssertEqual(try tx.timerLibrary().saved.first?.name, "Legacy")
            XCTAssertEqual(try tx.pendingKeys(.timers), ["keep"])
            XCTAssertNil(try tx.resumedTimers())
        }
    }
}

extension WorkoutStoreTests {
    func testStandaloneTimerBackupAndWebReplay() async throws {
        let t: Int64 = 1_800_000_000_000
        let store = try WorkoutStore(url: temporaryStoreURL())
        let initial = try await store.library()
        XCTAssertEqual(initial.countdown, 5)
        try await store.timer(.countdown(3), t + 10)
        let bike = try await store.timer(.save(named(.tabata, " Bike ")), t + 20, id: "bike")
        try await store.timer(.save(named(.emom, "Minute")), t + 30, id: "minute")
        try await store.timer(.save(named(.amrap, "Rounds")), t + 40, id: "rounds")
        let hiit = try await store.timer(.save(named(.hiit, "HIIT")), t + 50, id: "hiit")
        var single = try XCTUnwrap(hiit.editor)
        single.name = "HIIT "
        var fields = try XCTUnwrap(single.timer.fields)
        fields["repeat"] = 1
        fields["restBetween"] = 30
        single.timer = .object(fields)
        try await store.timer(.save(single), t + 55)
        var edit = try XCTUnwrap(bike.editor)
        edit.name = "Spin"
        edit.timer = ["repeat": 1, "restBetween": 0,
                      "blocks": .array([["kind": "tabata", "work": 20, "rest": 10, "rounds": 2]])]
        try await store.timer(.save(edit), t + 60)
        let deletion = try await store.timer(.delete("bike"), t + 70)
        try await store.command(in: .local) { tx in
            _ = try tx.changeTimer(.undoDelete, reviewing: deletion, stamp("undo", t + 80))
        }
        let list = try await store.timer(.delete("minute"), t + 90)
        XCTAssertEqual(list.saved.map(\.name), ["Spin", "HIIT", "Rounds"])
        try await store.timer(.start(TimerDraft(.amrap), fromEditor: true), t + 95)
        let native = try await store.exportPhoneBackup(in: .local, at: t + 100)
        let dir = ProcessInfo.processInfo.environment["TIMER_REPLAY_DIR"].map { URL(fileURLWithPath: $0) }
        if let dir {
            let summaries = try list.saved.map { item -> [String: Any] in
                let timeline = try XCTUnwrap(IntervalTimer(item.timer))
                return ["name": item.name, "description": timeline.describe(item.timer), "seconds": timeline.seconds]
            }
            try JSONSerialization.data(withJSONObject: summaries).write(to: dir.appendingPathComponent("list.json"))
            try native.write(to: dir.appendingPathComponent("native.json"))
        }
        let data = try dir.map { try Data(contentsOf: $0.appendingPathComponent("web.json")) } ?? native
        let restored = try WorkoutStore(url: temporaryStoreURL())
        for expected in [5, 0] {
            let preview = try await restored.previewPhoneRestore(data, in: .local, includeAccount: true, now: t + 110)
            let count = try await restored.confirmPhoneRestore(preview, stamp("restore", t + 120))
            XCTAssertEqual(count, expected)
        }
        try await restored.command(in: .local) { tx in
            XCTAssertNil(try tx.resumedTimers())
            XCTAssertEqual(try tx.timerLibrary().countdown, 3)
            XCTAssertEqual(try tx.timerLibrary().saved.map(\.name), list.saved.map(\.name))
            XCTAssertEqual(try tx.pendingKeys(.timers).count, 4)
            XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["settings"])
            XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
        }
        let returned = try await restored.exportPhoneBackup(in: .local, at: t + 130)
        XCTAssertEqual(try RecordValue(json: returned)["account"], try RecordValue(json: data)["account"])
        if let dir { try returned.write(to: dir.appendingPathComponent("web-return.json")) }
    }
}

extension WorkoutStoreTests {
    func testStandaloneTimerRawTrialNameSurvivesFinishCancelAndRestart() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let draft = named(.emom, "Bike ")
        let start = try await store.timer(.start(draft, fromEditor: true), 100)
        XCTAssertEqual(start.running?.title, "Bike")
        XCTAssertEqual(start.running?.draft.name, "Bike ")
        let reopened = try WorkoutStore(url: url)
        let returned = try await reopened.timer(.run(.cancel), 200)
        XCTAssertEqual(returned.editor?.name, "Bike ")
        try await reopened.timer(.start(draft, fromEditor: true), 300)
        try await reopened.timer(.run(.observeFinish), 650000)
        let after = try WorkoutStore(url: url)
        let finished = try await after.timer(.run(.useResult), 680000)
        let raw = try XCTUnwrap(finished.editor)
        XCTAssertEqual(raw.name, "Bike ")
        let saved = try await after.timer(.save(raw), 690000)
        XCTAssertEqual(saved.saved.first?.name, "Bike")
        let blank = try await after.timer(.start(named(.emom, "   "), fromEditor: true), 700000)
        XCTAssertEqual(blank.running?.title, IntervalTimer(draft.timer)?.describe(draft.timer))
        XCTAssertEqual(blank.running?.draft.name, "   ")
    }
}

extension WorkoutStoreTests {
    func testStandaloneTimerRecoveryRechecksSourceAndRequiresExplicitRetry() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let other = try WorkoutStore(url: url)
        let saved = try await store.timer(.save(named(.emom, "Original")), 100)
        var draft = try XCTUnwrap(saved.editor)
        draft.name = "Bike "
        draft.timer = TimerPreset.hiit.timer
        let save = TimerAction.save(draft)
        let trial = TimerAction.start(draft, fromEditor: true)
        try await other.timer(.countdown(10), 200)
        let fresh = try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeTimer(save, reviewing: saved, stamp()))
            let current = try XCTUnwrap(tx.recoverTimerEditor(save, reviewing: saved))
            XCTAssertEqual(current.countdown, 10)
            XCTAssertEqual(current.editor?.name, "Bike ")
            XCTAssertEqual(current.editor?.id, "id")
            XCTAssertEqual(current.editor?.timer, TimerPreset.hiit.timer)
            XCTAssertEqual(current.saved.map(\.name), ["Original"])
            XCTAssertNil(try tx.recoverTimerEditor(.start(TimerDraft(.amrap), fromEditor: false), reviewing: saved))
            return current
        }
        try await other.timer(.delete("id"), 300)
        let copy = try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changeTimer(trial, reviewing: fresh, stamp()))
            let current = try XCTUnwrap(tx.recoverTimerEditor(trial, reviewing: fresh))
            XCTAssertTrue(current.saved.isEmpty)
            XCTAssertNil(current.running)
            XCTAssertNil(current.editor?.id)
            XCTAssertEqual(current.editor?.isCopy, true)
            XCTAssertEqual(current.editor?.name, "Bike ")
            XCTAssertEqual(try payload(tx, .timers, "id")["deletedAt"], 300)
            return try XCTUnwrap(current.editor)
        }
        try await store.timer(.start(copy, fromEditor: true), 400)
        let reopened = try WorkoutStore(url: url)
        let back = try await reopened.timer(.run(.cancel), 500)
        let recovered = try XCTUnwrap(back.editor)
        XCTAssertTrue(recovered.isCopy)
        do {
            try await reopened.command(in: .local) { tx in
                try tx.changeTimer(.save(recovered), reviewing: back, stamp("copy", 600))
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        try await reopened.command(in: .local) { tx in
            XCTAssertTrue(try tx.timerLibrary().saved.isEmpty)
            let retry = try tx.changeTimer(.save(recovered), reviewing: back, stamp("copy", 600))
            XCTAssertEqual(retry.saved.map(\.name), ["Bike"])
            XCTAssertEqual(retry.editor?.id, "copy")
            XCTAssertEqual(retry.editor?.isCopy, false)
            XCTAssertEqual(try payload(tx, .timers, "id")["deletedAt"], 300)
        }
    }

    func testStandaloneTimerRecoveryRejectsConflictingActivityScopesAndLostAuthority() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        let peer = try WorkoutStore(url: url)
        let review = try await store.library(home)
        let save = TimerAction.save(named(.hiit, "Mine"))
        try await peer.timer(.countdown(10), 120, in: home)
        let refreshed = try await store.command(in: home) { tx in
            try XCTUnwrap(tx.recoverTimerEditor(save, reviewing: review)?.editor)
        }
        try await peer.command(in: home) { tx in
            XCTAssertNil(try tx.recoverTimerEditor(save, reviewing: review))
        }
        try await peer.timer(.start(TimerDraft(.tabata), fromEditor: false), 150, in: home)
        try await store.command(in: home) { tx in
            XCTAssertNil(try tx.recoverTimerEditor(save, reviewing: review))
        }
        try await peer.timer(.run(.cancel), 160, in: home)
        try await peer.command(in: home) { tx in
            _ = try tx.startOneOff(name: "Busy", stamp())
        }
        try await store.command(in: home) { tx in
            XCTAssertNil(try tx.recoverTimerEditor(save, reviewing: review))
        }
        try await peer.command(in: home) { tx in try tx.setActiveSession(nil) }
        for (owner, id) in [(home.owner, "other"), (.account("lee"), home.id), (home.owner, home.id)] {
            let moved = try await store.switchShownSpace(owner: owner, id: id)
            try await store.command(in: moved) { tx in
                XCTAssertNil(try tx.recoverTimerEditor(save, reviewing: review))
                XCTAssertThrowsError(try tx.changeTimer(.save(refreshed), reviewing: tx.timerLibrary(), stamp()))
            }
        }
        let current = try await store.shownSpace()
        let latest = try await store.library(current)
        try await peer.timer(.countdown(3), 200, in: current)
        _ = try await peer.claimAccount()
        do {
            _ = try await store.command(in: current) { tx in
                try tx.recoverTimerEditor(save, reviewing: latest)
            }
            XCTFail()
        } catch ReplicationError.invalidated {}
    }
}
