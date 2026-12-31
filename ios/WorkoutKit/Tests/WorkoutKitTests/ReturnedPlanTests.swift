import SQLite3
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

private typealias JSON = RecordValue

private func returnedBeforePush(_ url: URL) async throws -> GoalServer {
    let store = try WorkoutStore(url: url, initialSpace: home)
    let removed = try await swapBeforeLoad(store, count: 1, moved: 1, staged: true)
    let page = [arrival(6, .setPlans, removed)]
    let server = GoalServer(rows: page)
    try await offline(store, [.pull(0, page), .offline(6)])
    try await store.command(in: home) { tx in
        try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "sub", stamp("return", 100))
        try tx.logSet(plan: "e:w1:s1", weight: 20, reps: 9, stamp("dependent", 120))
    }
    return server
}

private func stopOnDecision(_ url: URL, _ server: GoalServer, _ action: GoalServer.Decision,
                            _ id: String = "fresh", _ time: Int64 = 500) async throws {
    let store = try WorkoutStore(url: url)
    await server.decide([action])
    do {
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp(id, time) }
        XCTFail("Expected interrupted decision")
    } catch Interrupted.offline {}
}

private func checkDependent(_ store: WorkoutStore, _ server: GoalServer, target: RecordKey) async throws {
    let logs = await server.sentLogs
    XCTAssertEqual(logs.count, 1)
    XCTAssertEqual(logs.first?["setPlanId"].key, target)
    let remote = await server.value(.setPlans, target)
    XCTAssertEqual(remote?.has("deletedAt"), false)
    try await store.command(in: home) { tx in
        let workout = try XCTUnwrap(tx.trainingSnapshot().workout)
        XCTAssertEqual(workout.plans.map(\.id), [target])
        XCTAssertNil(workout.next)
        XCTAssertEqual(workout.logs[target]?.id, "dependent")
        XCTAssertEqual(try payload(tx, .setPlans, target), remote)
        XCTAssertEqual(try tx.workoutHistory(LocalDates(calendar: .current)).days.first?.1.first?["sets"], 1)
        XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 0)
        XCTAssertTrue(try queued(tx).isEmpty)
        XCTAssertFalse(try tx.hasPendingSpaceRows())
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryDependentWaitsThroughRepeatedWinningDeletionsAndLostAcknowledgement() async throws {
        for losses in 0...2 {
            let url = try temporaryStoreURL()
            let server = try await returnedBeforePush(url)
            try await stopOnDecision(url, server, .stop)
            for i in 0..<losses {
                let id: RecordKey = i == 0 ? "e:w1:s1" : "fresh"
                try await stopOnDecision(url, server, .delete, "fresh", 500)
                let logs = await server.sentLogs
                XCTAssertTrue(logs.isEmpty)
                let store = try WorkoutStore(url: url)
                try await store.command(in: home) { tx in
                    XCTAssertNotNil(try tx.record(.setPlans, key: id)?.deletedAt)
                    XCTAssertEqual(try tx.pendingKeys(.setLogs), ["dependent"])
                    let workout = try XCTUnwrap(tx.trainingSnapshot().workout)
                    XCTAssertEqual(workout.plans.count, 1)
                    XCTAssertEqual(workout.logs[id]?.id, "dependent")
                    XCTAssertNil(workout.next)
                }
            }
            let finalID: RecordKey = losses == 0 ? "e:w1:s1" : "last"
            try await stopOnDecision(url, server, .loseAck, "last", 1000)
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertTrue(try queued(tx).isEmpty)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 1)
                XCTAssertEqual(try tx.pendingKeys(.setPlans), [finalID])
                XCTAssertEqual(try tx.pendingKeys(.setLogs), ["dependent"])
            }
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("retry", 1200) }
            try await checkDependent(store, server, target: finalID)
            if losses > 0 {
                let first = await server.value(.setPlans, "e:w1:s1")
                XCTAssertEqual(first?["deletedAt"], 150)
            }
        }
    }

    func testSpaceRecoveryLiveGiveBackTracksStagedAndLateDeletionWithoutResettingMarks() async throws {
        for early in [false, true] {
            for mark in ["clean", "pending", "refused"] {
                let url = try temporaryStoreURL()
                let deletion: JSON = ["id": "e:w1:s1", "programId": "p", "deletedAt": 300, "updatedAt": 300]
                let page = [try arrival(6, .setPlans, manualSlot(1, exercise: "other")), arrival(7, .setPlans, deletion)]
                let server = GoalServer(rows: page)
                do {
                    let store = try WorkoutStore(url: url, initialSpace: home)
                    try await ordinary(store)
                    try await store.command(in: home) { tx in
                        try tx.activate("p", stamp())
                        var fields = try XCTUnwrap(exercise.fields)
                        fields["defaultSets"] = 1
                        try tx.addExercise(program: "p", day: "d", input: .object(fields), stamp("e", 1))
                        try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 10))
                        if mark != "pending" {
                            try tx.settle(.setPlans, id: "e:w1:s1", pending: tx.version, refused: mark == "refused" ? "old" : nil)
                        }
                        try tx.db.execute("DELETE FROM cursors")
                    }
                    try await offline(store, [.pull(0, early ? page : [page[0]]), .offline(early ? 7 : 6)])
                    try await store.command(in: home) { tx in
                        let original = try XCTUnwrap(tx.record(.setPlans, id: "e:w1:s1"))
                        try tx.quickSwap(XCTUnwrap(tx.trainingSnapshot().target), exercise: "e", name: "Swap",
                                         startWeight: 20, stamp("sub", 30))
                        try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "sub", stamp("give", 100))
                        let returned = try XCTUnwrap(tx.record(.setPlans, id: "e:w1:s1"))
                        XCTAssertEqual(returned.payload, original.payload)
                        XCTAssertEqual(returned.pending, original.pending)
                        XCTAssertEqual(returned.refused, original.refused)
                        XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "e:w1:s1")
                        try tx.logSet(plan: "e:w1:s1", weight: 20, reps: 9, stamp("dependent", 120))
                    }
                }
                let store = try WorkoutStore(url: url)
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("fresh", 500) }
                try await checkDependent(store, server, target: "fresh")
                let original = await server.value(.setPlans, "e:w1:s1")
                XCTAssertEqual(original, deletion)
            }
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryRefusedReturnedPlanKeepsLogLocalUntilLiveWinner() async throws {
        let url = try temporaryStoreURL()
        let server = try await returnedBeforePush(url)
        await server.decide([.refuse])
        do {
            let store = try WorkoutStore(url: url)
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.record(.setPlans, id: "e:w1:s1")?.refused, "denied")
            XCTAssertEqual(try tx.pendingKeys(.setLogs), ["dependent"])
            XCTAssertTrue(try queued(tx).isEmpty)
            XCTAssertNil(try tx.trainingSnapshot().workout?.next)
        }
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
        let sends = await server.sentLogs
        let attempts = await server.planWrites
        XCTAssertTrue(sends.isEmpty)
        XCTAssertEqual(attempts.count, 1)
        await server.replacePlan(manual, at: 600)
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("retry", 900) }
        try await checkDependent(store, server, target: "e:w1:s1")
    }

    func testSpaceRecoveryWinnerAndRebindingRollbackIndependentlyBeforeRetry() async throws {
        let url = try temporaryStoreURL()
        let server = try await returnedBeforePush(url)
        try await stopOnDecision(url, server, .stop)
        do {
            let store = try WorkoutStore(url: url)
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER stop_winner AFTER UPDATE ON records
                    WHEN NEW.kind = 'setPlans' AND NEW.deleted_at = 150 AND
                        EXISTS (SELECT 1 FROM sync_regeneration WHERE program_id = 'p')
                    BEGIN SELECT RAISE(ABORT, 'winner'); END
                    """)
            }
            await server.decide([.delete])
            do {
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                XCTFail("Expected aborted winner")
            } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "winner") }
        }
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertTrue(try queued(tx).isEmpty)
                XCTAssertEqual(try tx.pendingKeys(.setPlans), ["e:w1:s1"])
                XCTAssertEqual(try tx.pendingKeys(.setLogs), ["dependent"])
            }
            do {
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                XCTFail("Expected interrupted pull after winner")
            } catch Interrupted.offline {}
        }
        do {
            let store = try WorkoutStore(url: url)
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER stop_rebind AFTER UPDATE OF plan_id ON sync_returned_plans
                    WHEN NEW.plan_id = 'replacement' AND EXISTS (SELECT 1 FROM records WHERE kind = 'setLogs'
                        AND json_extract(payload, '$.setPlanId') = 'replacement')
                    BEGIN SELECT RAISE(ABORT, 'rebind'); END
                    """)
            }
            do {
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("replacement", 500) }
                XCTFail("Expected aborted rebind")
            } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "rebind") }
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try queued(tx), ["p"])
            XCTAssertNil(try tx.record(.setPlans, id: "replacement"))
            XCTAssertEqual(try payload(tx, .setLogs, "dependent")["setPlanId"], "e:w1:s1")
            XCTAssertNil(try tx.trainingSnapshot().workout?.next)
        }
        let sent = await server.sentLogs
        XCTAssertTrue(sent.isEmpty)
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("replacement", 500) }
        try await checkDependent(store, server, target: "replacement")
    }

    func testSpaceRecoveryLostPermissionDuringReturnedPlanPushHonorsAcceptedAndRejectedReplay() async throws {
        for accepted in [false, true] {
            let url = try temporaryStoreURL()
            let server = try await returnedBeforePush(url)
            try await stopOnDecision(url, server, accepted ? .loseAck : .stop)
            await server.allowPlans(false)
            do {
                let store = try WorkoutStore(url: url)
                try await Replicator(store: store, transport: server).syncSpace(in: home, writable: [.setLogs]) { stamp() }
                try await store.command(in: home) { tx in
                    XCTAssertEqual(try tx.trainingSnapshot().workout?.plans.count, 1)
                    XCTAssertEqual(try tx.trainingSnapshot().workout?.logs.count, 1)
                    XCTAssertNil(try tx.trainingSnapshot().workout?.next)
                    XCTAssertEqual(try tx.pendingKeys(.setPlans), [])
                }
            }
            let before = await server.sentLogs
            XCTAssertFalse(before.contains { !accepted || $0["setPlanId"] != "e:w1:s1" })
            await server.allowPlans(true)
            let store = try WorkoutStore(url: url)
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("fresh", 600) }
            try await checkDependent(store, server, target: accepted ? "e:w1:s1" : "fresh")
            let original = await server.value(.setPlans, "e:w1:s1")
            XCTAssertEqual(original?.has("deletedAt"), !accepted)
        }
    }

    func testSpaceRecoveryDroppingReplacementClearsOnlyItsScopeAndRollsBackWithCursor() async throws {
        let url = try temporaryStoreURL()
        try await queueKeptSwap(url)
        let otherSpaces = [ShownSpace(owner: home.owner, id: "other"), ShownSpace(owner: .account("other"), id: home.id)]
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                // Only the replacement and its new plan are pending.
                let pending = try XCTUnwrap(tx.record(.exercises, id: "e")?.pending)
                try tx.settle(.exercises, id: "e", pending: pending)
                for scope in otherSpaces {
                    try tx.db.execute("""
                        INSERT INTO workout_swap_slots
                        SELECT ?, ?, program_id, replacement, created_at, giver, week, plan_id, source, deletion
                        FROM workout_swap_slots WHERE owner = ? AND space = ?
                        """, scope.bindings + home.bindings)
                }
            }
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER abort_drop AFTER DELETE ON cursors WHEN NOT EXISTS (
                        SELECT 1 FROM workout_swap_slots WHERE owner = OLD.owner AND space = OLD.space)
                    BEGIN SELECT RAISE(ABORT, 'drop'); END
                    """)
            }
            do {
                try await LoadTransport([]).run(store, writable: [.setLogs])
                XCTFail("Expected interrupted reset")
            } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "drop") }
        }
        let store = try WorkoutStore(url: url)
        let replacement = try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM workout_swap_slots"), 3)
            XCTAssertEqual(try tx.pendingKeys(.exercises), ["sub"])
            XCTAssertEqual(try tx.cursor(.space)?.revision, 6)
            return try payload(tx, .exercises, "sub")
        }
        let replay = [arrival(7, .exercises, exercise), arrival(8, .exercises, replacement)]
        try await LoadTransport([.pull(0, replay), .pull(8, [])]).run(store, writable: [.setLogs])
        try await store.command(in: home) { tx in
            XCTAssertTrue(try tx.swappedPlans("p").isEmpty)
            XCTAssertTrue(try tx.movedSlots("p").isEmpty)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_swapped_plans"), 0)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM workout_swap_slots"), 2)
            for scope in otherSpaces {
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM workout_swap_slots WHERE owner = ? AND space = ?",
                                               scope.bindings), 1)
            }
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "e:w1:s1")
            XCTAssertFalse(try tx.hasPendingSpaceRows())
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryPermissionLossBetweenTwoFreshPlanAttempts() async throws {
        let url = try temporaryStoreURL()
        let server = try await returnedBeforePush(url)
        try await stopOnDecision(url, server, .delete)
        try await stopOnDecision(url, server, .stop, "attempt-one", 500)
        await server.allowPlans(false)
        do {
            let store = try WorkoutStore(url: url)
            try await Replicator(store: store, transport: server).syncSpace(in: home, writable: [.setLogs]) { stamp() }
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.pendingKeys(.setLogs), ["dependent"])
                XCTAssertNil(try tx.record(.setPlans, id: "attempt-one"))
                XCTAssertEqual(try tx.trainingSnapshot().workout?.logs["attempt-one"]?.id, "dependent")
            }
        }
        await server.allowPlans(true)
        try await stopOnDecision(url, server, .delete, "attempt-two", 900)
        let logs = await server.sentLogs
        XCTAssertTrue(logs.isEmpty)
        let store = try WorkoutStore(url: url)
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("last", 1200) }
        try await checkDependent(store, server, target: "last")
        let deleted = await server.value(.setPlans, "attempt-two")
        XCTAssertEqual(deleted?["deletedAt"], 950)
    }

    func testSpaceRecoveryVersionSevenUpgradePreservesDraftThroughAcknowledgementRollback() async throws {
        let url = try temporaryStoreURL()
        let server = try await returnedBeforePush(url)
        let db = try Database(url: url)
        // Rebuild the actual v7 cascading key, including the held log.
        try db.execute("DROP TRIGGER forget_removed_swap")
        try db.execute("DROP TRIGGER forget_removed_return_log")
        try db.execute("DROP TRIGGER forget_superseded_return_log")
        try db.execute("DROP INDEX returned_slot")
        try db.execute("ALTER TABLE sync_returned_plans RENAME TO current_drafts")
        try db.execute("""
            CREATE TABLE sync_returned_plans (
                owner TEXT NOT NULL, space TEXT NOT NULL, program_id ANY NOT NULL,
                plan_id ANY NOT NULL, draft TEXT NOT NULL, deletion TEXT, local_log TEXT,
                PRIMARY KEY(owner, space, program_id, plan_id),
                FOREIGN KEY(owner, space, program_id)
                    REFERENCES sync_regeneration(owner, space, program_id) ON DELETE CASCADE
            ) STRICT
            """)
        try db.execute("""
            INSERT INTO sync_returned_plans
            SELECT owner, space, program_id, plan_id, draft, deletion, local_log FROM current_drafts
            """)
        try db.execute("DROP TABLE current_drafts")
        try db.execute("DROP TABLE shared_library")
        try db.execute("DROP TABLE backup_times")
        try db.execute("DROP TABLE standalone_runs")
        try db.execute("DROP TABLE account_session")
        try db.execute("DROP TABLE restored_goals")
        try db.execute("ALTER TABLE staged DROP COLUMN revision")
        try db.execute("DROP TABLE restored_programs")
        try db.execute("DROP TABLE lifecycle_pending")
        try db.execute("DELETE FROM migrations WHERE version >= 8")
        try db.execute("CREATE INDEX returned_slot ON records(owner)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 7)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM sync_returned_plans WHERE local_log IS NOT NULL"), 1)
        try db.execute("DROP INDEX returned_slot")
        do {
            let store = try WorkoutStore(url: url)
            let copy = try Database(url: url.appendingPathExtension("v7.recovery"), readOnly: true)
            XCTAssertEqual(try copy.integer("SELECT max(version) FROM migrations"), 7)
            XCTAssertEqual(try copy.integer("SELECT count(*) FROM sync_returned_plans WHERE local_log IS NOT NULL"), 1)
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER abort_return_ack AFTER DELETE ON sync_returned_plans
                    WHEN OLD.promote = 0 AND NOT EXISTS (SELECT 1 FROM sync_regeneration)
                    BEGIN SELECT RAISE(ABORT, 'decision'); END
                    """)
            }
            do {
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                XCTFail("Expected interrupted acknowledgement")
            } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "decision") }
        }
        let logs = await server.sentLogs
        XCTAssertTrue(logs.isEmpty)
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.pendingKeys(.setPlans), ["e:w1:s1"])
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans WHERE promote = 0"), 1)
            XCTAssertTrue(try queued(tx).isEmpty)
        }
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
        try await checkDependent(store, server, target: "e:w1:s1")
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryLogAfterPlanRefusalStaysLocalUntilLiveWinner() async throws {
        let url = try temporaryStoreURL()
        let server: GoalServer
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            let deletion = try await swapBeforeLoad(store, count: 1, moved: 1, staged: true)
            let page = [arrival(6, .setPlans, deletion)]
            server = GoalServer(rows: page)
            try await offline(store, [.pull(0, page), .offline(6)])
            try await store.command(in: home) { tx in
                try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "sub", stamp("return", 100))
            }
            await server.decide([.refuse])
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.record(.setPlans, id: "e:w1:s1")?.refused, "denied")
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 0)
            try tx.logSet(plan: "e:w1:s1", weight: 20, reps: 9, stamp("dependent", 120))
        }
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
        let logs = await server.sentLogs
        XCTAssertTrue(logs.isEmpty)
        await server.replacePlan(manual, at: 600)
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
        try await checkDependent(store, server, target: "e:w1:s1")
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryImmediateReturnWaitsForPendingPlanButNotAnAcknowledgedSlot() async throws {
        for mode in ["reused", "fresh", "live pending", "live acknowledged", "regenerated"] {
            let url = try temporaryStoreURL()
            let server: GoalServer
            let slot: RecordKey = mode == "fresh" ? "give" : "e:w1:s1"
            do {
                let store = try WorkoutStore(url: url, initialSpace: home)
                let deleted = try await swapBeforeLoad(store, count: 1, moved: 1, staged: false)
                let different: JSON = ["id": "e:w1:s1", "updatedAt": 60, "deletedAt": 60]
                var divergent = try XCTUnwrap(manual.fields)
                divergent["goalWeight"] = 25
                let synced = mode == "regenerated" ? JSON.object(divergent)
                    : (mode == "live acknowledged" ? manual : (mode == "fresh" ? different : deleted))
                server = GoalServer(rows: [arrival(5, .setPlans, synced)])
                await server.requireLiveParents()
                try await store.command(in: home) { tx in
                    if synced != deleted { try tx.acceptRemote(.setPlans, data: synced) }
                    if mode == "live pending" { try tx.write(.setPlans, manual) }
                    if mode == "regenerated" {
                        XCTAssertEqual(try tx.record(.setPlans, key: slot)?.dirty, false)
                        XCTAssertEqual(try payload(tx, .setPlans, slot)["goalWeight"], 25)
                    }
                    try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "sub", stamp("give", 100))
                    if mode == "regenerated" {
                        XCTAssertEqual(try payload(tx, .setPlans, slot)["goalWeight"], 20)
                    }
                    XCTAssertTrue(try queued(tx).isEmpty)
                    XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, slot)
                    XCTAssertEqual(try tx.record(.setPlans, key: slot)?.dirty, mode != "live acknowledged")
                    try tx.logSet(plan: slot, weight: 20, reps: 9, stamp("dependent", 120))
                    XCTAssertTrue(try queued(tx).isEmpty)
                }
            }
            if mode != "live acknowledged" {
                try await stopOnDecision(url, server, .delete)
                let logs = await server.sentLogs
                XCTAssertTrue(logs.isEmpty)
                let winner = await server.value(.setPlans, slot)
                XCTAssertEqual(winner?.has("deletedAt"), true)
            }
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.pendingKeys(.setLogs), ["dependent"])
                XCTAssertEqual(try tx.trainingSnapshot().workout?.logs[slot]?.id, "dependent")
                XCTAssertNil(try tx.trainingSnapshot().workout?.next)
            }
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("resolved", 600) }
            try await checkDependent(store, server, target: mode == "live acknowledged" ? slot : "resolved")
            let plans = await server.planWrites
            if mode == "live acknowledged" { XCTAssertTrue(plans.isEmpty) }
            else { XCTAssertEqual(plans.map(\.id), [slot, "resolved"]) }
        }
    }
}

private func matchingPlan(_ key: String) throws -> JSON {
    var fields = try XCTUnwrap(manual.fields)
    fields["id"] = .string(key)
    fields["updatedAt"] = 300
    return .object(fields)
}

private func putCandidates(_ url: URL, _ server: GoalServer, open: [String]) async throws -> JSON {
    let log = try await WorkoutStore(url: url).command(in: home) { tx -> JSON in
        var fields = try XCTUnwrap(payload(tx, .setLogs, "dependent").fields)
        fields["id"] = "synced"
        fields["setPlanId"] = "a-occupied"
        fields["updatedAt"] = 301
        return .object(fields)
    }
    await server.add(.setPlans, try matchingPlan("a-occupied"))
    await server.add(.setLogs, log)
    for key in open { await server.add(.setPlans, try matchingPlan(key)) }
    return log
}

extension WorkoutStoreTests {
    func testSpaceRecoveryOccupiedMatchPreservesHistoryAndUsesOpenOrFreshSlot() async throws {
        for available in [false, true] {
            let url = try temporaryStoreURL()
            let server = try await returnedBeforePush(url)
            await server.requireLiveParents()
            try await stopOnDecision(url, server, .delete)
            let old = try await putCandidates(url, server, open: available ? ["b-open"] : [])
            let target: RecordKey = available ? "b-open" : "fresh"
            let store = try WorkoutStore(url: url)
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("fresh", 900) }
            let writes = await server.sentLogs
            let remote = await server.value(.setLogs, "synced")
            let plan = await server.value(.setPlans, "a-occupied")
            let deleted = await server.value(.setPlans, "e:w1:s1")
            XCTAssertEqual(writes.map { $0["setPlanId"].key }, [target])
            XCTAssertEqual(remote, old)
            XCTAssertEqual(plan, try matchingPlan("a-occupied"))
            XCTAssertEqual(deleted?["deletedAt"], 150)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try payload(tx, .setLogs, "synced"), old)
                let day = try XCTUnwrap(tx.trainingSnapshot().workout)
                XCTAssertEqual(day.logs["a-occupied"]?.id, "synced")
                XCTAssertEqual(day.logs[target]?.id, "dependent")
                XCTAssertEqual(day.plans.count, 2)
                XCTAssertNil(day.next)
                XCTAssertEqual(try tx.workoutHistory(LocalDates(calendar: .current)).days.first?.1.first?["sets"], 2)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 0)
                XCTAssertTrue(try queued(tx).isEmpty)
                XCTAssertFalse(try tx.hasPendingSpaceRows())
            }
        }
    }

    func testSpaceRecoveryTwoReturnsClaimDistinctSlotsAndRollBackTogether() async throws {
        final class CollidingIDs: IDSource, @unchecked Sendable {
            private let lock = NSLock()
            private var values = ["a-occupied", "fresh", "fresh", "another"][...]
            func nextID() -> String {
                lock.withLock { values.popFirst() ?? "unexpected" }
            }
        }
        for open in [["b-open", "c-open"], ["b-open"], []] {
            let url = try temporaryStoreURL()
            let server = try await returnedBeforePush(url)
            await server.requireLiveParents()
            do {
                let store = try WorkoutStore(url: url)
                try await store.command(in: home) { tx in
                    // Two local copies of the same numbered slot can each
                    // carry an independent, as yet unsent, completed set.
                    var fields = try XCTUnwrap(payload(tx, .setPlans, "e:w1:s1").fields)
                    fields["id"] = "other-return"
                    try tx.holdReturnedPlan(.object(fields), program: "p")
                    try tx.logSelectedSet(XCTUnwrap(tx.trainingSnapshot().target), plan: "other-return",
                                          weight: 25, reps: 9, stamp("second-log", 130))
                }
                await server.decide([.delete, .delete])
                do {
                    try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                    XCTFail("Expected interrupted pull")
                } catch Interrupted.offline {}
            }
            let synced = try await putCandidates(url, server, open: open)
            do {
                let store = try WorkoutStore(url: url)
                try await store.withWriter { db in
                    try db.execute("""
                        CREATE TEMP TRIGGER stop_second AFTER UPDATE OF plan_id ON sync_returned_plans
                        WHEN (SELECT count(*) FROM sync_returned_plans
                              WHERE plan_id IN ('b-open', 'c-open', 'fresh', 'another')) = 2
                        BEGIN SELECT RAISE(ABORT, 'second'); END
                        """)
                }
                do {
                    try await Replicator(store: store, transport: server).syncSpace(in: home) { TrainingWrite(at: 900, ids: CollidingIDs()) }
                    XCTFail("Expected rollback of both claims")
                } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "second") }
            }
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try payload(tx, .setLogs, "dependent")["setPlanId"], "e:w1:s1")
                XCTAssertEqual(try payload(tx, .setLogs, "second-log")["setPlanId"], "other-return")
                XCTAssertNil(try tx.record(.setPlans, id: "fresh"))
                XCTAssertEqual(try queued(tx), ["p"])
            }
            try await Replicator(store: store, transport: server).syncSpace(in: home) { TrainingWrite(at: 900, ids: CollidingIDs()) }
            let writes = await server.sentLogs
            let history = await server.value(.setLogs, "synced")
            XCTAssertEqual(history, synced)
            let expected = Set((open + ["fresh", "another"]).prefix(2))
            XCTAssertEqual(Set(writes.compactMap { $0["setPlanId"].text }), expected)
            XCTAssertEqual(writes.count, 2)
            try await store.command(in: home) { tx in
                let day = try XCTUnwrap(tx.trainingSnapshot().workout)
                XCTAssertEqual(day.logs.count, 3)
                XCTAssertEqual(day.plans.count, 3)
                XCTAssertNil(day.next)
                XCTAssertEqual(day.logs["a-occupied"]?.id, "synced")
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 0)
                XCTAssertTrue(try queued(tx).isEmpty)
                XCTAssertFalse(try tx.hasPendingSpaceRows())
            }
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryLatestHeldEditOrSupersedingServerLogWinsOverSavedData() async throws {
        for local in [true, false] {
            let url = try temporaryStoreURL()
            let server = try await returnedBeforePush(url)
            await server.requireLiveParents()
            let edited = try await WorkoutStore(url: url).command(in: home) { tx -> JSON in
                var fields = try XCTUnwrap(payload(tx, .setLogs, "dependent").fields)
                fields["actualWeight"] = 42
                fields["actualReps"] = 7
                fields["updatedAt"] = 200
                if local { try tx.write(.setLogs, .object(fields)) }
                else { fields["setPlanId"] = "a-occupied" }
                return .object(fields)
            }
            try await stopOnDecision(url, server, .delete)
            if local {
                _ = try await putCandidates(url, server, open: [])
            } else {
                await server.add(.setPlans, try matchingPlan("a-occupied"))
                await server.add(.setLogs, edited)
            }
            let store = try WorkoutStore(url: url)
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("fresh", 900) }
            let writes = await server.sentLogs
            let final = await server.value(.setLogs, "dependent")
            XCTAssertEqual(writes.count, local ? 1 : 0)
            XCTAssertEqual(final?["actualWeight"], 42)
            XCTAssertEqual(final?["actualReps"], 7)
            XCTAssertEqual(final?["updatedAt"], 200)
            XCTAssertEqual(final?["setPlanId"], local ? "fresh" : "a-occupied")
            if !local { XCTAssertEqual(final, edited) }
            try await store.command(in: home) { tx in
                XCTAssertEqual(try payload(tx, .setLogs, "dependent"), final)
                XCTAssertEqual(try tx.trainingSnapshot().workout?.plans.count, local ? 2 : 1)
                XCTAssertNil(try tx.trainingSnapshot().workout?.next)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 0)
                XCTAssertTrue(try queued(tx).isEmpty)
                XCTAssertFalse(try tx.hasPendingSpaceRows())
            }
        }
    }

    func testSpaceRecoveryStaleHeldLogCannotRedirectAnotherVersion() async throws {
        let url = try temporaryStoreURL()
        let server = try await returnedBeforePush(url)
        await server.requireLiveParents()
        try await stopOnDecision(url, server, .delete)
        let before = try await WorkoutStore(url: url).command(in: home) { tx -> JSON in
            // Simulate a stale witness that was not recorded by a local edit.
            try tx.db.execute("""
                UPDATE sync_returned_plans SET local_log = json_set(local_log, '$.actualReps', 41)
                WHERE plan_id = 'e:w1:s1'
                """)
            return try payload(tx, .setLogs, "dependent")
        }
        do {
            let store = try WorkoutStore(url: url)
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("fresh", 900) }
            XCTFail("Expected settlement to reject the stale witness")
        } catch ReplicationError.invalidated {}
        let writes = await server.sentLogs
        XCTAssertTrue(writes.isEmpty)
        try await WorkoutStore(url: url).command(in: home) { tx in
            XCTAssertEqual(try payload(tx, .setLogs, "dependent"), before)
            XCTAssertEqual(try tx.pendingKeys(.setLogs), ["dependent"])
            XCTAssertNil(try tx.record(.setPlans, id: "fresh"))
            XCTAssertEqual(try queued(tx), ["p"])
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 1)
        }
    }
}
