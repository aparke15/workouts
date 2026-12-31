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

func payload(_ tx: borrowing StoreCommand, _ kind: RecordKind, _ id: RecordKey) throws -> RecordValue {
    let row = try XCTUnwrap(tx.record(kind, key: id))
    return try JSON(json: Data(row.payload.utf8))
}

func ordinary(_ store: WorkoutStore) async throws {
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

// Model the relevant SQL rules: each key has one current server version.
// Accepted newer writes replace that version and get a fresh revision.
// Replaying a pull never returns a superseded version of the same key.
actor GoalServer: SyncTransport {
    private var rows: [RecordValue]
    private var revision: Int64 = 7
    private var interrupt = false
    private(set) var planWrites: [RecordValue] = []
    private(set) var writes = 0

    init(_ kind: RecordKind, _ conflict: RecordValue) {
        rows = [arrival(6, .setPlans, manualGoal), arrival(7, kind, conflict)]
    }

    init(rows: [RecordValue]) {
        self.rows = rows
        revision = Int64(rows.last?["rev"].int ?? 0)
    }

    enum Decision: Sendable { case stop, delete, refuse, loseAck }
    private var decisions = [Decision]()
    private var stopPull = false
    private var verifyAllLogs = false
    func requireLiveParents() { verifyAllLogs = true }

    func add(_ kind: RecordKind, _ data: RecordValue) {
        XCTAssertNil(value(kind, data.id))
        revision += 1
        rows.append(arrival(revision, kind, data))
    }
    private(set) var sentLogs = [RecordValue]()
    func decide(_ steps: [Decision]) { decisions = steps }
    private var stopDelete: Bool?
    private var plansAllowed = true

    func stopPlanDeletion(afterCommit: Bool) { stopDelete = afterCommit }
    func allowPlans(_ allowed: Bool) { plansAllowed = allowed }
    func interruptNextPush() { interrupt = true }

    func value(_ kind: RecordKind, _ id: RecordKey) -> RecordValue? {
        rows.first { $0["kind"].text == kind.rawValue && $0.id == id }?["data"]
    }

    func send(_ request: Data, in space: ShownSpace, set: RecordSet) async throws -> Data {
        XCTAssertEqual(space, home)
        XCTAssertEqual(set, .space)
        let call = try RecordValue(json: request)
        if let after = call["after"].int {
            if stopPull { stopPull = false; throw Interrupted.offline }
            return try RecordValue.array(rows.filter { ($0["rev"].int ?? 0) > after }).jsonData()
        }
        XCTAssertEqual(call["rpc"], "push_records")
        var winners = [RecordValue]()
        for sent in try XCTUnwrap(call["rows"].elements) {
            writes += 1
            let kind = try XCTUnwrap(sent["kind"].text.flatMap(RecordKind.init(rawValue:)))
            if kind == .setLogs, verifyAllLogs || sent.id == "dependent" {
                sentLogs.append(sent["data"])
                let key = try XCTUnwrap(sent["data"]["setPlanId"].key)
                let parent = value(.setPlans, key)
                XCTAssertEqual(parent?.has("deletedAt"), false, "Log dispatched against a missing or deleted slot")
                XCTAssertEqual(parent?["exerciseId"], sent["data"]["exerciseId"])
                XCTAssertEqual(parent?["programId"], sent["data"]["programId"])
                XCTAssertEqual(parent?["week"], sent["data"]["week"])
                if verifyAllLogs {
                    XCTAssertFalse(rows.contains { $0["kind"] == "setLogs" && $0.id != sent.id
                        && $0["data"]["setPlanId"].key == key && !$0["data"].has("deletedAt") })
                }
            }
            if kind == .setPlans {
                XCTAssertTrue(plansAllowed, "Unauthorized plan write")
                planWrites.append(sent["data"])
                if !decisions.isEmpty && !sent["data"].has("deletedAt") && sent["data"]["exerciseId"] == "e" {
                    switch decisions.removeFirst() {
                    case .stop: throw Interrupted.offline
                    case .loseAck: interrupt = true
                    case .refuse:
                        winners.append(["kind": "setPlans", "id": sent["id"], "rev": 0, "refused": "denied"])
                        continue
                    case .delete:
                        let now = Int64(try XCTUnwrap(sent["updated_at"].int)) + 50
                        replacePlan(["id": sent["id"], "deletedAt": .integer(now)], at: now)
                        stopPull = true
                    }
                }
                if sent["data"].has("deletedAt"), let after = stopDelete {
                    stopDelete = nil
                    if !after { throw Interrupted.offline }
                    interrupt = true
                }
            }
            if let index = rows.firstIndex(where: { $0["kind"] == sent["kind"] && $0.id == sent.id }) {
                let stored = rows[index]
                if stored["data"] == sent["data"] { continue }
                let current = try XCTUnwrap(stored["updated_at"].int)
                let incoming = try XCTUnwrap(sent["updated_at"].int)
                XCTAssertNotEqual(current, incoming, "This scenario must not depend on the server's hash tie-break")
                if current >= incoming { winners.append(stored); continue }
                rows.remove(at: index)
            }
            revision += 1
            rows.append(arrival(revision, kind, sent["data"]))
        }
        if interrupt {
            interrupt = false
            throw Interrupted.offline // server committed, acknowledgement lost
        }
        return try RecordValue.array(winners).jsonData()
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryConflictResolutionKeepsServerGoalThroughLostAcknowledgement() async throws {
        for (kind, data) in conflicts {
            for staged in [false, true] {
                for discard in [false, true] {
                    let server = GoalServer(kind, data)
                    let url = try temporaryStoreURL()
                    do {
                        let store = try WorkoutStore(url: url, initialSpace: home)
                        _ = try await logged(store, staged: staged, pending: staged ? .setLogs : nil)
                        do {
                            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                            XCTFail("Expected a recoverable conflict")
                        } catch ReplicationError.activeWorkoutConflict {}
                        let writes = await server.writes
                        XCTAssertEqual(writes, 0)
                    }
                    do {
                        let store = try WorkoutStore(url: url)
                        try await store.command(in: home) { tx in
                            XCTAssertEqual(try tx.cursor(.space)?.revision, staged ? 7 : 5)
                            XCTAssertFalse(try payload(tx, .setPlans, second).has("override"))
                            XCTAssertNotNil(try tx.session()?.undoSequence)
                            let target = try XCTUnwrap(tx.trainingSnapshot().target)
                            if discard { try tx.discardWorkout(target, stamp("discard", 1100)) }
                            else { try tx.finishWorkout(stamp("work", 1100), target: target) }
                            XCTAssertNil(try tx.session())
                            XCTAssertTrue(try tx.pendingKeys(.setPlans).isEmpty)
                        }
                    }
                    await server.interruptNextPush()
                    do {
                        let store = try WorkoutStore(url: url)
                        do {
                            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                            XCTFail("Expected lost acknowledgement")
                        } catch Interrupted.offline {}
                    }
                    let store = try WorkoutStore(url: url)
                    try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                    let goal = await server.value(.setPlans, second)
                    let writes = await server.planWrites
                    XCTAssertEqual(goal, manualGoal)
                    XCTAssertTrue(writes.isEmpty, "No automatic plan may overtake the observed override")
                    if discard || staged {
                        let log = await server.value(.setLogs, "log")
                        XCTAssertEqual(log?["deletedAt"], discard ? 1100 : .null)
                    }
                    try await store.command(in: home) { tx in
                        XCTAssertEqual(try payload(tx, .setPlans, second), manualGoal)
                        XCTAssertEqual(try payload(tx, kind, data.id), data)
                        XCTAssertTrue(try queued(tx).isEmpty)
                        XCTAssertFalse(try tx.hasPendingSpaceRows())
                        XCTAssertNil(try tx.trainingSnapshot().session)
                    }
                }
            }
        }
    }

    func testSpaceRecoveryConflictPreservesExplicitNewerLocalGoal() async throws {
        for staged in [false, true] {
            let url = try temporaryStoreURL()
            let server = GoalServer(conflicts[2].0, conflicts[2].1)
            let store = try WorkoutStore(url: url, initialSpace: home)
            _ = try await logged(store, staged: staged)
            do {
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                XCTFail("Expected conflict")
            } catch ReplicationError.activeWorkoutConflict {}
            try await store.command(in: home) { tx in
                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                try tx.discardWorkout(target, stamp("discard", 1100))
                try tx.setGoal(program: "p", plan: second, weight: 95, reps: 7, future: false, stamp("edit", 1200))
            }
            let reopened = try WorkoutStore(url: url)
            try await Replicator(store: reopened, transport: server).syncSpace(in: home) { stamp() }
            let goal = await server.value(.setPlans, second)
            XCTAssertEqual(goal?["override"]["weight"], 95)
            XCTAssertEqual(goal?["updatedAt"], 1200)
            try await reopened.command(in: home) { tx in
                XCTAssertEqual(try payload(tx, .setPlans, second), goal)
                XCTAssertFalse(try tx.hasPendingSpaceRows())
            }
        }
    }
}

extension WorkoutStoreTests {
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

func queued(_ tx: borrowing StoreCommand) throws -> [RecordKey] {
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
            XCTAssertEqual(try tx.db.integer("SELECT max(version) FROM migrations"), 15)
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

extension WorkoutStoreTests {
    func testSpaceRecoveryDiscardOneOffWithParentlessOrMovedStagedDay() async throws {
        for incoming: JSON in [["id": "d", "deletedAt": 50, "updatedAt": 50], day("d", "other", 50)] {
            let url = try temporaryStoreURL()
            do {
                let store = try WorkoutStore(url: url, initialSpace: home)
                try await store.command(in: home) { tx in
                    try tx.startOneOff(name: "Local", stamp("d", 10))
                    try tx.settle(.programs, id: "one-offs", pending: tx.version)
                    let target = try XCTUnwrap(tx.trainingSnapshot().target)
                    try tx.addWorkoutExercise(target, input: exercise, stamp("own", 15))
                    try tx.logSet(plan: "own:w1:s1", weight: 20, reps: 10, stamp("log", 20))
                }
                let page = [arrival(1, .programs, block("other")), arrival(2, .days, incoming)]
                do {
                    try await LoadTransport([.pull(0, page), .pull(2, [])]).run(store)
                    XCTFail("Expected one-off conflict")
                } catch ReplicationError.activeWorkoutConflict {}
            }
            do {
                let store = try WorkoutStore(url: url)
                try await store.withWriter { db in
                    try db.execute("""
                        CREATE TEMP TRIGGER fail_discard BEFORE DELETE ON active_session
                        WHEN NOT EXISTS (SELECT 1 FROM records WHERE kind = 'days' AND id = 'd')
                        BEGIN SELECT RAISE(ABORT, 'discard'); END
                        """)
                }
                do {
                    try await store.command(in: home) { tx in
                        let target = try XCTUnwrap(tx.trainingSnapshot().target)
                        try tx.discardWorkout(target, stamp("discard", 1100))
                    }
                    XCTFail("Discard should have rolled back")
                } catch StoreError.sqlite(_, _, let reason) { XCTAssertEqual(reason, "discard") }
            }
            do {
                let store = try WorkoutStore(url: url)
                try await store.command(in: home) { tx in
                    XCTAssertEqual(try tx.pendingKeys(.days), ["d"])
                    XCTAssertThrowsError(try tx.write(.days, day("d", "one-offs", 90)))
                    let snapshot = try tx.trainingSnapshot()
                    XCTAssertEqual(snapshot.session?.programId, "one-offs")
                    try tx.discardWorkout(XCTUnwrap(snapshot.target), stamp("discard", 1100))
                    XCTAssertNil(try tx.session())
                    XCTAssertTrue(try tx.pendingKeys(.days).isEmpty)
                    XCTAssertNil(try tx.record(.days, id: "d"))
                    XCTAssertThrowsError(try tx.insert(.days, day("d", "one-offs", 1101)))
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 2)
                }
            }
            let store = try WorkoutStore(url: url)
            try await LoadTransport([.pull(2, []), .push(.exercises, ["own"]),
                                     .push(.setPlans, ["own:w1:s1", "own:w1:s2"]),
                                     .push(.setLogs, ["log"]), .pull(2, [])]).run(store)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try payload(tx, .days, "d"), incoming)
                XCTAssertNil(try tx.record(.days, id: "d")?.pending)
                XCTAssertEqual(try tx.record(.exercises, id: "own")?.deletedAt, 1100)
                XCTAssertEqual(try tx.record(.setLogs, id: "log")?.deletedAt, 1100)
                XCTAssertEqual(tx.spaceAvailability, .ready)
                XCTAssertNil(try tx.trainingSnapshot().session)
            }
        }
    }

    func testSpaceRecoveryPermissionLossRequeuesFailedPlanPushBeforeUnchangedReplay() async throws {
        let url = try temporaryStoreURL()
        let structure = pages[0]
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            let authorized = LoadTransport([.pull(0, structure), .pull(3, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"])]) { n, _ in
                if n == 2 { throw Interrupted.offline }
            }
            do {
                try await authorized.run(store)
                XCTFail("Expected plan push failure")
            } catch Interrupted.offline {}
        }
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.pendingKeys(.setPlans), ["e:w1:s1", "e:w1:s2"])
                XCTAssertTrue(try queued(tx).isEmpty)
            }
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER interrupt_reset AFTER DELETE ON cursors
                    WHEN OLD.record_set = 'space'
                    BEGIN SELECT RAISE(ABORT, 'reset'); END
                    """)
            }
            do {
                try await LoadTransport([]).run(store, writable: [.setLogs])
                XCTFail("Expected reset failure")
            } catch StoreError.sqlite(_, _, let reason) { XCTAssertEqual(reason, "reset") }
        }
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.cursor(.space)?.revision, 3)
                XCTAssertEqual(try tx.pendingKeys(.setPlans), ["e:w1:s1", "e:w1:s2"])
                XCTAssertTrue(try queued(tx).isEmpty)
            }
            let restricted = LoadTransport([.pull(0, structure), .pull(3, [])]) { _, _ in
                try await store.command(in: home) { tx in
                    XCTAssertTrue(try tx.pendingKeys(.setPlans).isEmpty)
                    XCTAssertEqual(try queued(tx), ["p"])
                }
            }
            try await restricted.run(store, writable: [.setLogs])
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try queued(tx), ["p"])
            XCTAssertTrue(try tx.trainingProgram("p").allPlans.isEmpty)
            XCTAssertEqual(try tx.cursor(.space)?.revision, 3)
        }
        let client = Set(RecordSet.space.kinds.filter(\.clientWritable))
        try await LoadTransport([.pull(3, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(3, [])])
            .run(store, writable: client)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.trainingProgram("p").allPlans.count, 2)
            XCTAssertTrue(try queued(tx).isEmpty)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryDiscardBetweenStagedGoalAndLaterConflictPage() async throws {
        let url = try temporaryStoreURL()
        let server = GoalServer(conflicts[2].0, conflicts[2].1)
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            _ = try await logged(store, staged: true)
            try await offline(store, [.pull(0, [arrival(6, .setPlans, manualGoal)]), .offline(6)])
        }
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try queued(tx), ["p"])
                XCTAssertNil(try payload(tx, .setPlans, second)["override"].fields)
                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                try tx.discardWorkout(target, stamp("discard", 1100))
                XCTAssertTrue(try tx.pendingKeys(.setPlans).isEmpty)
                XCTAssertEqual(try tx.pendingKeys(.setLogs), ["log"])
            }
        }
        let store = try WorkoutStore(url: url)
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
        let goal = await server.value(.setPlans, second)
        let writes = await server.planWrites
        XCTAssertEqual(goal, manualGoal)
        XCTAssertTrue(writes.isEmpty)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try payload(tx, .setPlans, second), manualGoal)
            XCTAssertTrue(try queued(tx).isEmpty)
        }
    }

    func testSpaceRecoveryOtherProgramWorkDoesNotDeferLocalDiscard() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: home)
        _ = try await logged(store, staged: false)
        try await offline(store, [.pull(5, [arrival(6, .programs, block("other"))]), .offline(6)])
        try await store.command(in: home) { tx in
            XCTAssertEqual(try queued(tx), ["other"])
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.discardWorkout(target, stamp("discard", 1100))
            XCTAssertEqual(try tx.pendingKeys(.setPlans), [second])
            XCTAssertEqual(try payload(tx, .setPlans, second)["goalWeight"], 20)
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryUndoAfterConflictDoesNotPublishSavedOrDerivedPlans() async throws {
        for staged in [false, true] {
            for edit in ["undo", "log again", "swap"] {
                let server = GoalServer(conflicts[2].0, conflicts[2].1)
                let url = try temporaryStoreURL()
                do {
                    let store = try WorkoutStore(url: url, initialSpace: home)
                    _ = try await logged(store, staged: staged)
                    do {
                        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                        XCTFail("Expected conflict")
                    } catch ReplicationError.activeWorkoutConflict {}
                }
                do {
                    let store = try WorkoutStore(url: url)
                    try await store.command(in: home) { tx in
                        let sequence = try XCTUnwrap(tx.session()?.undoSequence)
                        let prior = try payload(tx, .setPlans, second)
                        try tx.undoLastSet(sequence: sequence, stamp("undo", 1000))
                        XCTAssertEqual(try tx.record(.setLogs, id: "log")?.deletedAt, 1000)
                        XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "e:w1:s1")
                        XCTAssertEqual(try payload(tx, .setPlans, second), prior)
                        XCTAssertTrue(try tx.pendingKeys(.setPlans).isEmpty)
                        if edit == "log again" {
                            try tx.logSet(plan: "e:w1:s1", weight: 15, reps: 6, stamp("again", 1010))
                        } else if edit == "swap" {
                            let target = try XCTUnwrap(tx.trainingSnapshot().target)
                            try tx.quickSwap(target, exercise: "e", name: "Swap", startWeight: 12, stamp("replacement", 1010))
                            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "replacement:w1:s1")
                        }
                    }
                }
                do {
                    let store = try WorkoutStore(url: url)
                    try await store.command(in: home) { tx in
                        if edit == "swap" {
                            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "replacement:w1:s1")
                            let swap = try XCTUnwrap(tx.trainingSnapshot().target)
                            XCTAssertEqual(try tx.unswap(swap, replacement: "replacement", stamp("back", 1020)), "e")
                            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "e:w1:s1")
                            let back = try XCTUnwrap(tx.trainingSnapshot().target)
                            try tx.addWorkoutExercise(back, input: exercise, stamp("added", 1030))
                            try tx.logSelectedSet(XCTUnwrap(tx.trainingSnapshot().target), plan: "added:w1:s1",
                                                  weight: 20, reps: 10, stamp("extra", 1040))
                        }
                        let target = try XCTUnwrap(tx.trainingSnapshot().target)
                        try tx.discardWorkout(target, stamp("discard", 1100))
                        XCTAssertNil(try tx.record(.setPlans, key: second)?.pending)
                        XCTAssertNil(try tx.record(.setPlans, id: "e:w1:s1")?.pending)
                    }
                    await server.interruptNextPush()
                    do {
                        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                        XCTFail("Expected lost acknowledgement")
                    } catch Interrupted.offline {}
                }
                let store = try WorkoutStore(url: url)
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                let goal = await server.value(.setPlans, second)
                let writes = await server.planWrites
                let log = await server.value(.setLogs, "log")
                XCTAssertEqual(goal, manualGoal)
                XCTAssertEqual(log?["deletedAt"], 1000)
                XCTAssertFalse(writes.contains { $0["exerciseId"] == "e" })
                try await store.command(in: home) { tx in
                    XCTAssertEqual(try payload(tx, .setPlans, second), manualGoal)
                    XCTAssertFalse(try tx.hasPendingSpaceRows())
                    XCTAssertTrue(try queued(tx).isEmpty)
                }
            }
        }
    }
}

private func swapLastDay(_ store: WorkoutStore) async throws {
    try await store.command(in: home) { tx in
        _ = try tx.createProgram(name: "Two", weeks: 2, stamp("p", 1))
        try tx.activate("p", stamp("active", 1))
        for d in ["done", "d"] {
            try tx.addDay(program: "p", name: d, stamp(d, 1))
            try tx.addExercise(program: "p", day: RecordKey(d), input: exercise, stamp(d == "d" ? "e" : "a", 1))
        }
        try tx.logOutsideWorkout(program: "p", plan: "a:w1:s1", weight: 20, reps: 9, stamp("one", 5))
        try tx.logOutsideWorkout(program: "p", plan: "a:w1:s2", weight: 20, reps: 9, stamp("two", 6))
        try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 10))
        let target = try XCTUnwrap(tx.trainingSnapshot().target)
        try tx.quickSwap(target, exercise: "e", name: "Swap", startWeight: 12, stamp("sub", 20))
        try tx.setCursor(.space, revision: 5, knownKinds: RecordSet.space.kinds)
        for kind in RecordSet.space.kinds {
            for id in try tx.pendingKeys(kind) { try tx.settle(kind, key: id, pending: tx.version) }
        }
    }
    try await offline(store, [.pull(5, [arrival(6, .days, day("d", "p", 30))]), .offline(6)])
    try await store.command(in: home) { tx in
        XCTAssertEqual(try queued(tx), ["p"])
        let target = try XCTUnwrap(tx.trainingSnapshot().target)
        try tx.discardWorkout(target, stamp("discard", 40))
        XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 2)
        XCTAssertEqual(try tx.pendingKeys(.exercises), ["e", "sub"])
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryDiscardRetainsEditingWeekThroughPermissionAndRestart() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await swapLastDay(store)
        }
        do {
            let store = try WorkoutStore(url: url)
            let step = LoadTransport([.push(.exercises, ["e", "sub"]), .pull(6, [arrival(7, .days, day("d", "p", 31))]),
                                      .pull(7, [])])
            try await step.run(store, writable: [.exercises])
            try await store.command(in: home) { tx in
                XCTAssertEqual(try queued(tx), ["p"])
                XCTAssertTrue(try tx.trainingProgram("p").day("d", week: 1).plans.isEmpty)
            }
        }
        let store = try WorkoutStore(url: url)
        try await LoadTransport([.pull(7, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(7, [])]).run(store)
        try await store.command(in: home) { tx in
            let full = try tx.trainingProgram("p")
            XCTAssertEqual(full.progress.currentWeek, 1)
            XCTAssertEqual(full.day("d", week: 1).plans.map(\.id), ["e:w1:s1", "e:w1:s2"])
            XCTAssertEqual(full.day("d", week: 1).exercises.map(\.id), ["e"])
            XCTAssertTrue(full.progress.complete(day: "done", week: 1))
            XCTAssertTrue(try queued(tx).isEmpty)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
        }
    }
}

private func editingWeek(_ tx: borrowing StoreCommand, _ id: RecordKey = "p") throws -> Int? {
    try tx.db.first("""
        SELECT editing_week FROM sync_regeneration WHERE owner = ? AND space = ? AND program_id = ?
        """, tx.space.bindings + [id.binding]) { $0.optionalInteger(0).map(Int.init) } ?? nil
}

extension WorkoutStoreTests {
    func testSpaceRecoveryEarliestWeekIsScopedAndClearsOnlyOnCommit() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await swapLastDay(store)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try editingWeek(tx), 1)
                try tx.scheduleRegeneration("p")
                XCTAssertTrue(try tx.deferRegeneration("p", editingWeek: 2))
                XCTAssertEqual(try editingWeek(tx), 1)
                try tx.scheduleRegeneration("other")
                XCTAssertTrue(try tx.deferRegeneration("other", editingWeek: 4))
                XCTAssertTrue(try tx.deferRegeneration("other", editingWeek: 3))
                XCTAssertEqual(try editingWeek(tx, "other"), 3)
            }
            for (owner, space) in [(home.owner, "other"), (.account("other"), home.id)] {
                let elsewhere = try await store.switchShownSpace(owner: owner, id: space)
                try await store.command(in: elsewhere) { tx in
                    XCTAssertTrue(try queued(tx).isEmpty)
                    try tx.scheduleRegeneration("p")
                    XCTAssertTrue(try tx.deferRegeneration("p", editingWeek: 5))
                    XCTAssertEqual(try editingWeek(tx), 5)
                }
            }
            let shown = try await store.switchShownSpace(owner: home.owner, id: home.id)
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER fail_week AFTER DELETE ON sync_regeneration
                    WHEN OLD.editing_week = 1 AND EXISTS (
                        SELECT 1 FROM records WHERE id = 'e:w1:s1' AND deleted_at IS NULL AND pending IS NOT NULL
                    ) BEGIN SELECT RAISE(ABORT, 'week'); END
                    """)
            }
            do {
                try await LoadTransport([.push(.exercises, ["e", "sub"]), .pull(6, [])], in: shown).run(store)
                XCTFail("Expected interrupted settlement")
            } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "week") }
        }
        let store = try WorkoutStore(url: url)
        let shown = try await store.shownSpace()
        try await store.command(in: shown) { tx in
            XCTAssertEqual(try editingWeek(tx), 1)
            XCTAssertEqual(try editingWeek(tx, "other"), 3)
            XCTAssertTrue(try tx.trainingProgram("p").day("d", week: 1).plans.isEmpty)
            XCTAssertTrue(try tx.pendingKeys(.setPlans).isEmpty)
        }
        try await LoadTransport([.pull(6, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(6, [])],
                                in: shown).run(store)
        try await store.command(in: shown) { tx in
            XCTAssertTrue(try queued(tx).isEmpty)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_regeneration WHERE editing_week = 5"), 2)
            XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 1)
        }
    }

    func testSpaceRecoveryVersionFourDiscardBackfillsMissingWeekAndPreservesRecovery() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await swapLastDay(store)
        }
        // Recreate the v4 queue from the interrupted two-day workout.
        let db = try Database(url: url)
        try db.execute("DROP TRIGGER forget_removed_swap")
        try db.execute("DROP TRIGGER forget_removed_return_log")
        try db.execute("DROP TRIGGER forget_superseded_return_log")
        try db.execute("DROP TABLE workout_swap_slots")
        try db.execute("DROP TABLE sync_returned_plans")
        try db.execute("DROP TABLE sync_swapped_plans")
        try db.execute("ALTER TABLE sync_regeneration DROP COLUMN editing_week")
        try db.execute("DROP TABLE shared_library")
        try db.execute("DROP TABLE backup_times")
        try db.execute("DROP TABLE standalone_runs")
        try db.execute("DROP TABLE account_session")
        try db.execute("DROP TABLE restored_goals")
        try db.execute("ALTER TABLE staged DROP COLUMN revision")
        try db.execute("DROP TABLE restored_programs")
        try db.execute("DROP TABLE lifecycle_pending")
        try db.execute("DELETE FROM migrations WHERE version >= 5")
        try db.execute("INSERT INTO sync_regeneration VALUES (?, ?, 'unrelated')", home.bindings)
        // A different space has the same swap history and already got
        // its sets back. It must not reopen its completed first week.
        try db.execute("INSERT INTO sync_regeneration VALUES (?, 'history', 'p')", [.text(home.owner.namespace)])
        try db.execute("""
            INSERT INTO records(owner,record_set,space,kind,id,payload,updated_at,deleted_at,program_id,day_id)
            SELECT owner,record_set,'history',kind,id,
                CASE WHEN kind = 'setPlans' THEN json_remove(payload, '$.deletedAt') ELSE payload END,
                updated_at, CASE WHEN kind = 'setPlans' THEN NULL ELSE deleted_at END, program_id,day_id
            FROM records WHERE owner = ? AND space = ?
            """, home.bindings)
        try db.execute("CREATE TABLE sync_swapped_plans(sentinel TEXT)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 4)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM pragma_table_info('sync_regeneration')"), 3)
        try db.execute("DROP TABLE sync_swapped_plans")
        let store = try WorkoutStore(url: url)
        let copy = try Database(url: url.appendingPathExtension("v4.recovery"), readOnly: true)
        XCTAssertEqual(try copy.integer("SELECT max(version) FROM migrations"), 4)
        XCTAssertEqual(try copy.integer("SELECT count(*) FROM sync_regeneration"), 3)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM sync_regeneration WHERE editing_week IS NOT NULL"), 1)
        XCTAssertEqual(try copy.integer("SELECT count(*) FROM records WHERE pending IS NOT NULL"), 2)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try editingWeek(tx), 1)
            XCTAssertNil(try editingWeek(tx, "unrelated"))
            XCTAssertEqual(try tx.pendingKeys(.exercises), ["e", "sub"])
            XCTAssertEqual(try tx.cursor(.space)?.revision, 6)
        }
        try await LoadTransport([.push(.exercises, ["e", "sub"]), .pull(6, []),
                                 .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(6, [])]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.trainingProgram("p").day("d", week: 1).plans.map(\.id), ["e:w1:s1", "e:w1:s2"])
            XCTAssertTrue(try queued(tx).isEmpty)
        }
    }

    func testSpaceRecoveryKeptQuickSwapHidesOnlyOpenGiverSlotsUntilAuthorizedSettlement() async throws {
        let url = try temporaryStoreURL()
        try await queueKeptSwap(url)
        let store = try WorkoutStore(url: url)
        try await LoadTransport([.push(.exercises, ["e", "sub"]), .push(.setPlans, ["sub:w1:s1"]),
                                 .pull(6, []), .push(.setPlans, ["e:w1:s1"]), .pull(6, [])]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "sub:w1:s1")
            XCTAssertNil(try tx.record(.setPlans, id: "e:w1:s2")?.deletedAt)
            XCTAssertNotNil(try tx.record(.setPlans, id: "e:w1:s1")?.deletedAt)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_swapped_plans"), 0)
            XCTAssertTrue(try queued(tx).isEmpty)
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryDroppedGiverPlansRecoverEditingWeekAfterFailedPush() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await swapLastDay(store)
            let interrupted = LoadTransport([.push(.exercises, ["e", "sub"]), .pull(6, []),
                                             .push(.setPlans, ["e:w1:s1", "e:w1:s2"])]) { index, _ in
                if index == 2 { throw Interrupted.offline }
            }
            do {
                try await interrupted.run(store)
                XCTFail("Expected interrupted push")
            } catch Interrupted.offline {}
        }
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertTrue(try queued(tx).isEmpty)
                XCTAssertEqual(try tx.pendingKeys(.setPlans), ["e:w1:s1", "e:w1:s2"])
            }
            try await LoadTransport([.pull(0, [arrival(6, .days, day("d", "p", 30))]), .pull(6, [])])
                .run(store, writable: [.setLogs])
            try await store.command(in: home) { tx in
                XCTAssertEqual(try editingWeek(tx), 1)
                XCTAssertEqual(try tx.trainingProgram("p").progress.currentWeek, 2)
                XCTAssertFalse(try tx.hasPendingSpaceRows())
            }
        }
        let store = try WorkoutStore(url: url)
        try await LoadTransport([.pull(6, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(6, [])]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.trainingProgram("p").day("d", week: 1).plans.map(\.id), ["e:w1:s1", "e:w1:s2"])
            XCTAssertTrue(try queued(tx).isEmpty)
        }
    }
}

func queueKeptSwap(_ url: URL) async throws {
    let store = try WorkoutStore(url: url, initialSpace: home)
    try await ordinary(store)
    try await store.command(in: home) { tx in
        try tx.activate("p", stamp())
        try tx.addExercise(program: "p", day: "d", input: exercise, stamp("e", 1))
        try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 10))
        let target = try XCTUnwrap(tx.trainingSnapshot().target)
        try tx.logSelectedSet(target, plan: "e:w1:s2", weight: 20, reps: 10, stamp("out-of-order", 15))
        for kind in RecordSet.space.kinds {
            for id in try tx.pendingKeys(kind) { try tx.settle(kind, key: id, pending: tx.version) }
        }
    }
    try await offline(store, [.pull(5, [arrival(6, .days, day("d", "p", 30))]), .offline(6)])
    try await store.command(in: home) { tx in
        let target = try XCTUnwrap(tx.trainingSnapshot().target)
        try tx.quickSwap(target, exercise: "e", name: "Swap", startWeight: 25, stamp("sub", 40))
        XCTAssertEqual(try tx.pendingKeys(.setPlans), ["sub:w1:s1"])
        XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "sub:w1:s1")
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryGiveBackKeepsIncomingSlotForBothIDOrdersAndSwapTimings() async throws {
        for before in [true, false] {
            for name in ["a", "z"] {
                for action in ["open", "log", "edit", "no server plan"] {
                    if action == "no server plan" && !before { continue }
                    let url = try temporaryStoreURL()
                    let page = action == "no server plan" ? [arrival(6, .days, day("d", "p", 30))] : [arrival(6, .setPlans, manual)]
                    let server = GoalServer(rows: page)
                    do {
                        let store = try WorkoutStore(url: url, initialSpace: home)
                        try await store.command(in: home) { tx in
                            _ = try tx.createProgram(name: "A", weeks: 1, stamp("p", 1))
                            try tx.activate("p", stamp("active", 1))
                            try tx.addDay(program: "p", name: "D", stamp("d", 1))
                            var fields = try XCTUnwrap(exercise.fields)
                            fields["defaultSets"] = 1
                            try tx.addExercise(program: "p", day: "d", input: .object(fields), stamp("e", 1))
                            try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 10))
                            if before {
                                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                                try tx.quickSwap(target, exercise: "e", name: "Swap", startWeight: 25, stamp("sub", 20))
                            }
                            for kind in RecordSet.space.kinds {
                                for id in try tx.pendingKeys(kind) { try tx.settle(kind, key: id, pending: tx.version) }
                            }
                        }
                        if action == "no server plan" {
                            try await store.command(in: home) { tx in
                                try tx.setCursor(.space, revision: 5, knownKinds: RecordSet.space.kinds)
                            }
                        }
                        try await offline(store, [.pull(action == "no server plan" ? 5 : 0, page), .offline(6)])
                    }
                    do {
                        let store = try WorkoutStore(url: url)
                        try await store.command(in: home) { tx in
                            if !before {
                                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                                try tx.quickSwap(target, exercise: "e", name: "Swap", startWeight: 25, stamp("sub", 60))
                            }
                            let target = try XCTUnwrap(tx.trainingSnapshot().target)
                            XCTAssertEqual(try tx.unswap(target, replacement: "sub", stamp(name, 90)), "e")
                            let plan = try XCTUnwrap(tx.trainingSnapshot().workout?.next)
                            XCTAssertEqual(plan.id, "e:w1:s1")
                            XCTAssertFalse(plan.has("override"), "Do not expose staged goals early")
                            if action == "log" { try tx.logSet(plan: plan.id, weight: 20, reps: 8, stamp("log", 95)) }
                            if action == "edit" {
                                try tx.discardWorkout(XCTUnwrap(tx.trainingSnapshot().target), stamp("exit", 95))
                                try tx.setGoal(program: "p", plan: plan.id, weight: 99, reps: 7, future: false, stamp("goal", 100))
                            }
                        }
                    }
                    await server.interruptNextPush()
                    do {
                        let store = try WorkoutStore(url: url)
                        do {
                            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("later", 1100) }
                            XCTFail("Expected lost acknowledgement")
                        } catch Interrupted.offline {}
                    }
                    let store = try WorkoutStore(url: url)
                    try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("retry", 1200) }
                    let goal = await server.value(.setPlans, "e:w1:s1")
                    let writes = await server.planWrites
                    if action == "edit" || action == "no server plan" {
                        XCTAssertEqual(goal?["override"]["weight"], action == "edit" ? 99 : .null)
                        XCTAssertEqual(goal?["goalWeight"], 20)
                        XCTAssertFalse(writes.contains { $0.has("deletedAt") })
                    } else {
                        XCTAssertEqual(goal, manual)
                        XCTAssertFalse(writes.contains { $0["exerciseId"] == "e" || $0.id == "e:w1:s1" })
                    }
                    if action == "log" {
                        let remoteLog = await server.value(.setLogs, "log")
                        XCTAssertEqual(remoteLog?["setPlanId"], "e:w1:s1")
                    }
                    try await store.command(in: home) { tx in
                        XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s1"), goal)
                        XCTAssertEqual(try tx.trainingProgram("p").day("d", week: 1).plans.map(\.id), ["e:w1:s1"])
                        XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 0)
                        XCTAssertFalse(try tx.hasPendingSpaceRows())
                        XCTAssertTrue(try queued(tx).isEmpty)
                    }
                }
            }
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryKeptSwapReplaysExactIntentUntilAcknowledgedOrSuperseded() async throws {
        for scenario in ["before", "lost ack", "newer"] {
            let url = try temporaryStoreURL()
            try await queueKeptSwap(url)
            let current = try await WorkoutStore(url: url).command(in: home) { tx in
                [arrival(1, .programs, try payload(tx, .programs, "p")),
                 arrival(2, .programStates, try payload(tx, .programStates, "p")),
                 arrival(3, .setPlans, try payload(tx, .setPlans, "e:w1:s2")),
                 arrival(4, .setLogs, try payload(tx, .setLogs, "out-of-order")),
                 arrival(5, .setPlans, try payload(tx, .setPlans, "e:w1:s1")),
                 arrival(6, .days, day("d", "p", 30))]
            }
            let server = GoalServer(rows: current)
            await server.stopPlanDeletion(afterCommit: scenario == "lost ack")
            do {
                let store = try WorkoutStore(url: url)
                do {
                    try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                    XCTFail("Expected interrupted delete")
                } catch Interrupted.offline {}
                try await store.command(in: home) { tx in
                    XCTAssertEqual(try tx.pendingKeys(.setPlans), ["e:w1:s1"])
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_swapped_plans"), 1)
                }
            }
            if scenario == "newer" { await server.replacePlan(manual, at: 150) }
            await server.allowPlans(false)
            do {
                let store = try WorkoutStore(url: url)
                try await Replicator(store: store, transport: server).syncSpace(in: home, writable: [.setLogs]) { stamp() }
                try await store.command(in: home) { tx in
                    let workout = try XCTUnwrap(tx.trainingSnapshot().workout)
                    XCTAssertEqual(workout.plans.count, scenario == "newer" ? 3 : 2)
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_swapped_plans"),
                                   scenario == "before" ? 1 : 0)
                    XCTAssertEqual(workout.logs["e:w1:s2"]?.id, "out-of-order")
                    XCTAssertTrue(try tx.pendingKeys(.setPlans).isEmpty)
                }
            }
            await server.allowPlans(true)
            let store = try WorkoutStore(url: url)
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("settle", 200) }
            let writes = await server.planWrites.filter { $0.id == "e:w1:s1" }
            XCTAssertEqual(writes.count, scenario == "before" ? 2 : 1)
            XCTAssertTrue(writes.allSatisfy { $0.has("deletedAt") })
            let final = await server.value(.setPlans, "e:w1:s1")
            XCTAssertEqual(final?.has("deletedAt"), scenario != "newer")
            let logged = await server.value(.setPlans, "e:w1:s2")
            let originalLog = await server.value(.setLogs, "out-of-order")
            let replacement = await server.value(.setPlans, "sub:w1:s1")
            XCTAssertEqual(logged, current[2]["data"])
            XCTAssertEqual(originalLog, current[3]["data"])
            XCTAssertEqual(replacement?["exerciseId"], "sub")
            try await store.command(in: home) { tx in
                let workout = try XCTUnwrap(tx.trainingSnapshot().workout)
                XCTAssertEqual(workout.logs["e:w1:s2"]?.id, "out-of-order")
                if scenario == "newer" {
                    XCTAssertEqual(workout.plans.count, 3)
                    XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s1")["override"]["weight"], 80)
                } else {
                    XCTAssertEqual(Set(workout.plans.map(\.id)), ["e:w1:s2", "sub:w1:s1"])
                }
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_swapped_plans"), 0)
                XCTAssertTrue(try queued(tx).isEmpty)
                XCTAssertFalse(try tx.hasPendingSpaceRows())
            }
        }
    }
}

extension GoalServer {
    func replacePlan(_ value: RecordValue, at time: Int64) {
        var fields = value.fields ?? [:]
        fields["updatedAt"] = .integer(time)
        rows.removeAll { $0["kind"] == "setPlans" && $0.id == value.id }
        revision += 1
        rows.append(arrival(revision, .setPlans, .object(fields)))
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryVersionFiveSwapRollsBackMigrationAndAcknowledgement() async throws {
        let url = try temporaryStoreURL()
        try await queueKeptSwap(url)
        let db = try Database(url: url)
        try db.execute("DROP TRIGGER forget_removed_swap")
        try db.execute("DROP TRIGGER forget_removed_return_log")
        try db.execute("DROP TRIGGER forget_superseded_return_log")
        try db.execute("DROP TABLE workout_swap_slots")
        try db.execute("DROP TABLE sync_returned_plans")
        try db.execute("DROP INDEX swapped_slot")
        try db.execute("ALTER TABLE sync_swapped_plans DROP COLUMN source")
        try db.execute("DROP TABLE shared_library")
        try db.execute("DROP TABLE backup_times")
        try db.execute("DROP TABLE standalone_runs")
        try db.execute("DROP TABLE account_session")
        try db.execute("DROP TABLE restored_goals")
        try db.execute("ALTER TABLE staged DROP COLUMN revision")
        try db.execute("DROP TABLE restored_programs")
        try db.execute("DROP TABLE lifecycle_pending")
        try db.execute("DELETE FROM migrations WHERE version >= 6")
        try db.execute("CREATE TABLE sync_returned_plans(sentinel TEXT)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 5)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM sync_swapped_plans"), 1)
        try db.execute("DROP TABLE sync_returned_plans")
        do {
            let store = try WorkoutStore(url: url)
            let copy = try Database(url: url.appendingPathExtension("v5.recovery"), readOnly: true)
            XCTAssertEqual(try copy.integer("SELECT max(version) FROM migrations"), 5)
            XCTAssertEqual(try copy.integer("SELECT count(*) FROM sync_swapped_plans"), 1)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.trainingSnapshot().workout?.plans.count, 2)
                XCTAssertEqual(try tx.db.integer("SELECT count(source) FROM sync_swapped_plans"), 1)
            }
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER abort_ack AFTER DELETE ON sync_swapped_plans
                    WHEN EXISTS (SELECT 1 FROM records WHERE id = OLD.plan_id AND deleted_at IS NOT NULL
                        AND pending IS NULL) BEGIN SELECT RAISE(ABORT, 'ack'); END
                    """)
            }
            do {
                try await LoadTransport([.push(.exercises, ["e", "sub"]), .push(.setPlans, ["sub:w1:s1"]),
                                         .pull(6, []), .push(.setPlans, ["e:w1:s1"])]).run(store)
                XCTFail("Expected interrupted acknowledgement")
            } catch StoreError.sqlite(_, _, let reason) { XCTAssertEqual(reason, "ack") }
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.pendingKeys(.setPlans), ["e:w1:s1"])
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_swapped_plans"), 1)
            XCTAssertEqual(try editingWeek(tx), 1)
        }
        var fields = try XCTUnwrap(manual.fields)
        fields["updatedAt"] = 300
        let later = JSON.object(fields)
        try await LoadTransport([.push(.setPlans, ["e:w1:s1"]), .pull(6, [arrival(7, .setPlans, later)]),
                                 .pull(7, [])]) { step, _ in
            if step == 1 {
                try await store.command(in: home) { tx in
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_swapped_plans"), 0)
                }
            }
        }.run(store)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.trainingSnapshot().workout?.plans.count, 3)
            XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s1"), later)
            XCTAssertTrue(try queued(tx).isEmpty)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
        }
    }
}

func swapBeforeLoad(_ store: WorkoutStore, count: Int, moved: Int, staged: Bool) async throws -> RecordValue {
    try await store.command(in: home) { tx in
        _ = try tx.createProgram(name: "A", weeks: 1, stamp("p", 1))
        try tx.activate("p", stamp("active", 1))
        try tx.addDay(program: "p", name: "D", stamp("d", 1))
        var fields = try XCTUnwrap(exercise.fields)
        fields["defaultSets"] = .integer(Int64(count))
        try tx.addExercise(program: "p", day: "d", input: .object(fields), stamp("e", 1))
        try tx.startWorkout(program: "p", day: "d", week: 1, stamp("start", 10))
        if count == 2 {
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.logSelectedSet(target, plan: SlotID.plan("e", week: 1, set: 3 - moved),
                                  weight: 20, reps: 10, stamp("first", 15))
        }
        let target = try XCTUnwrap(tx.trainingSnapshot().target)
        try tx.quickSwap(target, exercise: "e", name: "Swap", startWeight: 25, stamp("sub", 20))
        if !staged { try tx.setCursor(.space, revision: 5, knownKinds: RecordSet.space.kinds) }
        for kind in RecordSet.space.kinds {
            for id in try tx.pendingKeys(kind) { try tx.settle(kind, key: id, pending: tx.version) }
        }
        let deleted = try payload(tx, .setPlans, SlotID.plan("e", week: 1, set: moved))
        XCTAssertEqual(deleted["deletedAt"], 20)
        return deleted
    }
}

func manualSlot(_ n: Int, exercise: RecordKey = "e") throws -> RecordValue {
    var fields = try XCTUnwrap(manual.fields)
    fields["exerciseId"] = .stringUnits(exercise)
    fields["id"] = .stringUnits(SlotID.plan(exercise, week: 1, set: n))
    fields["setNumber"] = .integer(Int64(n))
    return .object(fields)
}

extension WorkoutStoreTests {
    func testSpaceRecoveryOriginalSlotsSurviveReplayedSwapDeletionAndLiveGoal() async throws {
        for (count, moved) in [(1, 1), (2, 1), (2, 2)] {
            for staged in [false, true] {
                for replayDeletion in [true, false] {
                    for log in [false, true] {
                        let url = try temporaryStoreURL()
                        let slot = SlotID.plan("e", week: 1, set: moved)
                        let expected = Set((1...count).map { SlotID.plan("e", week: 1, set: $0) })
                        let incoming: JSON
                        let server: GoalServer
                        do {
                            let store = try WorkoutStore(url: url, initialSpace: home)
                            let removed = try await swapBeforeLoad(store, count: count, moved: moved, staged: staged)
                            incoming = try replayDeletion ? removed : manualSlot(moved)
                            let trigger = try arrival(6, .setPlans, manualSlot(1, exercise: "other"))
                            let target = arrival(7, .setPlans, incoming)
                            let first = staged ? [trigger, target] : [arrival(6, .days, day("d", "p", 30))]
                            server = GoalServer(rows: staged ? first : first + [target])
                            try await offline(store, [.pull(staged ? 0 : 5, first), .offline(staged ? 7 : 6)])
                        }
                        do {
                            let store = try WorkoutStore(url: url)
                            try await store.command(in: home) { tx in
                                let target = try XCTUnwrap(tx.trainingSnapshot().target)
                                try tx.unswap(target, replacement: "sub", stamp("return", 100))
                                let day = try XCTUnwrap(tx.trainingSnapshot().workout)
                                XCTAssertEqual(Set(day.plans.map(\.id)), expected)
                                XCTAssertEqual(day.next?.id, slot)
                                if log { try tx.logSet(plan: slot, weight: 25, reps: 9, stamp("returned-log", 120)) }
                            }
                        }
                        await server.interruptNextPush()
                        do {
                            let store = try WorkoutStore(url: url)
                            do {
                                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("fresh", 1100) }
                                XCTFail("Expected lost acknowledgement")
                            } catch Interrupted.offline {}
                        }
                        let store = try WorkoutStore(url: url)
                        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("retry", 1200) }
                        let remote = await server.value(.setPlans, slot)
                        let writes = await server.planWrites
                        XCTAssertEqual(remote?.id, slot)
                        XCTAssertEqual(remote?.has("deletedAt"), false)
                        if !replayDeletion {
                            XCTAssertEqual(remote, incoming)
                            XCTAssertTrue(writes.isEmpty)
                        } else {
                            XCTAssertTrue(writes.allSatisfy { $0.id == slot && !$0.has("deletedAt") })
                        }
                        if log {
                            let saved = await server.value(.setLogs, "returned-log")
                            XCTAssertEqual(saved?["setPlanId"].key, slot)
                        }
                        try await store.command(in: home) { tx in
                            let day = try XCTUnwrap(tx.trainingSnapshot().workout)
                            XCTAssertEqual(Set(day.plans.map(\.id)), expected)
                            XCTAssertEqual(day.plans.count, count)
                            XCTAssertEqual(day.logs.count, log ? count : count - 1)
                            XCTAssertEqual(day.next?.id, log ? nil : slot)
                            if log {
                                XCTAssertEqual(day.logs[slot]?.id, "returned-log")
                                let history = try tx.workoutHistory(LocalDates(calendar: .current))
                                XCTAssertEqual(history.days.first?.1.first?["sets"].int, count)
                            }
                            XCTAssertEqual(try payload(tx, .setPlans, slot), remote)
                            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 0)
                            XCTAssertFalse(try tx.hasPendingSpaceRows())
                            XCTAssertTrue(try queued(tx).isEmpty)
                        }
                    }
                }
            }
        }
    }
}


extension WorkoutStoreTests {
    func testSpaceRecoverySeparateDeletionNeverRevivesOldIDOrLosesNewLog() async throws {
        for staged in [false, true] {
            for log in [false, true] {
                let url = try temporaryStoreURL()
                let server: GoalServer
                let different: JSON = ["id": "e:w1:s1", "updatedAt": 300, "deletedAt": 300]
                do {
                    let store = try WorkoutStore(url: url, initialSpace: home)
                    _ = try await swapBeforeLoad(store, count: 1, moved: 1, staged: staged)
                    let trigger = staged ? try arrival(6, .setPlans, manualSlot(1, exercise: "other"))
                                         : arrival(6, .days, day("d", "p", 30))
                    let incoming = [trigger, arrival(7, .setPlans, different)]
                    server = GoalServer(rows: incoming)
                    try await offline(store, [.pull(staged ? 0 : 5, [trigger]), .offline(6)])
                    try await store.command(in: home) { tx in
                        try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "sub", stamp("return", 100))
                        if log { try tx.logSet(plan: "e:w1:s1", weight: 20, reps: 10, stamp("mine", 120)) }
                    }
                }
                let store = try WorkoutStore(url: url)
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("new-id", 1100) }
                let original = await server.value(.setPlans, "e:w1:s1")
                let writes = await server.planWrites
                let saved = await server.value(.setLogs, "mine")
                XCTAssertEqual(original, different)
                XCTAssertEqual(writes.map(\.id), ["new-id"])
                if log { XCTAssertEqual(saved?["setPlanId"], "new-id") }
                try await store.command(in: home) { tx in
                    XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s1"), different)
                    let day = try XCTUnwrap(tx.trainingSnapshot().workout)
                    XCTAssertEqual(day.plans.map(\.id), ["new-id"])
                    XCTAssertEqual(day.next?.id, log ? nil : "new-id")
                    XCTAssertEqual(day.logs.count, log ? 1 : 0)
                    XCTAssertTrue(try queued(tx).isEmpty)
                    XCTAssertFalse(try tx.hasPendingSpaceRows())
                }
            }
        }
    }

    func testSpaceRecoveryNewerHighNumberedServerGoalSurvivesKeptSwapAndRepeatedSettlement() async throws {
        for staged in [true, false] {
            let url = try temporaryStoreURL()
            let higher = try manualSlot(2)
            let server = GoalServer(rows: [arrival(6, .days, day("d", "p", 30)), arrival(7, .setPlans, higher)])
            do {
                let store = try WorkoutStore(url: url, initialSpace: home)
                _ = try await swapBeforeLoad(store, count: 2, moved: 2, staged: staged)
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("settle", 200) }
            }
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                let snapshot = try tx.trainingSnapshot()
                XCTAssertEqual(snapshot.workout?.logs["e:w1:s1"]?.id, "first")
                XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s2"), higher)
                try tx.logSelectedSet(XCTUnwrap(snapshot.target), plan: "sub:w1:s1", weight: 25, reps: 10, stamp("extra", 300))
            }
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("again", 400) }
            let writes = await server.planWrites
            let winner = await server.value(.setPlans, "e:w1:s2")
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(winner, higher)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s2"), higher)
                XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "e:w1:s2")
                XCTAssertTrue(try queued(tx).isEmpty)
            }
        }
    }

    func testSpaceRecoveryRefusalRetiresSwapIntentAndReturnedDraft() async throws {
        let refusal: JSON = ["kind": "setPlans", "id": "e:w1:s1", "rev": 0, "refused": "denied"]
        for giveBack in [false, true] {
            let url = try temporaryStoreURL()
            if giveBack {
                let store = try WorkoutStore(url: url, initialSpace: home)
                let removed = try await swapBeforeLoad(store, count: 1, moved: 1, staged: true)
                try await offline(store, [.pull(0, [arrival(6, .setPlans, removed)]), .offline(6)])
                try await store.command(in: home) { tx in
                    try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "sub", stamp("back", 90))
                }
                try await LoadTransport([.pull(6, []), .push(.exercises, ["e", "sub"]),
                                         .push(.setPlans, ["e:w1:s1"], reply: [refusal]), .pull(6, [])]).run(store)
            } else {
                try await queueKeptSwap(url)
                let store = try WorkoutStore(url: url)
                try await LoadTransport([.push(.exercises, ["e", "sub"]), .push(.setPlans, ["sub:w1:s1"]),
                                         .pull(6, []), .push(.setPlans, ["e:w1:s1"], reply: [refusal]),
                                         .pull(6, [])]).run(store)
            }
            let store = try WorkoutStore(url: url)
            try await LoadTransport([.pull(6, [])]).run(store)
            try await store.command(in: home) { tx in
                XCTAssertEqual(try tx.record(.setPlans, id: "e:w1:s1")?.refused, "denied")
                XCTAssertFalse(try tx.hasPendingSpaceRows())
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_swapped_plans"), 0)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM sync_returned_plans"), 0)
                XCTAssertTrue(try queued(tx).isEmpty)
            }
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoverySwapSlotMigrationRetriesWithLiveLinkAndWithoutInventingDeletions() async throws {
        let url = try temporaryStoreURL()
        try await queueKeptSwap(url)
        let db = try Database(url: url)
        try db.execute("DROP TRIGGER forget_removed_swap")
        try db.execute("DROP TRIGGER forget_removed_return_log")
        try db.execute("DROP TRIGGER forget_superseded_return_log")
        try db.execute("DROP TABLE workout_swap_slots")
        try db.execute("DROP INDEX returned_slot")
        try db.execute("ALTER TABLE sync_returned_plans DROP COLUMN promote")
        try db.execute("ALTER TABLE sync_returned_plans DROP COLUMN local_log")
        try db.execute("ALTER TABLE sync_returned_plans DROP COLUMN deletion")
        try db.execute("DROP TABLE shared_library")
        try db.execute("DROP TABLE backup_times")
        try db.execute("DROP TABLE standalone_runs")
        try db.execute("DROP TABLE account_session")
        try db.execute("DROP TABLE restored_goals")
        try db.execute("ALTER TABLE staged DROP COLUMN revision")
        try db.execute("DROP TABLE restored_programs")
        try db.execute("DROP TABLE lifecycle_pending")
        try db.execute("DELETE FROM migrations WHERE version >= 7")
        try db.execute("CREATE TABLE workout_swap_slots(sentinel INTEGER)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 6)
        try db.execute("DROP TABLE workout_swap_slots")
        let store = try WorkoutStore(url: url)
        let saved = try Database(url: url.appendingPathExtension("v6.recovery"), readOnly: true)
        XCTAssertEqual(try saved.integer("SELECT max(version) FROM migrations"), 6)
        XCTAssertEqual(try saved.integer("SELECT count(*) FROM sync_swapped_plans"), 1)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM workout_swap_slots WHERE deletion IS NULL"), 1)
            try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "sub", stamp("return", 100))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "e:w1:s1")
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM workout_swap_slots"), 0)
        }
    }

    func testSpaceRecoveryReturnedSlotRollbackPreservesDraftLogAndExactDeletionForRetry() async throws {
        let url = try temporaryStoreURL()
        let server: GoalServer
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            let removed = try await swapBeforeLoad(store, count: 2, moved: 1, staged: true)
            let page = [arrival(6, .setPlans, removed)]
            server = GoalServer(rows: page)
            try await offline(store, [.pull(0, page), .offline(6)])
            try await store.command(in: home) { tx in
                try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "sub", stamp("return", 100))
                try tx.logSet(plan: "e:w1:s1", weight: 20, reps: 9, stamp("new-log", 110))
            }
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER stop_return AFTER UPDATE OF promote ON sync_returned_plans
                    WHEN NEW.promote = 0 AND EXISTS (SELECT 1 FROM records WHERE kind = 'setPlans' AND id = OLD.plan_id
                        AND pending IS NOT NULL) BEGIN SELECT RAISE(ABORT, 'returned'); END
                    """)
            }
            do {
                try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp() }
                XCTFail("Expected rollback")
            } catch StoreError.sqlite(_, _, let reason) { XCTAssertEqual(reason, "returned") }
            let writes = await server.writes
            XCTAssertEqual(writes, 0)
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(tx.spaceAvailability, .localPrograms)
            XCTAssertTrue(try tx.pendingKeys(.setPlans).isEmpty)
            XCTAssertEqual(try tx.pendingKeys(.setLogs), ["new-log"])
            XCTAssertEqual(try tx.db.integer("""
                SELECT count(*) FROM sync_returned_plans WHERE deletion IS NOT NULL AND local_log IS NOT NULL
                """), 1)
            XCTAssertNil(try tx.trainingSnapshot().workout?.next)
        }
        try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("retry", 1200) }
        let log = await server.value(.setLogs, "new-log")
        let plan = await server.value(.setPlans, "e:w1:s1")
        XCTAssertEqual(log?["setPlanId"], "e:w1:s1")
        XCTAssertEqual(plan?.has("deletedAt"), false)
        try await store.command(in: home) { tx in
            let day = try XCTUnwrap(tx.trainingSnapshot().workout)
            XCTAssertEqual(day.plans.count, 2)
            XCTAssertEqual(day.logs.count, 2)
            XCTAssertNil(day.next)
            XCTAssertTrue(try queued(tx).isEmpty)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
        }
    }
}

extension WorkoutStoreTests {
    func testSpaceRecoveryAlreadyObservedForeignDeletionIsNotClaimedOnGiveBack() async throws {
        for staged in [true, false] {
            let url = try temporaryStoreURL()
            let other: JSON = ["id": "e:w1:s1", "deletedAt": 250, "updatedAt": 250]
            let first = staged ? try arrival(6, .setPlans, manualSlot(1, exercise: "other"))
                               : arrival(6, .days, day("d", "p", 30))
            let page = [first, arrival(7, .setPlans, other)]
            let server = GoalServer(rows: page)
            do {
                let store = try WorkoutStore(url: url, initialSpace: home)
                _ = try await swapBeforeLoad(store, count: 2, moved: 1, staged: staged)
                try await offline(store, [.pull(staged ? 0 : 5, page), .offline(7)])
                try await store.command(in: home) { tx in
                    try tx.unswap(XCTUnwrap(tx.trainingSnapshot().target), replacement: "sub", stamp("fresh", 300))
                    let open = try XCTUnwrap(tx.trainingSnapshot().workout?.next)
                    XCTAssertEqual(open["setNumber"], 1)
                    XCTAssertNotEqual(open.id, "e:w1:s1")
                    try tx.logSet(plan: open.id, weight: 20, reps: 10, stamp("mine", 310))
                }
            }
            let store = try WorkoutStore(url: url)
            try await Replicator(store: store, transport: server).syncSpace(in: home) { stamp("retry", 1200) }
            let original = await server.value(.setPlans, "e:w1:s1")
            let log = await server.value(.setLogs, "mine")
            XCTAssertEqual(original, other)
            XCTAssertEqual(log?["setPlanId"], "fresh")
            try await store.command(in: home) { tx in
                XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s1"), other)
                let day = try XCTUnwrap(tx.trainingSnapshot().workout)
                XCTAssertEqual(day.plans.count, 2)
                XCTAssertEqual(day.logs.count, 2)
                XCTAssertNil(day.next)
            }
        }
    }
}
