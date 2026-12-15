import SQLite3
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

private typealias JSON = RecordValue
private let conflicts: [(RecordKind, JSON)] = [
    (.programs, ["id": "p", "updatedAt": 50, "deletedAt": 50]),
    (.days, ["id": "d", "updatedAt": 50, "deletedAt": 50]),
    (.programStates, ["id": "p", "programId": "p", "status": "ended", "updatedAt": 50, "endedAt": 50]),
]

private let second: RecordKey = "e:w2:s1"
private let manualGoal: JSON = [
    "id": "e:w2:s1", "programId": "p", "exerciseId": "e", "week": 2, "setNumber": 1,
    "goalWeight": 22, "goalReps": 12, "override": ["weight": 80, "reps": 5, "propagate": false], "updatedAt": 50,
]

// A real logged set raises the second week's goal from 20 to 22. Its
// pre-log plan is now in undo. Keep only the requested push candidates.
private func logged(_ store: WorkoutStore, staged: Bool, pending: RecordKind? = nil) async throws -> Int64 {
    try await store.command(in: home) { tx in
        _ = try tx.createProgram(name: "A", weeks: 2, stamp("p", 1))
        try tx.activate("p", stamp("active", 1))
        try tx.addDay(program: "p", name: "A", stamp("d", 1))
        var input = try XCTUnwrap(exercise.fields)
        input["defaultSets"] = 1
        try tx.addExercise(program: "p", day: "d", input: .object(input), stamp("e", 1))
        try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 10))
        if !staged { try tx.setCursor(.space, revision: 5, knownKinds: RecordSet.space.kinds) }
        for kind in RecordSet.space.kinds where kind != pending || kind == .setPlans {
            for id in try tx.pendingKeys(kind) { try tx.settle(kind, key: id, pending: tx.version) }
        }
    }
    return try await store.command(in: home) { tx in
        try tx.logSet(plan: "e:w1:s1", weight: 20, reps: 12, stamp("log", 20))
        XCTAssertEqual(try tx.pendingKeys(.setPlans), [second])
        for kind in [RecordKind.setPlans, .setLogs] where kind != pending {
            for id in try tx.pendingKeys(kind) { try tx.settle(kind, key: id, pending: tx.version) }
        }
        return try XCTUnwrap(tx.session()?.undoSequence)
    }
}

private func payload(_ tx: borrowing StoreCommand, _ kind: RecordKind, _ id: RecordKey) throws -> JSON {
    let row = try XCTUnwrap(tx.record(kind, key: id))
    return try JSON(json: Data(row.payload.utf8))
}

private func ordinary(_ store: WorkoutStore) async throws {
    try await store.command(in: home) { tx in
        try tx.acceptRemote(.programs, data: block("p"))
        try tx.acceptRemote(.days, data: day("d", "p"))
        try tx.setCursor(.space, revision: 5, knownKinds: RecordSet.space.kinds)
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryManualGoalInvalidatesUndoOnMergePullAndPushWinner() async throws {
        let incoming = arrival(6, .setPlans, manualGoal)
        let scripts: [[LoadTransport.Step]] = [
            [.pull(0, [incoming]), .pull(6, []), .pull(6, [])],
            [.pull(5, [incoming]), .pull(6, [])],
            [.push(.setPlans, ["e:w2:s1"], reply: [incoming]), .pull(5, [])],
        ]
        for (i, script) in scripts.enumerated() {
            let url = try temporaryStoreURL()
            let sequence: Int64
            do {
                let store = try WorkoutStore(url: url, initialSpace: home)
                sequence = try await logged(store, staged: i == 0, pending: i == 2 ? .setPlans : nil)
                try await LoadTransport(script).run(store)
            }
            let reopened = try WorkoutStore(url: url)
            try await reopened.command(in: home) { tx in
                XCTAssertNil(try tx.session()?.undoSequence)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
                try tx.undoLastSet(sequence: sequence, stamp("stale", 200))
                XCTAssertEqual(try payload(tx, .setPlans, second), manualGoal)
                XCTAssertNil(try tx.record(.setPlans, key: second)?.pending)
                XCTAssertNil(try tx.record(.setLogs, id: "log")?.deletedAt)
            }
        }
    }

    func testSpaceRecoveryStagedConflictsKeepWorkoutUsableThroughReopen() async throws {
        for (kind, data) in conflicts {
            let url = try temporaryStoreURL()
            do {
                let store = try WorkoutStore(url: url, initialSpace: home)
                _ = try await logged(store, staged: true, pending: .setLogs)
                let load = LoadTransport([.pull(0, [arrival(1, .programs, block("other")), arrival(2, kind, data)]), .pull(2, [])])
                do {
                    try await load.run(store)
                    XCTFail("Expected workout conflict")
                } catch ReplicationError.activeWorkoutConflict {}
            }
            let reopened = try WorkoutStore(url: url)
            try await reopened.command(in: home) { tx in
                XCTAssertEqual(tx.spaceAvailability, .localPrograms)
                XCTAssertEqual(try tx.cursor(.space)?.revision, 2)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 2)
                XCTAssertNil(try tx.record(.programs, id: "other"))
                XCTAssertEqual(try tx.pendingKeys(.setLogs), ["log"])
                let snapshot = try tx.trainingSnapshot()
                XCTAssertNotNil(snapshot.session?.undoSequence)
                try tx.finishWorkout(stamp("work", 1100), target: XCTUnwrap(snapshot.target))
            }
            try await LoadTransport([.pull(2, []), .push(.setLogs, ["log"]), .push(.workouts, ["work"]), .pull(2, [])]).run(reopened)
            try await reopened.command(in: home) { tx in
                XCTAssertEqual(tx.spaceAvailability, .ready)
                XCTAssertNil(try tx.session())
                XCTAssertEqual(try payload(tx, kind, data.id), data)
                XCTAssertNil(try tx.record(kind, key: data.id)?.pending)
                XCTAssertEqual(try tx.record(.setLogs, id: "log")?.dirty, false)
                XCTAssertEqual(try tx.record(.workouts, id: "work")?.dirty, false)
            }
        }
    }

    func testSpaceRecoveryInterruptedOrdinaryRoundRegeneratesOnEmptyRetry() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await ordinary(store)
            try await offline(store, [.pull(5, [arrival(6, .exercises, exercise)]), .offline(6)])
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.cursor(.space)?.revision, 6)
            XCTAssertNil(try tx.record(.setPlans, id: "e:w1:s1"))
        }
        try await LoadTransport([.pull(6, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(6, [])]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.trainingProgram("p").allPlans.count, 2)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryOrdinaryConflictsRollBackWholePageThenDiscardAndRetry() async throws {
        for (kind, data) in conflicts {
            let url = try temporaryStoreURL()
            let page = [arrival(6, .setPlans, manualGoal), arrival(7, kind, data)]
            do {
                let store = try WorkoutStore(url: url, initialSpace: home)
                _ = try await logged(store, staged: false)
                do {
                    try await LoadTransport([.pull(5, page)]).run(store)
                    XCTFail("Expected a recoverable conflict")
                } catch ReplicationError.activeWorkoutConflict {}
            }
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.cursor(.space)?.revision, 5)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_regeneration"), 0)
                XCTAssertFalse(try payload(tx, .setPlans, second).has("override"))
                XCTAssertNotNil(try tx.session()?.undoSequence)
                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                try tx.discardWorkout(target, stamp("discard", 1100))
                XCTAssertNil(try tx.session())
            }
            try await LoadTransport([
                .push(.setPlans, ["e:w2:s1"]), .push(.setLogs, ["log"]), .pull(5, page), .pull(7, []),
            ]).run(store)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.cursor(.space)?.revision, 7)
                XCTAssertEqual(try payload(tx, kind, data.id), data)
                XCTAssertNil(try tx.record(kind, key: data.id)?.pending)
                XCTAssertEqual(try tx.record(.setLogs, id: "log")?.deletedAt, 1100)
                XCTAssertNil(try tx.trainingSnapshot().session)
            }
        }
    }

    func testSpaceRecoveryPushConflictKeepsWinnerAndAcknowledgementPendingUntilFinish() async throws {
        let url = try temporaryStoreURL()
        let deletion: JSON = ["id": "p", "deletedAt": 50, "updatedAt": 50]
        let response = LoadTransport.Step.push(.programs, ["other", "p"], reply: [arrival(6, .programs, deletion)])
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            _ = try await logged(store, staged: false, pending: .programs)
            try await store.command(in: home) { tx in try tx.write(.programs, block("other")) }
            do {
                try await LoadTransport([response]).run(store)
                XCTFail("Unexpected settlement")
            } catch ReplicationError.activeWorkoutConflict {}
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.pendingKeys(.programs), ["other", "p"])
            XCTAssertNil(try tx.record(.programs, id: "p")?.deletedAt)
            XCTAssertNotNil(try tx.trainingSnapshot().session)
            try tx.finishWorkout(stamp("work", 1100))
        }
        try await LoadTransport([response, .push(.workouts, ["work"]), .pull(5, [])]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try payload(tx, .programs, "p"), deletion)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
            XCTAssertNotNil(try tx.record(.workouts, id: "work"))
        }
    }

    func testSpaceRecoveryLogReplacementInvalidatesUndoButUnrelatedChangesDoNot() async throws {
        for changeLog in [false, true] {
            let url = try temporaryStoreURL()
            let store = try WorkoutStore(url: url, initialSpace: home)
            let sequence = try await logged(store, staged: false)
            let changed = try await store.command(in: home) { tx -> JSON in
                var fields = try XCTUnwrap(payload(tx, .setLogs, "log").fields)
                fields["actualWeight"] = 30
                fields["updatedAt"] = 100
                return .object(fields)
            }
            let remote = changeLog ? arrival(6, .setLogs, changed) : arrival(6, .programs, block("unrelated"))
            // Even a later transport failure cannot separate undo invalidation
            // from the committed row, cursor and regeneration work.
            try await offline(store, [.pull(5, [remote]), .offline(6)])
            let reopened = try WorkoutStore(url: url)
            try await reopened.command(in: home) { tx in
                XCTAssertEqual(try tx.cursor(.space)?.revision, 6)
                XCTAssertEqual(try tx.session()?.undoSequence, changeLog ? nil : sequence)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), changeLog ? 0 : 1)
                try tx.undoLastSet(sequence: sequence, stamp("undo", 500))
                if changeLog {
                    XCTAssertEqual(try payload(tx, .setLogs, "log"), changed)
                    XCTAssertTrue(try tx.pendingKeys(.setLogs).isEmpty)
                } else {
                    XCTAssertEqual(try tx.record(.setLogs, id: "log")?.deletedAt, 500)
                    XCTAssertEqual(try payload(tx, .setPlans, second)["goalWeight"], 20)
                }
            }
        }
    }

    func testSpaceRecoveryStaleUndoRechecksSameTimePlanAndLegacyUndoAtTap() async throws {
        for legacy in [false, true] {
            let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: home)
            let sequence = try await logged(store, staged: false)
            try await store.command(in: home) { tx in
                if legacy {
                    let data = try XCTUnwrap(tx.db.first("SELECT data FROM undo") { $0.blob(0) })
                    var fields = try XCTUnwrap(JSON(json: data).fields)
                    fields["after"] = nil
                    try tx.db.execute("UPDATE undo SET data = ?", [.blob(try JSON.object(fields).jsonData())])
                }
                var altered = try XCTUnwrap(manualGoal.fields)
                altered["updatedAt"] = 20
                let newer = JSON.object(altered)
                try tx.acceptRemote(.setPlans, data: newer)
                try tx.undoLastSet(sequence: sequence, stamp("stale", 200))
                XCTAssertNil(try tx.session()?.undoSequence)
                XCTAssertEqual(try payload(tx, .setPlans, second), newer)
                XCTAssertFalse(try tx.hasPendingSpaceRows())
            }
        }
    }
}

private func queued(_ tx: borrowing StoreCommand) throws -> [RecordKey] {
    try tx.db.rows("""
        SELECT program_id, typeof(program_id) FROM sync_regeneration WHERE owner = ? AND space = ?
        """, tx.space.bindings) { try $0.recordKey() }.sorted()
}

extension WorkoutStoreTests {
    func testSpaceRecoveryPushWinnerQueuesWorkAndLaterManualPlanArrivesBeforeDrain() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await ordinary(store)
            try await store.command(in: home) { tx in
                try tx.revise(.exercises, exercise, stamp("old", 2)) { $0["defaultSets"] = 1 }
            }
            try await offline(store, [.push(.exercises, ["e"], reply: [arrival(6, .exercises, exercise)]), .offline(5)])
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try queued(tx), ["p"])
            XCTAssertEqual(try payload(tx, .exercises, "e"), exercise)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
            XCTAssertEqual(try tx.cursor(.space)?.revision, 5)
        }
        let remote = LoadTransport([
            .pull(5, [arrival(6, .exercises, exercise), arrival(7, .setPlans, manual)]), .pull(7, []),
            .push(.setPlans, ["e:w1:s2"]), .pull(7, []),
        ]) { step, _ in
            try await store.command(in: home) { tx in
                if step <= 1 {
                    XCTAssertEqual(try queued(tx), ["p"])
                    XCTAssertNil(try tx.record(.setPlans, id: "e:w1:s2"))
                    XCTAssertTrue(try tx.pendingKeys(.setPlans).isEmpty)
                } else {
                    XCTAssertTrue(try queued(tx).isEmpty)
                    XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s1"), manual)
                    XCTAssertNil(try tx.record(.setPlans, id: "e:w1:s1")?.pending)
                }
            }
        }
        try await remote.run(store)
    }

    func testSpaceRecoveryScopeChangesNeverDrainAnotherOwnersOrSpacesWork() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        try await ordinary(store)
        let stale = LoadTransport([.pull(5, [arrival(6, .exercises, exercise)]), .pull(6, [])]) { index, _ in
            guard index == 1 else { return }
            _ = try await store.switchShownSpace(owner: .account("other"), id: home.id)
        }
        do {
            try await stale.run(store)
            XCTFail("Stale terminal response drained work")
        } catch ReplicationError.invalidated {}
        let other = try await store.shownSpace()
        let studio = try await store.switchShownSpace(owner: home.owner, id: "studio")
        for scope in [studio, other] {
            let shown = try await store.switchShownSpace(owner: scope.owner, id: scope.id)
            try await store.command(in: shown) { tx in
                try tx.acceptRemote(.programs, data: block("p"))
                try tx.acceptRemote(.days, data: day("d", "p"))
                try tx.acceptRemote(.exercises, data: exercise)
                try tx.setCursor(.space, revision: 6, knownKinds: RecordSet.space.kinds)
                XCTAssertTrue(try queued(tx).isEmpty)
            }
            try await LoadTransport([.pull(6, [])], in: shown).run(store)
            try await store.command(in: shown) { tx in
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_regeneration"), 1)
                XCTAssertNil(try tx.record(.setPlans, id: "e:w1:s1"))
            }
        }
        let returned = try await store.switchShownSpace(owner: home.owner, id: home.id)
        try await LoadTransport([.pull(6, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(6, [])],
                                in: returned).run(store)
        try await store.command(in: returned) { tx in
            XCTAssertTrue(try queued(tx).isEmpty)
            XCTAssertEqual(try tx.trainingProgram("p").allPlans.count, 2)
        }
    }

    func testSpaceRecoveryRegenerationAndCleanupRollBackOnAbortAndCancellation() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await ordinary(store)
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER stop_drain AFTER DELETE ON sync_regeneration
                    WHEN (SELECT count(*) FROM records WHERE kind = 'setPlans' AND pending IS NOT NULL) = 2
                    BEGIN SELECT RAISE(ABORT, 'drain'); END
                    """)
            }
            do {
                try await LoadTransport([.pull(5, [arrival(6, .exercises, exercise)]), .pull(6, [])]).run(store)
                XCTFail("Partial drain committed")
            } catch StoreError.sqlite(_, _, let reason) { XCTAssertEqual(reason, "drain") }
        }
        #if DEBUG
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try queued(tx), ["p"])
                XCTAssertTrue(try tx.trainingProgram("p").allPlans.isEmpty)
            }
            let task = Task {
                await store.withWriter { db in
                    _ = sqlite3_update_hook(db.testHandle, { _, op, _, table, _ in
                        if op == SQLITE_DELETE, let table, String(cString: table) == "sync_regeneration" {
                            withUnsafeCurrentTask { $0?.cancel() }
                        }
                    }, nil)
                }
                try await LoadTransport([.pull(6, [])]).run(store)
            }
            do {
                try await task.value
                XCTFail("Cancellation did not roll back regeneration")
            } catch is CancellationError {}
        }
        #endif
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.cursor(.space)?.revision, 6)
            XCTAssertEqual(try queued(tx), ["p"])
            XCTAssertTrue(try tx.trainingProgram("p").allPlans.isEmpty)
        }
        try await LoadTransport([.pull(6, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(6, [])]).run(store)
        try await LoadTransport([.pull(6, [])]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertTrue(try queued(tx).isEmpty)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
        }
    }

    func testSpaceRecoveryExplicitWritableSubsetDefersPlansAndClientOmitsReplies() async throws {
        let client = Set(RecordSet.space.kinds.filter(\.clientWritable))
        XCTAssertTrue(client.contains(.setPlans))
        XCTAssertFalse(client.contains(.noteReplies))
        for initial in [false, true] {
            let url = try temporaryStoreURL()
            do {
                let store = try WorkoutStore(url: url, initialSpace: home)
                let steps: [LoadTransport.Step]
                if initial {
                    steps = [.pull(0, pages[0]), .pull(3, []), .pull(3, [])]
                } else {
                    try await ordinary(store)
                    steps = [.pull(5, [arrival(6, .exercises, exercise)]), .pull(6, [])]
                }
                try await LoadTransport(steps).run(store, writable: [.setLogs])
                try await store.command(in: home) { tx in
                    XCTAssertEqual(try queued(tx), ["p"])
                    XCTAssertTrue(try tx.trainingProgram("p").allPlans.isEmpty)
                    XCTAssertFalse(try tx.hasPendingSpaceRows())
                    try tx.write(.noteReplies, ["id": "r", "programId": "p", "exerciseId": "e",
                                                "week": 1, "updatedAt": 1, "text": "trainer only"])
                }
            }
            let store = try WorkoutStore(url: url)
            // The web kind filter drops the reply and resets the cursor. Only
            // the two derived goals are sent after the authorized pull.
            try await LoadTransport([.pull(0, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(0, [])])
                .run(store, writable: client)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.trainingProgram("p").allPlans.count, 2)
                XCTAssertTrue(try queued(tx).isEmpty)
                XCTAssertNil(try tx.record(.noteReplies, id: "r"))
            }
        }
    }

    func testSpaceRecoveryVersionThreeUpgradeBackfillsOnlyLoadedSpacesAndIsRetryable() async throws {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        for (index, step) in Database.migrations.prefix(3).enumerated() {
            try step(db, home)
            try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
        }
        try db.enableWAL()
        let p = try block("p").jsonData()
        for scope in [home, ShownSpace(owner: home.owner, id: "unloaded"), .local] {
            try db.execute("""
                INSERT INTO records(owner,record_set,space,kind,id,payload,updated_at,program_id)
                VALUES (?,'space',?,'programs','p',?,10,'p')
                """, scope.bindings + [.text(String(decoding: p, as: UTF8.self))])
            if scope.id != "unloaded" {
                try db.execute("""
                    INSERT INTO cursors(owner,record_set,space,revision,known_kinds) VALUES (?,'space',?,9,'[]')
                    """, scope.bindings)
            }
        }
        try db.execute("CREATE TABLE sync_regeneration(sentinel INTEGER)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 3)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 3)
        try db.execute("DROP TABLE sync_regeneration")
        let store = try WorkoutStore(url: url)
        let copy = try Database(url: url.appendingPathExtension("v3.recovery"), readOnly: true)
        XCTAssertEqual(try copy.integer("SELECT max(version) FROM migrations"), 3)
        XCTAssertEqual(try copy.integer("SELECT count(*) FROM records"), 3)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT max(version) FROM migrations"), 4)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_regeneration"), 1)
            XCTAssertEqual(try queued(tx), ["p"])
            XCTAssertEqual(try tx.cursor(.space)?.revision, 9)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryInvalidationFailureRollsBackSiblingQueueUndoAndCursor() async throws {
        let url = try temporaryStoreURL()
        let page = [arrival(6, .programs, block("other")), arrival(7, .setPlans, manualGoal)]
        let sequence: Int64
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            sequence = try await logged(store, staged: false)
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER fail_invalidation BEFORE INSERT ON active_session
                    WHEN NOT EXISTS (SELECT 1 FROM undo)
                         AND EXISTS (SELECT 1 FROM sync_regeneration WHERE program_id = 'other')
                         AND EXISTS (SELECT 1 FROM cursors WHERE revision = 7)
                    BEGIN SELECT RAISE(ABORT, 'invalidate'); END
                    """)
            }
            do {
                try await LoadTransport([.pull(5, page)]).run(store)
                XCTFail("Partial undo invalidation committed")
            } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "invalidate") }
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.session()?.undoSequence, sequence)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 1)
            XCTAssertEqual(try tx.cursor(.space)?.revision, 5)
            XCTAssertNil(try tx.record(.programs, id: "other"))
            XCTAssertTrue(try queued(tx).isEmpty)
            XCTAssertFalse(try payload(tx, .setPlans, second).has("override"))
        }
        try await LoadTransport([.pull(5, page), .pull(7, [])]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertNil(try tx.session()?.undoSequence)
            XCTAssertEqual(try tx.cursor(.space)?.revision, 7)
            XCTAssertEqual(try payload(tx, .setPlans, second), manualGoal)
            XCTAssertTrue(try queued(tx).isEmpty)
        }
    }
}
