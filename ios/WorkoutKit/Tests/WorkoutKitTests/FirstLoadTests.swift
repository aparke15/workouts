import SQLite3
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

private typealias JSON = RecordValue
let home = ShownSpace(owner: .account("sam"), id: "personal")
enum Interrupted: Error { case offline, unexpectedRequest }

private struct FixedID: IDSource {
    let id: String
    func nextID() -> String { id }
}

func stamp(_ id: String = "new", _ at: Int64 = 100) -> TrainingWrite {
    TrainingWrite(at: at, ids: FixedID(id: id))
}

func block(_ id: String, _ updated: Int64 = 10) -> RecordValue {
    ["id": .string(id), "name": .string(id), "weeks": 1, "isTemplate": false, "updatedAt": .integer(updated)]
}

func day(_ id: String, _ program: String, _ updated: Int64 = 10) -> RecordValue {
    ["id": .string(id), "programId": .string(program), "name": "A",
     "type": "strength", "order": 0, "updatedAt": .integer(updated)]
}

func arrival(_ rev: Int64, _ kind: RecordKind, _ data: RecordValue) -> RecordValue {
    XCTAssertTrue(kind.isValid(data))
    return ["rev": .integer(rev), "kind": .string(kind.rawValue), "id": data["id"],
            "updated_at": data["updatedAt"], "data": data]
}

let exercise: RecordValue = [
    "id": "e", "programId": "p", "dayId": "d", "order": 0, "activeFromWeek": 1,
    "name": "Row", "metric": "weight_reps", "defaultSets": 2, "repRange": "8-12",
    "startWeight": 20, "restSeconds": 60, "weekSetCounts": [:], "updatedAt": 10,
    "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
]
let manual: RecordValue = [
    "id": "e:w1:s1", "programId": "p", "exerciseId": "e", "week": 1, "setNumber": 1,
    "goalWeight": 20, "goalReps": 12, "override": ["weight": 80, "reps": 5, "propagate": false], "updatedAt": 50,
]
let pages: [[RecordValue]] = [
    [arrival(1, .programs, block("p")), arrival(2, .days, day("d", "p")), arrival(3, .exercises, exercise)],
    [arrival(4, .setPlans, manual)],
    [arrival(5, .programStates, ["id": "p", "programId": "p", "status": "active", "updatedAt": 30])],
]

actor LoadTransport: SyncTransport {
    enum Step: Sendable {
        case pull(Int, [RecordValue])
        case offline(Int)
        case push(RecordKind, [String], reply: [RecordValue] = [])
    }
    let steps: [Step]
    let shown: ShownSpace
    let pullVersion: Int64?
    let before: @Sendable (Int, RecordValue) async throws -> Void
    var index = 0

    init(_ steps: [Step], in shown: ShownSpace = home, pullVersion: Int64? = nil,
         before: @escaping @Sendable (Int, RecordValue) async throws -> Void = { _, _ in }) {
        self.steps = steps
        self.shown = shown
        self.pullVersion = pullVersion
        self.before = before
    }

    func send(_ request: Data, in space: ShownSpace, set: RecordSet) async throws -> Data {
        XCTAssertEqual(set, .space)
        XCTAssertEqual(space, shown)
        let call = try RecordValue(json: request)
        let n = index
        guard steps.indices.contains(n) else { throw Interrupted.unexpectedRequest }
        index += 1
        switch steps[n] {
        case .pull(let after, _), .offline(let after):
            var expected: RecordValue.Fields = [
                "table": "records", "after": .integer(Int64(after)), "limit": 1000,
                "kinds": .strings(RecordSet.space.kinds.map(\.rawValue)),
            ]
            if let pullVersion { expected["version"] = .integer(pullVersion) }
            XCTAssertEqual(call, .object(expected))
        case .push(let kind, let ids, _):
            XCTAssertEqual(call["rpc"], "push_records")
            let rows = try XCTUnwrap(call["rows"].elements)
            XCTAssertEqual(rows.compactMap { $0["id"].text }, ids)
            for row in rows {
                XCTAssertEqual(row["kind"], .string(kind.rawValue))
                XCTAssertEqual(row["id"], row["data"]["id"])
                XCTAssertEqual(row["updated_at"], row["data"]["updatedAt"])
            }
        }
        try await before(n, call)
        switch steps[n] {
        case .pull(_, let rows): return try RecordValue.array(rows).jsonData()
        case .offline: throw Interrupted.offline
        case .push(_, _, let reply): return try RecordValue.array(reply).jsonData()
        }
    }

    func run(_ store: WorkoutStore, writable: Set<RecordKind>? = nil) async throws {
        defer { XCTAssertEqual(index, steps.count) }
        try await Replicator(store: store, transport: self).syncSpace(in: shown, writable: writable) { stamp() }
    }
}

func offline(_ store: WorkoutStore, _ steps: [LoadTransport.Step]) async throws {
    do {
        try await LoadTransport(steps).run(store)
        XCTFail("Expected offline interruption")
    } catch Interrupted.offline {}
}

private func checkLoaded(_ store: WorkoutStore, staged: Bool) async throws {
    let retry = LoadTransport([.pull(5, []), .push(.setPlans, ["e:w1:s2"]), .pull(5, [])]) { n, _ in
        if n == 1 {
            try await store.command(in: home) { tx in
                XCTAssertEqual(tx.spaceAvailability, .ready)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 0)
                XCTAssertEqual(try tx.pendingKeys(.setPlans), ["e:w1:s2"])
                XCTAssertEqual(try tx.trainingSnapshot().program?.program.id, "p")
            }
        }
    }
    try await retry.run(store)
    try await store.command(in: home) { tx in
        let saved = try XCTUnwrap(tx.record(.setPlans, id: "e:w1:s1"))
        XCTAssertEqual(try JSON(json: Data(saved.payload.utf8)), manual)
        XCTAssertNil(saved.pending)
        XCTAssertEqual(try tx.record(.setPlans, id: "e:w1:s2")?.updatedAt, 100)
        XCTAssertFalse(try tx.hasPendingSpaceRows())
        XCTAssertEqual(try tx.cursor(.space)?.revision, 5)
        XCTAssertEqual(try tx.record(.programs, id: "mine") != nil, staged)
    }
}

private func checkPartial(_ store: WorkoutStore, staged: Bool, cursor: Int64) async throws {
    try await store.command(in: home) { tx in
        XCTAssertEqual(try tx.cursor(.space)?.revision, cursor)
        XCTAssertEqual(tx.spaceAvailability, staged ? .localPrograms : .locked)
        XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), staged ? cursor : 0)
        XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE program_id = 'p'"), staged ? 0 : cursor)
        XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind = 'setPlans' AND pending IS NOT NULL"), 0)
        if staged {
            XCTAssertNil(try tx.record(.programs, id: "p"))
            XCTAssertEqual(try tx.trainingProgram("mine").program.id, "mine")
        } else {
            XCTAssertThrowsError(try tx.record(.programs, id: "p"))
            XCTAssertThrowsError(try tx.trainingSnapshot())
        }
    }
}

extension WorkoutStoreTests {
    func testFirstLoadHalfPulledGoalIsHiddenAndLockedUntilRegeneration() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        let other = try WorkoutStore(url: url)
        try await other.installRestoreSession(accountID: "sam", membership: .trainer(spaceID: home.id, personal: true), in: home)
        let file = try BackupRules.phoneSnapshot([.programs: [block("old")]], at: 1).jsonData()
        let choice = RestoreSelection.section(0, includeAccount: false)
        let preview = try await other.previewRoleRestore(file, in: home, selection: choice, now: 100)
        try await offline(store, [.pull(0, pages[0]), .offline(3)])
        try await checkPartial(other, staged: false, cursor: 3)
        try await other.command(in: home) { tx in
            XCTAssertThrowsError(try tx.trainingProgram("p"))
            XCTAssertThrowsError(try tx.workoutHistory(LocalDates(calendar: .current)))
            XCTAssertThrowsError(try tx.pastOneOffs())
            XCTAssertThrowsError(try tx.write(.exercises, exercise))
            XCTAssertThrowsError(try tx.revise(.exercises, exercise, stamp()) { $0["defaultSets"] = 3 })
            XCTAssertThrowsError(try tx.regenerate("p", stamp()))
            XCTAssertThrowsError(try tx.createProgram(name: "too early", weeks: 1, stamp()))
            XCTAssertThrowsError(try tx.startOneOff(name: "too early", stamp()))
            XCTAssertThrowsError(try tx.setActiveSession(Data([1])))
            XCTAssertThrowsError(try tx.saveUndo(Data()))
            XCTAssertThrowsError(try tx.acceptRemote(.programs, data: block("leak")))
            XCTAssertThrowsError(try tx.settle(.programs, id: "p", pending: 1))
            XCTAssertThrowsError(try tx.setCursor(.space, revision: 90, knownKinds: []))
            XCTAssertThrowsError(try tx.settlePull(mayWritePlans: true) { stamp() })
            XCTAssertThrowsError(try tx.mergeStaged { _, _ in XCTFail("Unexpected staged read") })
            XCTAssertThrowsError(try tx.checkRestoreReady()) { XCTAssertEqual($0 as? PhoneBackupError, .loading) }
            try tx.write(.accountSettings, ["id": "settings", "updatedAt": 5, "unit": "kg"])
            XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["settings"])
        }
        do {
            _ = try await other.previewRoleRestore(file, in: home, selection: choice, now: 100)
            XCTFail("Unexpected preview")
        } catch PhoneBackupError.loading {}
        do {
            _ = try await other.confirmRoleRestore(preview, confirmedOwner: "sam", selection: choice, stamp())
            XCTFail("Unexpected restore")
        } catch PhoneBackupError.loading {}
        do {
            _ = try await other.exportPhoneBackup(in: home, at: 100)
            XCTFail("Unexpected backup")
        } catch PhoneBackupError.unsupportedDestination {}
        do {
            _ = try await Replicator(store: other, transport: LoadTransport([])).replicate(.space, in: home)
            XCTFail("Ordinary pass bypassed loading")
        } catch ReplicationError.loading {}
        try await offline(other, [.pull(3, pages[1]), .pull(4, pages[2]), .offline(5)])
        try await checkLoaded(store, staged: false)
        try await store.command(in: home) { tx in
            try tx.revise(.exercises, exercise, stamp()) { $0["defaultSets"] = 3 }
            try tx.regenerate("p", stamp())
            XCTAssertEqual(try tx.pendingKeys(.setPlans), ["e:w1:s3"])
            let saved = try XCTUnwrap(tx.record(.setPlans, id: "e:w1:s1"))
            XCTAssertEqual(try JSON(json: Data(saved.payload.utf8)), manual)
        }
    }
}

extension WorkoutStoreTests {
    func testFirstLoadStagingEligibilityArrivalsAndSharedOneOffAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await store.command(in: home) { tx in
                try tx.acceptRemote(.programs, data: block("mine"))
                try tx.acceptRemote(.days, data: day("old", "mine"))
                try tx.acceptRemote(.programStates, data: ["id": "mine", "programId": "mine", "updatedAt": 1, "status": "active"])
            }
            // A day can arrive before its renamed program. A newer active
            // state and the shared one-offs ID must stay out of local reads.
            try await offline(store, [.pull(0, [
                arrival(1, .days, day("remote", "p")),
                arrival(2, .programs, block("one-offs")),
                arrival(3, .days, day("elsewhere", "one-offs")),
                arrival(4, .programStates, ["id": "p", "programId": "p", "updatedAt": 30, "status": "active"]),
                arrival(5, .days, ["id": "orphan", "deletedAt": 2, "updatedAt": 3]),
            ]), .offline(5)])
        }
        do {
            let store = try WorkoutStore(url: url)
            try await store.command(in: home) { tx in
                XCTAssertEqual(tx.spaceAvailability, .localPrograms)
                XCTAssertThrowsError(try tx.checkRestoreReady()) { XCTAssertEqual($0 as? PhoneBackupError, .loading) }
                XCTAssertEqual(try tx.trainingSnapshot().program?.program.id, "mine")
                XCTAssertNil(try tx.record(.days, id: "remote"))
                XCTAssertNil(try tx.record(.programs, id: "one-offs"))
                XCTAssertTrue(try tx.workoutHistory(LocalDates(calendar: .current)).days.isEmpty)
                XCTAssertThrowsError(try tx.createProgram(name: "collision", weeks: 1, stamp("p")))
                XCTAssertThrowsError(try tx.write(.programs, block("fresh"))) // put is not add
                XCTAssertThrowsError(try tx.write(.days, day("remote", "mine")))
                XCTAssertThrowsError(try tx.write(.days, day("orphan", "mine")))
                XCTAssertThrowsError(try tx.write(.days, day("new", "p")))
                XCTAssertEqual(try tx.createProgram(name: "here", weeks: 1, stamp("made")), "made")
                XCTAssertThrowsError(try tx.write(.days, day("old", "made")))
                XCTAssertEqual(try tx.addDay(program: "mine", name: "new", stamp("mine-day")), "mine-day")
                XCTAssertEqual(try tx.startOneOff(name: "here", stamp("here")), "here")
                XCTAssertEqual(try tx.trainingProgram("one-offs").progress.days.map(\.id), ["here"])
            }
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.session()?.programId, "one-offs")
            try tx.write(.days, day("made-day", "made"))
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.addWorkoutExercise(target, input: exercise, stamp("local"))
            let next = try XCTUnwrap(tx.trainingSnapshot().target)
            try tx.quickSwap(next, exercise: "local", name: "Swap", startWeight: 25, stamp("swap"))
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "swap:w1:s1")
            try tx.logSet(plan: "swap:w1:s1", weight: 25, reps: 10, stamp("log"))
        }
        let load = LoadTransport([
            .pull(5, [arrival(6, .programs, block("p"))]), .pull(6, []),
            .push(.programs, ["made", "one-offs"]), .push(.days, ["here", "made-day", "mine-day"]),
            .push(.exercises, ["local", "swap"]),
            .push(.setPlans, ["local:w1:s1", "local:w1:s2", "swap:w1:s1", "swap:w1:s2"]),
            .push(.setLogs, ["log"]), .pull(6, []),
        ])
        try await load.run(store)
        try await store.command(in: home) { tx in
            XCTAssertEqual(tx.spaceAvailability, .ready)
            XCTAssertEqual(try tx.trainingSnapshot().session?.dayId, "here")
            XCTAssertEqual(try tx.trainingProgram("one-offs").progress.days.map(\.id).sorted(), ["elsewhere", "here"])
            XCTAssertEqual(try tx.activeProgramID(), "p")
            XCTAssertEqual(try tx.trainingProgram("p").progress.days.map(\.id), ["remote"])
            XCTAssertEqual(try tx.record(.setLogs, id: "log")?.dirty, false)
            XCTAssertFalse(try tx.hasPendingSpaceRows())
        }
    }

    func testFirstLoadMergeUsesLatestEditsRefusalsAndNewerManualGoal() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: home)
        try await store.command(in: home) { tx in
            for id in ["equal", "newer", "p", "edited", "tied"] { try tx.write(.programs, block(id)) }
            for id in ["equal", "newer"] { try tx.settle(.programs, id: id, pending: tx.version, refused: "denied") }
            try tx.write(.days, day("d", "p"))
            try tx.write(.exercises, exercise)
            try tx.regenerate("p", stamp("old", 10))
        }
        let load = LoadTransport([
            .pull(0, [arrival(1, .programs, block("equal")), arrival(2, .programs, block("newer", 15)),
                      arrival(3, .programs, block("edited", 20)), arrival(4, .programs, block("p", 20)),
                      arrival(5, .programs, block("tied")), arrival(6, .setPlans, manual)]),
            .pull(6, []), .push(.programs, ["edited", "tied"]), .push(.days, ["d"]),
            .push(.exercises, ["e"]), .push(.setPlans, ["e:w1:s2"]), .pull(6, []),
        ]) { step, call in
            if step == 1 {
                try await store.command(in: home) { tx in
                    XCTAssertEqual(try tx.record(.setPlans, id: "e:w1:s1")?.updatedAt, 10)
                    try tx.write(.programs, block("edited", 30))
                }
            } else if step == 2 {
                XCTAssertEqual(call["rows"].elements?.first?["data"], block("edited", 30))
                try await store.command(in: home) { tx in
                    XCTAssertEqual(try tx.record(.programs, id: "equal")?.refused, "denied")
                    XCTAssertNil(try tx.record(.programs, id: "newer")?.refused)
                    XCTAssertEqual(try tx.record(.programs, id: "newer")?.updatedAt, 15)
                    XCTAssertEqual(try tx.record(.programs, id: "p")?.updatedAt, 20)
                    let goal = try XCTUnwrap(tx.record(.setPlans, id: "e:w1:s1"))
                    XCTAssertEqual(try JSON(json: Data(goal.payload.utf8)), manual)
                    XCTAssertNil(goal.pending)
                }
            }
        }
        try await load.run(store)
    }

    func testFirstLoadCatchUpResumesWithoutRestagingKnownOrRefusedRows() async throws {
        let url = try temporaryStoreURL()
        let oldKinds = RecordSet.space.kinds.filter { $0 != .days }
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await store.command(in: home) { tx in
                try tx.acceptRemote(.programs, data: block("mine"))
                try tx.write(.days, day("refused", "mine"))
                try tx.settle(.days, id: "refused", pending: tx.version, refused: "keep")
            }
            try await offline(store, [.pull(0, [arrival(8, .programs, block("p"))]), .offline(8)])
            // Simulate a cursor saved by an earlier registry during loading.
            try await store.command(in: home) { tx in
                let saved = try JSON.strings(oldKinds.map(\.rawValue)).jsonData()
                try tx.db.execute("UPDATE cursors SET known_kinds = ? WHERE record_set = 'space'",
                                  [.text(String(decoding: saved, as: UTF8.self))])
            }
            try await offline(store, [.pull(0, [
                arrival(1, .programs, block("p", 90)), arrival(2, .days, day("refused", "mine", 80)),
                arrival(4, .days, day("unknown", "p")),
            ]), .offline(4)])
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.cursor(.space)?.catchUp, .init(until: 8, known: oldKinds))
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 2)
            XCTAssertNil(try tx.record(.days, id: "unknown"))
        }
        try await LoadTransport([.pull(4, []), .pull(4, [])]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertEqual(try tx.record(.programs, id: "p")?.updatedAt, 10)
            XCTAssertEqual(try tx.record(.days, id: "refused")?.refused, "keep")
            XCTAssertEqual(try tx.record(.days, id: "unknown")?.updatedAt, 10)
            XCTAssertNil(try tx.cursor(.space)?.catchUp)
            try tx.setCursor(.space, revision: 4, knownKinds: oldKinds)
            try tx.write(.programs, block("after"))
        }
        // A normal registry catch-up starts at zero but pushes first.
        try await LoadTransport([.push(.programs, ["after"]), .pull(0, [])]).run(store)
    }
}

private func seed(_ url: URL, staged: Bool) async throws -> WorkoutStore {
    let store = try WorkoutStore(url: url, initialSpace: home)
    if staged {
        try await store.command(in: home) { tx in try tx.acceptRemote(.programs, data: block("mine")) }
    }
    return store
}

extension WorkoutStoreTests {
    func testFirstLoadRollbackAtPageCursorAndFinalCleanupThenRetry() async throws {
        for staged in [false, true] {
            let url = try temporaryStoreURL()
            do {
                let store = try await seed(url, staged: staged)
                try await store.withWriter { db in
                    try db.execute("""
                        CREATE TEMP TRIGGER page_error AFTER INSERT ON cursors
                        WHEN NEW.revision = 3
                        BEGIN SELECT RAISE(ABORT, 'page'); END
                        """)
                }
                do {
                    try await LoadTransport([.pull(0, pages[0])]).run(store)
                    XCTFail("Page committed")
                } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "page") }
            }
            do {
                let store = try WorkoutStore(url: url)
                try await store.command(in: home) { tx in
                    XCTAssertNil(try tx.cursor(.space))
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 0)
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE program_id = 'p'"), 0)
                    XCTAssertEqual(tx.loading?.arrived.count, 0)
                }
                try await store.withWriter { db in
                    try db.execute("""
                        CREATE TEMP TRIGGER final_error AFTER DELETE ON loading
                        WHEN (SELECT count(*) FROM staged) = 0 AND
                            (SELECT count(*) FROM records WHERE kind = 'setPlans' AND pending IS NOT NULL) = 1
                        BEGIN SELECT RAISE(ABORT, 'final'); END
                        """)
                }
                do {
                    try await LoadTransport([.pull(0, pages[0]), .pull(3, pages[1]), .pull(4, pages[2]), .pull(5, [])]).run(store)
                    XCTFail("Failed finalization committed")
                } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "final") }
            }
            let store = try WorkoutStore(url: url)
            try await checkPartial(store, staged: staged, cursor: 5)
            try await checkLoaded(store, staged: staged)
        }
    }

    func testFirstLoadStaleGenerationAndRevokedPassLeaveOriginalScopeResumable() async throws {
        let url = try temporaryStoreURL()
        let store = try await seed(url, staged: true)
        try await offline(store, [.pull(0, pages[0]), .offline(3)])
        let switched = LoadTransport([.pull(3, pages[1])]) { _, _ in
            let other = try await store.switchShownSpace(owner: .account("other"), id: home.id)
            try await store.command(in: other) { tx in
                XCTAssertEqual(tx.spaceAvailability, .ready)
                XCTAssertNil(try tx.record(.programs, id: "mine"))
                try tx.write(.programs, block("mine", 77))
            }
            _ = try await store.switchShownSpace(owner: home.owner, id: home.id)
        }
        do {
            try await switched.run(store)
            XCTFail("Stale page applied")
        } catch ReplicationError.invalidated {}
        let current = try await store.shownSpace()
        XCTAssertNotEqual(current.generation, home.generation)
        try await store.command(in: current) { tx in
            XCTAssertEqual(try tx.cursor(.space)?.revision, 3)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 3)
            XCTAssertEqual(try tx.record(.programs, id: "mine")?.updatedAt, 10)
        }
        let revoked = LoadTransport([.pull(3, pages[1]), .pull(4, [])], in: current) { step, _ in
            if step == 1 { await store.revokeRestoreSession() }
        }
        do {
            try await revoked.run(store)
            XCTFail("Revoked pass settled")
        } catch ReplicationError.invalidated {}
        try await store.command(in: current) { tx in
            XCTAssertEqual(try tx.cursor(.space)?.revision, 4)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 4)
            XCTAssertNil(try tx.record(.programs, id: "p"))
        }
        try await LoadTransport([.pull(4, []), .push(.setPlans, ["e:w1:s2"]), .pull(4, [])], in: current).run(store)
        let other = try await store.switchShownSpace(owner: .account("other"), id: home.id)
        try await store.command(in: other) { tx in
            XCTAssertNil(try tx.cursor(.space))
            XCTAssertEqual(try tx.pendingKeys(.programs), ["mine"])
            XCTAssertNil(try tx.record(.programs, id: "p"))
        }
    }

    func testFirstLoadAnotherWriterFinishesBeforeLateResponse() async throws {
        let url = try temporaryStoreURL()
        let first = try await seed(url, staged: false)
        let second = try WorkoutStore(url: url)
        let stale = LoadTransport([.pull(0, [arrival(8, .programs, block("late"))])]) { _, _ in
            do {
                try await Replicator(store: second, transport: LoadTransport([])).syncSpace(in: home) { stamp() }
                XCTFail("Second writer overlapped first load")
            } catch ReplicationError.busy {}
            await first.revokeRestoreSession()
            try await LoadTransport([.pull(0, []), .pull(0, [])]).run(second)
        }
        do {
            try await stale.run(first)
            XCTFail("Late writer overwrote completed first load")
        } catch ReplicationError.invalidated {}
        try await first.command(in: home) { tx in
            XCTAssertEqual(tx.spaceAvailability, .ready)
            XCTAssertNil(try tx.record(.programs, id: "late"))
            XCTAssertEqual(try tx.cursor(.space)?.revision, 0)
        }
    }

    func testFirstLoadCancellationDuringTransportAndBeforeFinalCommit() async throws {
        let url = try temporaryStoreURL()
        let store = try await seed(url, staged: true)
        let cancelled = Task {
            let remote = LoadTransport([.pull(0, pages[0]), .pull(3, pages[1])]) { n, _ in
                if n == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
            try await remote.run(store)
        }
        do {
            try await cancelled.value
            XCTFail("Cancelled response applied")
        } catch is CancellationError {}
        try await checkPartial(store, staged: true, cursor: 3)
        #if DEBUG
        let beforeCommit = Task {
            let remote = LoadTransport([.pull(3, pages[1]), .pull(4, pages[2]), .pull(5, [])]) { n, _ in
                if n == 2 {
                    await store.withWriter { db in
                        // The version bump follows all work including cascade cleanup.
                        _ = sqlite3_update_hook(db.testHandle, { _, operation, _, table, _ in
                            if operation == SQLITE_UPDATE, let table, String(cString: table) == "shown_space" {
                                withUnsafeCurrentTask { $0?.cancel() }
                            }
                        }, nil)
                    }
                }
            }
            try await remote.run(store)
        }
        do {
            try await beforeCommit.value
            XCTFail("Cancelled final transaction committed")
        } catch is CancellationError {}
        let reopened = try WorkoutStore(url: url)
        try await checkPartial(reopened, staged: true, cursor: 5)
        try await checkLoaded(reopened, staged: true)
        #endif
    }
}

#if os(macOS) && DEBUG
extension WorkoutStoreTests {
    func testFirstLoadKillAfterEveryPageAndBeforeFinalCommit() async throws {
        let key = "WORKOUTKIT_FIRST_LOAD_CHILD"
        let cursors = [0, 3, 4, 5]
        if let path = ProcessInfo.processInfo.environment[key] {
            let store = try WorkoutStore(url: URL(fileURLWithPath: path))
            let after = try await store.command(in: home) { try $0.cursor(.space)?.revision ?? 0 }
            let index = try XCTUnwrap(cursors.firstIndex(of: Int(after)))
            if index < pages.count {
                let remote = LoadTransport([.pull(cursors[index], pages[index]), .offline(cursors[index + 1])]) { n, _ in
                    // Dispatch of the next request is after the prior page commit.
                    if n == 1 { kill(getpid(), SIGKILL) }
                }
                try await remote.run(store)
            } else {
                let remote = LoadTransport([.pull(5, [])]) { _, _ in
                    await store.withWriter { db in
                        // SQLite calls this after all writes, immediately before commit.
                        _ = sqlite3_commit_hook(db.testHandle, { _ in
                            kill(getpid(), SIGKILL)
                            return 1
                        }, nil)
                    }
                }
                try await remote.run(store)
            }
            return XCTFail("Child survived SIGKILL")
        }

        for staged in [false, true] {
            let url = try temporaryStoreURL()
            _ = try await seed(url, staged: staged)
            for cursor in [3, 4, 5, 5] {
                let child = Process()
                child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
                child.arguments = ["xctest", "-XCTest",
                    "WorkoutKitTests.WorkoutStoreTests/testFirstLoadKillAfterEveryPageAndBeforeFinalCommit",
                    Bundle(for: WorkoutStoreTests.self).bundlePath]
                var env = ProcessInfo.processInfo.environment.filter {
                    !$0.key.hasPrefix("XCTest") && $0.key != "DYLD_INSERT_LIBRARIES"
                }
                env[key] = url.path
                child.environment = env
                try child.run()
                child.waitUntilExit()
                XCTAssertEqual(child.terminationReason, .uncaughtSignal)
                XCTAssertEqual(child.terminationStatus, SIGKILL)
                let reopened = try WorkoutStore(url: url)
                try await checkPartial(reopened, staged: staged, cursor: Int64(cursor))
            }
            try await checkLoaded(WorkoutStore(url: url), staged: staged)
        }
    }
}
#endif

extension WorkoutStoreTests {
    func testFirstLoadSwitchPublishesLockAtomicallyAndRejectsStaleEntry() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER fail_marker AFTER INSERT ON loading
                BEGIN SELECT RAISE(ABORT, 'marker'); END
                """)
        }
        do {
            _ = try await store.showSpaceForSync(from: .local, account: "sam", id: home.id)
            XCTFail("Switch committed without a marker")
        } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "marker") }
        let stillLocal = try await store.shownSpace()
        XCTAssertEqual(stillLocal, .local)
        try await store.withWriter { try $0.execute("DROP TRIGGER fail_marker") }
        let current = try await store.showSpaceForSync(from: .local, account: "sam", id: home.id)
        let another = try WorkoutStore(url: url)
        try await another.command(in: current) { tx in
            XCTAssertEqual(tx.spaceAvailability, .locked)
            XCTAssertNil(try tx.cursor(.space))
            XCTAssertThrowsError(try tx.createProgram(name: "racing", weeks: 1, stamp()))
        }
        do {
            _ = try await another.showSpaceForSync(from: .local, account: "sam", id: "training")
            XCTFail("Stale switch replaced a loading space")
        } catch StoreError.wrongSpace {}
        let elsewhere = try await store.showSpaceForSync(from: current, account: "sam", id: "training")
        try await LoadTransport([.pull(0, [arrival(1, .programs, block("other"))]),
                                 .pull(1, []), .pull(1, [])], in: elsewhere).run(store)
        let returned = try await store.showSpaceForSync(from: elsewhere, account: "sam", id: home.id)
        try await store.command(in: returned) { tx in
            XCTAssertEqual(tx.spaceAvailability, .locked)
            XCTAssertNil(try tx.cursor(.space))
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM loading"), 1)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE space = 'personal'"), 0)
        }
        try await LoadTransport([.pull(0, []), .pull(0, [])], in: returned).run(store)
        try await store.command(in: returned) { tx in
            XCTAssertNil(try tx.record(.programs, id: "other"))
            XCTAssertEqual(tx.spaceAvailability, .ready)
        }
    }

    func testFirstLoadPostMergeRoundsRegenerateChangesButLeaveEndedProgramsAlone() async throws {
        let store = try await seed(temporaryStoreURL(), staged: false)
        let ended: JSON = ["id": "p", "programId": "p", "status": "ended", "updatedAt": 10, "endedAt": 10]
        let reopened: JSON = ["id": "p", "programId": "p", "status": "active", "updatedAt": 11]
        // No push at first settlement. A later round reopens the program and
        // generates both sets. Only then can the runner send them.
        try await LoadTransport([
            .pull(0, pages[0] + [arrival(4, .programStates, ended)]), .pull(4, []),
            .pull(4, [arrival(5, .programStates, reopened)]), .pull(5, []),
            .push(.setPlans, ["e:w1:s1", "e:w1:s2"]), .pull(5, []),
        ]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertFalse(try tx.hasPendingSpaceRows())
            XCTAssertEqual(try tx.trainingSnapshot().program?.allPlans.count, 2)
        }
    }
}

extension WorkoutStoreTests {
    func testFirstLoadUndoAndStagedConflictRollbackKeepLocalMarks() async throws {
        let url = try temporaryStoreURL()
        do {
            let store = try WorkoutStore(url: url, initialSpace: home)
            try await store.command(in: home) { tx in
                try tx.write(.programs, block("p"))
                try tx.write(.programs, block("denied"))
                try tx.settle(.programs, id: "denied", pending: tx.version, refused: "keep until merge")
                try tx.acceptRemote(.days, data: day("d", "p"))
                try tx.acceptRemote(.exercises, data: exercise)
                try tx.activate("p", stamp())
                try tx.regenerate("p", stamp())
                try tx.startWorkout(program: "p", day: "d", week: 1, stamp())
                try tx.logSet(plan: "e:w1:s1", weight: 25, reps: 10, stamp("log"))
            }
            try await offline(store, [.pull(0, [arrival(1, .programs, block("p", 80)),
                                                arrival(2, .programs, block("denied", 80))]), .offline(2)])
            try await store.command(in: home) { tx in
                let sequence = try XCTUnwrap(tx.session()?.undoSequence)
                try tx.undoLastSet(sequence: sequence, stamp())
                XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "e:w1:s1")
            }
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER fail_merge AFTER DELETE ON loading
                    WHEN (SELECT count(*) FROM records WHERE kind = 'programs' AND pending IS NULL
                          AND refused IS NULL AND updated_at = 80) = 2
                    BEGIN SELECT RAISE(ABORT, 'abort merge'); END
                    """)
            }
            do {
                try await LoadTransport([.pull(2, [])]).run(store)
                XCTFail("Unexpected final commit")
            } catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "abort merge") }
        }
        let store = try WorkoutStore(url: url)
        try await store.command(in: home) { tx in
            XCTAssertEqual(tx.spaceAvailability, .localPrograms)
            XCTAssertEqual(try tx.record(.programs, id: "p")?.pending, 1)
            XCTAssertEqual(try tx.record(.programs, id: "denied")?.refused, "keep until merge")
            XCTAssertEqual(try tx.record(.setLogs, id: "log")?.deletedAt, 100)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 2)
            XCTAssertEqual(try tx.cursor(.space)?.revision, 2)
        }
        try await LoadTransport([.pull(2, []), .push(.setPlans, ["e:w1:s1", "e:w1:s2"]),
                                 .push(.setLogs, ["log"]), .push(.programStates, ["p"]), .pull(2, [])]).run(store)
        try await store.command(in: home) { tx in
            XCTAssertEqual(tx.spaceAvailability, .ready)
            XCTAssertNil(try tx.record(.programs, id: "denied")?.refused)
            XCTAssertEqual(try tx.record(.programs, id: "p")?.updatedAt, 80)
            XCTAssertEqual(try tx.trainingSnapshot().workout?.next?.id, "e:w1:s1")
        }
    }
}
