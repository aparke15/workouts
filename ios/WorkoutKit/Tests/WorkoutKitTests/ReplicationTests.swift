import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

private typealias JSON = RecordValue

private actor Probe: SyncTransport {
    private let reply: @Sendable (JSON, Int) async throws -> [JSON]
    private(set) var requests = [JSON]()

    init(_ reply: @escaping @Sendable (JSON, Int) async throws -> [JSON]) { self.reply = reply }

    func send(_ request: Data, in space: ShownSpace, set: RecordSet) async throws -> Data {
        let call = try JSON(json: request)
        requests.append(call)
        return try await JSON.array(reply(call, requests.count)).jsonData()
    }
}

private let room = ShownSpace(owner: .account("alex"), id: "gym")

private func program(_ id: String, _ at: Int64, _ name: String = "Block") -> JSON {
    ["id": .string(id), "name": .string(name), "updatedAt": .integer(at), "weeks": 2, "isTemplate": false]
}

private func remote(_ data: JSON, _ revision: Int64, kind: RecordKind = .programs, refusal: String? = nil) -> JSON {
    var fields: JSON.Fields = [
        "id": data["id"], "kind": .string(kind.rawValue), "data": data,
        "updated_at": data["updatedAt"], "rev": .integer(revision),
    ]
    if let refusal { fields["refused"] = .string(refusal) }
    return .object(fields)
}

private func expectFailure<E: Error & Equatable>(
    _ expected: E, line: UInt = #line, _ action: @Sendable () async throws -> Replicated
) async {
    do {
        _ = try await action()
        XCTFail("Expected \(expected)", line: line)
    } catch {
        XCTAssertEqual(error as? E, expected, "Received \(error)", line: line)
    }
}

extension WorkoutStoreTests {
    func testReplicationInterruptedDeviceCopyPublishesItsProgramLast() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: room)
        let copy: JSON = ["id": "devcopy-x-p", "name": "Device copy", "createdAt": 7,
                          "updatedAt": 7, "weeks": 1, "isTemplate": false]
        let edited: JSON = ["id": "devcopy-y-p", "name": "Edited", "createdAt": 7,
                            "updatedAt": 9, "weeks": 1, "isTemplate": false]
        try await store.command(in: room) { tx in
            try tx.write(.programs, copy)
            try tx.write(.programs, edited)
            try tx.write(.programs, program("original", 7))
            try tx.write(.days, ["id": "devcopy-x-d", "programId": copy["id"], "name": "Day",
                                  "createdAt": 1, "updatedAt": 1, "order": 0, "type": "strength"])
            try tx.write(.programStates, ["id": copy["id"], "programId": copy["id"],
                                          "status": "inactive", "createdAt": 7, "updatedAt": 7])
        }
        enum Cut: Error { case offline }
        let interrupted = Probe { call, _ in
            if call["rows"].elements?.first?["kind"] == "programStates" { throw Cut.offline }
            return []
        }
        do {
            _ = try await Replicator(store: store, transport: interrupted).replicate(.space, in: room)
            XCTFail("Expected interruption before program state")
        } catch Cut.offline {}
        let first = await interrupted.requests
        XCTAssertEqual(first.compactMap { $0["rows"].elements?.map(\.id) },
                       [[edited.id, "original"], ["devcopy-x-d"], [copy.id]])
        let reopened = try WorkoutStore(url: url, initialSpace: room)
        try await reopened.command(in: room) { tx in
            XCTAssertEqual(try tx.pendingKeys(.programs), [copy.id])
            XCTAssertEqual(try tx.pendingKeys(.programStates), [copy.id])
            XCTAssertTrue(try tx.pendingKeys(.days).isEmpty)
        }
        let retry = Probe { _, _ in [] }
        let result = try await Replicator(store: reopened, transport: retry).replicate(.space, in: room)
        let second = await retry.requests
        let sent = second.compactMap { $0["rows"].elements?.first }
        XCTAssertEqual(sent.map { $0["kind"] }, ["programStates", "programs"])
        XCTAssertEqual(sent.last?["data"], copy)
        XCTAssertEqual(result.pushed, 2)
    }

    func testReplicationDeviceCopyRechecksAnEditDuringUpload() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        let edited: JSON = ["id": "devcopy-x-p", "name": "Changed", "createdAt": 3,
                            "updatedAt": 4, "weeks": 1, "isTemplate": false]
        try await store.command(in: room) { tx in
            try tx.write(.programs, ["id": "devcopy-x-p", "name": "Initial", "createdAt": 3,
                                     "updatedAt": 3, "weeks": 1, "isTemplate": false])
            try tx.write(.days, ["id": "d", "programId": "devcopy-x-p", "name": "Day",
                                 "updatedAt": 3, "order": 0, "type": "strength"])
        }
        let probe = Probe { call, _ in
            if call.has("rows") {
                XCTAssertEqual(call["rows"].elements?.first?["kind"], "days")
                try await store.command(in: room) { tx in
                    try tx.write(.programs, edited)
                    try tx.write(.programs, ["id": "devcopy-y-p", "name": "Another", "createdAt": 5,
                                             "updatedAt": 5, "weeks": 1, "isTemplate": false])
                }
            }
            return []
        }
        let result = try await Replicator(store: store, transport: probe).replicate(.space, in: room)
        XCTAssertEqual(result.pushed, 1)
        try await store.command(in: room) { tx in
            XCTAssertEqual(try tx.pendingKeys(.programs), [edited.id, "devcopy-y-p"])
        }
        let retry = Probe { _, _ in [] }
        _ = try await Replicator(store: store, transport: retry).replicate(.space, in: room)
        let sent = await retry.requests
        XCTAssertEqual(sent.compactMap { $0["rows"].elements?.first?.id }, [edited.id, "devcopy-y-p"])
        XCTAssertEqual(sent.first?["rows"].elements?.first?["data"], edited)
    }

    func testReplicationPullFailureRollsBackPageAndCursorAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let catchUp = SyncCursor.CatchUp(until: 8, known: [.days])
        let probe = Probe { request, _ in
            if request["after"] == 10 { return [] }
            XCTAssertEqual(request["after"], 4)
            return [remote(program("refused", 5), 9), remote(program("pending", 6), 10)]
        }
        do {
            let store = try WorkoutStore(url: url, initialSpace: room)
            try await store.command(in: room) { tx in
                try tx.write(.programs, program("pending", 1))
                try tx.write(.programs, program("refused", 2))
                try tx.settle(.programs, id: "refused", pending: 1, refused: "keep")
                try tx.setCursor(.space, revision: 4, knownKinds: RecordSet.space.kinds, catchUp: catchUp)
            }
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER interrupt_page AFTER INSERT ON cursors
                    WHEN NEW.revision = 10 AND (SELECT count(*) FROM records WHERE pending IS NULL AND refused IS NULL) = 2
                    BEGIN SELECT RAISE(ABORT, 'interrupted page'); END
                    """)
            }
            do {
                _ = try await Replicator(store: store, transport: probe).replicate(.space, in: room, pullOnly: true)
                XCTFail("Expected a cursor failure after both replacements")
            } catch StoreError.sqlite(_, _, let reason) { XCTAssertEqual(reason, "interrupted page") }
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: room) { tx in
            XCTAssertEqual(tx.version - 1, 1)
            XCTAssertEqual(try tx.record(.programs, id: "pending")?.pending, 1)
            XCTAssertEqual(try tx.record(.programs, id: "pending")?.updatedAt, 1)
            XCTAssertEqual(try tx.record(.programs, id: "refused")?.refused, "keep")
            XCTAssertEqual(try tx.record(.programs, id: "refused")?.updatedAt, 2)
            XCTAssertEqual(try tx.cursor(.space), SyncCursor(revision: 4, knownKinds: RecordSet.space.kinds, catchUp: catchUp))
        }
        let result = try await Replicator(store: reopened, transport: probe).replicate(.space, in: room, pullOnly: true)
        XCTAssertEqual(result.pulled, 2)
        XCTAssertEqual(result.changed.map(\.data.id), ["refused", "pending"])
        try await reopened.command(in: room) { tx in
            XCTAssertEqual(tx.version - 1, 2)
            XCTAssertEqual(try tx.cursor(.space), SyncCursor(revision: 10, knownKinds: RecordSet.space.kinds))
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE pending IS NULL AND refused IS NULL"), 2)
        }
    }

    func testReplicationPushFailureRollsBackAcknowledgementWinnerAndRefusal() async throws {
        let url = try temporaryStoreURL()
        let probe = Probe { call, _ in
            if call.has("table") { return [] }
            XCTAssertEqual(call["rows"].elements?.map(\.id), ["a", "b", "c"])
            return [remote(program("b", 4), 5), remote(program("c", 1), 0, refusal: "denied")]
        }
        do {
            let store = try WorkoutStore(url: url, initialSpace: room)
            try await store.command(in: room) { tx in
                for id in ["a", "b", "c"] { try tx.write(.programs, program(id, 1)) }
            }
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER interrupt_batch AFTER UPDATE ON records
                    WHEN NEW.refused = 'denied' AND (SELECT count(*) FROM records WHERE pending IS NULL) = 3
                    BEGIN SELECT RAISE(ABORT, 'interrupted push'); END
                    """)
            }
            do {
                _ = try await Replicator(store: store, transport: probe).replicate(.space, in: room)
                XCTFail("Expected a failure on the last settlement")
            } catch StoreError.sqlite(_, _, let reason) { XCTAssertEqual(reason, "interrupted push") }
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: room) { tx in
            XCTAssertEqual(tx.version - 1, 1)
            XCTAssertNil(try tx.cursor(.space))
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE pending = 1 AND updated_at = 1"), 3)
        }
        let out = try await Replicator(store: reopened, transport: probe).replicate(.space, in: room)
        XCTAssertEqual(out.pushed, 1)
        XCTAssertEqual(out.refused, 1)
        XCTAssertEqual(out.changed.map(\.data), [program("b", 4)])
        let settled = try WorkoutStore(url: url)
        try await settled.command(in: room) { tx in
            XCTAssertEqual(try tx.cursor(.space)?.revision, 0)
            XCTAssertEqual(try tx.record(.programs, id: "c")?.refused, "denied")
            XCTAssertEqual(try tx.record(.programs, id: "b")?.updatedAt, 4)
            XCTAssertTrue(try tx.pendingKeys(.programs).isEmpty)
        }
    }

    func testReplicationSwitchAwayAndBackInvalidatesPushAndKeepsBothOwners() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        try await store.command(in: room) { tx in try tx.write(.programs, program("same", 1)) }
        let never = Probe { _, _ in XCTFail("Stale or overlapping request dispatched"); return [] }
        let blocked = Replicator(store: store, transport: never)
        let probe = Probe { request, index in
            XCTAssertEqual(index, 1)
            XCTAssertEqual(request["rows"].elements?.first?["data"], program("same", 1))
            await expectFailure(ReplicationError.busy) { try await blocked.replicate(.space, in: room) }
            let other = try await store.switchShownSpace(owner: .account("lee"), id: room.id)
            try await store.command(in: other) { tx in
                try tx.write(.programs, program("same", 2))
                try tx.setCursor(.space, revision: 42, knownKinds: RecordSet.space.kinds)
            }
            try await store.switchShownSpace(owner: room.owner, id: room.id)
            return [remote(program("same", 99), 9)]
        }
        await expectFailure(ReplicationError.invalidated) {
            try await Replicator(store: store, transport: probe).replicate(.space, in: room)
        }
        await expectFailure(StoreError.wrongSpace) { try await blocked.replicate(.space, in: room) }
        let current = try await store.shownSpace()
        try await store.command(in: current) { tx in
            XCTAssertNil(try tx.cursor(.space))
            XCTAssertEqual(try tx.record(.programs, id: "same")?.updatedAt, 1)
            XCTAssertEqual(try tx.record(.programs, id: "same")?.pending, 1)
        }
        let other = try await store.switchShownSpace(owner: .account("lee"), id: room.id)
        try await store.command(in: other) { tx in
            XCTAssertEqual(try tx.cursor(.space)?.revision, 42)
            XCTAssertEqual(try tx.record(.programs, id: "same")?.updatedAt, 2)
            XCTAssertEqual(try tx.record(.programs, id: "same")?.pending, 3)
        }
    }

    func testReplicationRejectsLatePullAfterSpaceSwitchRevocationOrCursorReplacement() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        for step in 0...2 {
            let current = try await store.shownSpace()
            let probe = Probe { request, index in
                XCTAssertEqual(index, 1)
                XCTAssertEqual(request["after"], 0)
                switch step {
                case 0: try await store.switchShownSpace(owner: room.owner, id: "studio")
                case 1: await store.revokeRestoreSession()
                default:
                    try await store.command(in: current) { tx in
                        try tx.setCursor(.space, revision: 80, knownKinds: RecordSet.space.kinds)
                    }
                }
                return [remote(program("late", 1), 1)]
            }
            await expectFailure(step == 2 ? ReplicationError.staleCursor : .invalidated) {
                try await Replicator(store: store, transport: probe).replicate(.space, in: current)
            }
        }
        let current = try await store.shownSpace()
        try await store.command(in: current) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM cursors"), 1)
            XCTAssertEqual(try tx.cursor(.space)?.revision, 80)
        }
    }
}

extension WorkoutStoreTests {
    func testReplicationBatchesReadLaterEditsAndProtectNewPendingVersions() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        let surrogate = RecordKey(utf16: [0xd800])
        @Sendable func row(_ key: RecordKey, _ name: String) -> JSON {
            ["id": .stringUnits(key), "name": .string(name), "weeks": 1, "isTemplate": false, "updatedAt": 1]
        }
        try await store.command(in: room) { tx in
            for i in (0..<399).reversed() { try tx.write(.programs, program(String(format: "%03d", i), 1)) }
            try tx.write(.programs, row("\u{fffd}", "later"))
            try tx.write(.programs, row(surrogate, "first"))
        }
        let probe = Probe { call, index in
            switch index {
            case 1:
                let batch = try XCTUnwrap(call["rows"].elements)
                XCTAssertEqual(batch.count, 400)
                XCTAssertEqual(batch.last?.id, surrogate)
                XCTAssertEqual(batch.first?.id, "000")
                try await store.command(in: room) { tx in
                    try tx.write(.programs, row("\u{fffd}", "edited before send"))
                    try tx.write(.programs, row(surrogate, "edited during send"))
                    try tx.write(.programs, program("new-key", 2))
                }
                return [remote(row(surrogate, "first"), 0, refusal: "denied")]
            case 2:
                XCTAssertEqual(call["rows"].elements?.map { $0["data"] }, [row("\u{fffd}", "edited before send")])
            default: XCTAssertEqual(call["table"], "records")
            }
            return []
        }
        let result = try await Replicator(store: store, transport: probe).replicate(.space, in: room)
        XCTAssertEqual(result.pushed, 400)
        XCTAssertEqual(result.refused, 1)
        try await store.command(in: room) { tx in
            XCTAssertEqual(try tx.pendingKeys(.programs), ["new-key", surrogate])
            XCTAssertNil(try tx.record(.programs, key: surrogate)?.refused)
            XCTAssertEqual(try tx.record(.programs, key: surrogate)?.pending, 2)
            XCTAssertNil(try tx.record(.programs, id: "\u{fffd}")?.pending)
        }
    }

    func testReplicationAccountsFollowOwnerAcrossSpacesAndBlockAnonymousAndLoading() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let probe = Probe { call, index in
            if index == 1 {
                XCTAssertEqual(call["rpc"], "push_account_records")
                XCTAssertEqual(call["rows"].elements?.map(\.id), ["unit"])
            } else {
                XCTAssertEqual(call["table"], "account_records")
                XCTAssertEqual(call["after"], 12)
            }
            return []
        }
        let sync = Replicator(store: store, transport: probe)
        await expectFailure(ReplicationError.invalidScope) { try await sync.replicate(.account, in: .local) }
        let alex = try await store.switchShownSpace(owner: room.owner, id: room.id)
        try await store.command(in: alex) { tx in
            try tx.write(.accountSettings, ["id": "unit", "unit": "lb", "updatedAt": 1])
            try tx.write(.programs, program("alex", 4))
            try tx.setCursor(.account, revision: 12, knownKinds: RecordSet.account.kinds)
        }
        let lee = try await store.switchShownSpace(owner: .account("lee"), id: "studio")
        try await store.command(in: lee) { tx in
            try tx.write(.accountSettings, ["id": "unit", "unit": "kg", "updatedAt": 6])
            try tx.setCursor(.account, revision: 77, knownKinds: RecordSet.account.kinds)
        }
        let studio = try await store.switchShownSpace(owner: room.owner, id: "studio")
        try await store.command(in: studio) { tx in try tx.setLoadingMarker(Data([1])) }
        await expectFailure(ReplicationError.loading) { try await sync.replicate(.space, in: studio) }
        let result = try await sync.replicate(.account, in: studio)
        XCTAssertEqual(result.pushed, 1)
        let requests = await probe.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.first?["rows"].elements?.first?["data"]["unit"], "lb")
        let back = try await store.switchShownSpace(owner: room.owner, id: room.id)
        try await store.command(in: back) { tx in
            XCTAssertEqual(try tx.pendingKeys(.programs), ["alex"])
            XCTAssertTrue(try tx.pendingKeys(.accountSettings).isEmpty)
            XCTAssertNil(try tx.cursor(.space))
        }
        let other = try await store.switchShownSpace(owner: lee.owner, id: lee.id)
        try await store.command(in: other) { tx in
            XCTAssertEqual(try tx.cursor(.account)?.revision, 77)
            XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["unit"])
        }
    }

    func testReplicationCatchUpAcrossAnotherUpgradeAndShortEmptyEnd() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        try await store.command(in: room) { tx in
            try tx.write(.programs, program("local", 1))
            try tx.settle(.programs, id: "local", pending: 1)
            try tx.write(.days, ["id": "mine", "deletedAt": 1, "updatedAt": 1])
            try tx.settle(.days, id: "mine", pending: 1, refused: "keep")
            try tx.setCursor(.space, revision: 2, knownKinds: [.programs, .days], catchUp: .init(until: 8, known: [.programs]))
        }
        let probe = Probe { call, index in
            if index == 1 {
                XCTAssertEqual(call["after"], 0)
                return [
                    remote(program("local", 99), 1),
                    remote(["id": "mine", "updatedAt": 4, "deletedAt": 4], 2, kind: .days),
                    remote(["id": "backfill", "updatedAt": 5, "deletedAt": 5], 3, kind: .days),
                    remote(["id": "broken", "updatedAt": 5], 4, kind: .days),
                ]
            }
            XCTAssertEqual(call["after"], 4)
            try await store.command(in: room) { tx in
                XCTAssertEqual(try tx.cursor(.space)?.catchUp, .init(until: 8, known: [.programs]))
            }
            return []
        }
        let result = try await Replicator(store: store, transport: probe).replicate(.space, in: room)
        XCTAssertEqual(result.changed.map(\.data.id), ["backfill"])
        try await store.command(in: room) { tx in
            XCTAssertEqual(try tx.cursor(.space), SyncCursor(revision: 4, knownKinds: RecordSet.space.kinds))
            XCTAssertEqual(try tx.record(.programs, id: "local")?.updatedAt, 1)
            XCTAssertEqual(try tx.record(.days, id: "mine")?.refused, "keep")
            XCTAssertNil(try tx.record(.days, id: "broken"))
        }
    }

    func testReplicationJSONEchoAndExactIntegerClocks() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        let raw = #"{"updatedAt":1,"id":"unit","x":{"z":true,"a":[2,1]}}"#
        let base: Int64 = 9_007_199_254_740_992
        try await store.command(in: room) { tx in
            try tx.put(.accountSettings, payload: raw)
            try tx.settle(.accountSettings, id: "unit", pending: 1)
            try tx.write(.accountSettings, ["id": "large", "updatedAt": .integer(base)])
        }
        let probe = Probe { _, index in
            if index == 1 {
                return [remote(try JSON(json: Data(raw.utf8)), 1, kind: .accountSettings),
                        remote(["id": "large", "updatedAt": .integer(base + 1)], 2, kind: .accountSettings)]
            }
            return []
        }
        let out = try await Replicator(store: store, transport: probe).replicate(.account, in: room, pullOnly: true)
        XCTAssertEqual(out.pulled, 1)
        XCTAssertEqual(out.changed.map(\.data.id), ["large"])
        try await store.command(in: room) { tx in
            XCTAssertEqual(try tx.record(.accountSettings, id: "unit")?.payload, raw)
            XCTAssertEqual(try tx.record(.accountSettings, id: "large")?.updatedAt, .integer(base + 1))
            XCTAssertTrue(try tx.pendingKeys(.accountSettings).isEmpty)
        }
    }

    func testReplicationMalformedRepliesAndCancellationDoNotAcknowledgeOrAdvance() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        try await store.command(in: room) { tx in try tx.write(.programs, program("keep", 1)) }
        let invalid = Probe { call, _ in
            if call.has("rpc") { return [remote(program("not-sent", 2), 2)] }
            return [remote(program("first", 2), 2), remote(program("late", 1), 1)]
        }
        for pullOnly in [true, false] {
            await expectFailure(ReplicationError.invalidResponse) {
                try await Replicator(store: store, transport: invalid).replicate(.space, in: room, pullOnly: pullOnly)
            }
        }
        let cancelled = Task {
            let transport = Probe { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return []
            }
            return try await Replicator(store: store, transport: transport).replicate(.space, in: room)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled push cleared a pending row")
        } catch is CancellationError {}
        try await store.command(in: room) { tx in
            XCTAssertEqual(tx.version - 1, 1)
            XCTAssertEqual(try tx.pendingKeys(.programs), ["keep"])
            XCTAssertNil(try tx.cursor(.space))
            XCTAssertNil(try tx.record(.programs, id: "first"))
        }
    }

    func testReplicationExplicitWritableSubsetOnlyResetsAffectedCursor() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        try await store.command(in: room) { tx in
            try tx.write(.programs, program("clean", 1))
            try tx.settle(.programs, id: "clean", pending: 1)
            try tx.write(.programs, program("dirty", 1))
            try tx.write(.accountSettings, ["id": "account", "updatedAt": 1])
            try tx.setCursor(.space, revision: 21, knownKinds: RecordSet.space.kinds)
            try tx.setCursor(.account, revision: 17, knownKinds: RecordSet.account.kinds)
        }
        let probe = Probe { call, _ in
            XCTAssertEqual(call["table"], "records")
            XCTAssertEqual(call["after"], 0)
            return []
        }
        _ = try await Replicator(store: store, transport: probe).replicate(.space, in: room, writable: [.setLogs])
        try await store.command(in: room) { tx in
            XCTAssertNotNil(try tx.record(.programs, id: "clean"))
            XCTAssertNil(try tx.record(.programs, id: "dirty"))
            XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["account"])
            XCTAssertEqual(try tx.cursor(.space)?.revision, 0)
            XCTAssertEqual(try tx.cursor(.account)?.revision, 17)
        }
    }
}

extension WorkoutStoreTests {
    func testReplicationWritableFilterAppliesToLateEditsAndRejectsWrongSet() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        try await store.command(in: room) { tx in try tx.write(.programs, program("p", 1)) }
        let probe = Probe { call, index in
            if index == 1 {
                XCTAssertEqual(call["rows"].elements?.first?["kind"], "programs")
                try await store.command(in: room) { tx in
                    try tx.write(.days, ["id": "late", "programId": "p", "updatedAt": 1, "deletedAt": 1])
                }
            } else { XCTAssertEqual(call["table"], "records") }
            return []
        }
        let sync = Replicator(store: store, transport: probe)
        await expectFailure(ReplicationError.invalidScope) {
            try await sync.replicate(.space, in: room, writable: [.accountSettings])
        }
        let result = try await sync.replicate(.space, in: room, writable: [.programs])
        XCTAssertEqual(result.pushed, 1)
        try await store.command(in: room) { tx in XCTAssertEqual(try tx.pendingKeys(.days), ["late"]) }
    }

    func testReplicationCursorReplacementWhilePushingKeepsUnsettledEdit() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: room)
        try await store.command(in: room) { tx in try tx.write(.programs, program("pending", 2)) }
        let probe = Probe { _, _ in
            try await store.command(in: room) { tx in
                try tx.setCursor(.space, revision: 6, knownKinds: RecordSet.space.kinds)
            }
            return []
        }
        await expectFailure(ReplicationError.staleCursor) {
            try await Replicator(store: store, transport: probe).replicate(.space, in: room)
        }
        try await store.command(in: room) { tx in
            XCTAssertEqual(try tx.pendingKeys(.programs), ["pending"])
            XCTAssertEqual(try tx.cursor(.space)?.revision, 6)
        }
    }
}

extension WorkoutStoreTests {
    func testReplicationOpaqueFieldsSurvivePullWinnerReopenAndLocalEdits() async throws {
        struct UnusedIDs: IDSource { func nextID() -> String { XCTFail("Unexpected ID allocation"); return "" } }
        let url = try temporaryStoreURL()
        let settings: JSON = ["id": "settings", "updatedAt": 10, "unit": "kg", "pending": false]
        let nested: JSON = ["pending": "opaque", "refused": true, "dirty": 1]
        let winner: JSON = [
            "id": "settings", "updatedAt": 20, "unit": "kg", "pending": 99,
            "refused": "part of the payload", "nested": nested,
        ]
        do {
            let store = try WorkoutStore(url: url, initialSpace: room)
            let probe = Probe { call, index in
                XCTAssertEqual(call["after"], index == 1 ? 0 : 12)
                return index == 1 ? [remote(settings, 12, kind: .accountSettings)] : []
            }
            let result = try await Replicator(store: store, transport: probe).replicate(.account, in: room, pullOnly: true)
            XCTAssertEqual(result.pulled, 1)
            XCTAssertEqual(result.changed.map(\.data), [settings])
        }

        for (index, original) in [settings, winner].enumerated() {
            let store = try WorkoutStore(url: url)
            let at: Int64 = index == 0 ? 11 : 21
            try await store.command(in: room) { tx in
                XCTAssertEqual(try tx.cursor(.account)?.revision, index == 0 ? 12 : 13)
                let record = try XCTUnwrap(tx.record(.accountSettings, id: "settings"))
                XCTAssertNil(record.pending)
                XCTAssertNil(record.refused)
                let value = try JSON(json: Data(record.payload.utf8))
                XCTAssertEqual(value, original)
                try tx.revise(.accountSettings, value, TrainingWrite(at: at, ids: UnusedIDs())) { $0["unit"] = "lb" }
                XCTAssertEqual(try tx.record(.accountSettings, id: "settings")?.pending, tx.version)
                XCTAssertNil(try tx.record(.accountSettings, id: "settings")?.refused)
            }
            let probe = Probe { call, _ in
                if call.has("rpc") {
                    var expected = try XCTUnwrap(original.fields)
                    expected["unit"] = "lb"
                    expected["updatedAt"] = .integer(at)
                    XCTAssertEqual(call["rows"].elements?.map { $0["data"] }, [.object(expected)])
                    if index == 1 { return [] }
                    var raw = try XCTUnwrap(winner.fields)
                    raw["dirty"] = 1
                    return [remote(.object(raw), 13, kind: .accountSettings)]
                }
                if call["after"] == 12 { return [remote(winner, 13, kind: .accountSettings)] }
                XCTAssertEqual(call["after"], 13)
                return []
            }
            let out = try await Replicator(store: store, transport: probe).replicate(.account, in: room)
            XCTAssertEqual(out.changed.map(\.data), index == 0 ? [winner] : [])
            XCTAssertEqual(out.pushed, index)
            XCTAssertEqual(out.pulled, 0)
            XCTAssertEqual(out.refused, 0)
        }

        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: room) { tx in
            let record = try XCTUnwrap(tx.record(.accountSettings, id: "settings"))
            XCTAssertNil(record.pending)
            XCTAssertNil(record.refused)
            let data = try JSON(json: Data(record.payload.utf8))
            XCTAssertEqual(data["pending"], 99)
            XCTAssertEqual(data["refused"], "part of the payload")
            XCTAssertEqual(data["nested"], nested)
            XCTAssertEqual(data["unit"], "lb")
        }
    }

    func testReplicationStagingPreservesOpaquePayloadAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let raw = #"{"id":"a","updatedAt":1,"pending":false,"refused":{"pending":true}}"#
        do {
            let store = try WorkoutStore(url: url, initialSpace: room)
            try await store.command(in: room) { tx in
                try tx.setLoadingMarker(JSONEncoder().encode(FirstLoad(id: UUID(), staged: true)))
                try tx.stage(.programs, payload: raw)
                XCTAssertThrowsError(try tx.stage(.programs, payload: #"{"id":"a","updatedAt":1,"dirty":0}"#))
            }
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: room) { tx in
            XCTAssertEqual(try tx.db.first("SELECT payload FROM staged") { $0.text(0) }, raw)
            XCTAssertNil(try tx.record(.programs, id: "a"))
            XCTAssertTrue(try tx.pendingKeys(.programs).isEmpty)
        }
    }

    func testReplicationFileExportsStripOnlyTopLevelMarksWithoutEditingSQLite() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let nested: JSON = ["pending": false, "refused": "opaque", "dirty": 1]
        let block: JSON = ["id": "p", "updatedAt": 1, "name": "Block", "weeks": 2, "isTemplate": false,
                           "pending": true, "refused": "payload", "nested": nested]
        let settings: JSON = ["id": "settings", "updatedAt": 10, "pending": false, "refused": 3, "nested": nested]
        try await store.command(in: .local) { tx in
            try tx.write(.programs, block)
            try tx.write(.accountSettings, settings)
            try tx.settle(.programs, id: "p", pending: tx.version, refused: "real reason")
        }
        let backup = try JSON(json: await store.exportPhoneBackup(in: .local, at: 100))
        let entries = try await store.programFiles(in: .local)
        let file = try JSON(json: await store.exportProgram(XCTUnwrap(entries.first), at: 100))
        let section = try XCTUnwrap(backup["spaces"].elements?.first)
        for row in [file["program"], try XCTUnwrap(section["records"]["programs"].elements?.first),
                    try XCTUnwrap(backup["account"]["accountSettings"].elements?.first)] {
            XCTAssertEqual(row["nested"], nested)
            for key in ["pending", "refused", "dirty"] { XCTAssertFalse(row.has(key)) }
        }
        try await store.command(in: .local) { tx in
            let p = try XCTUnwrap(tx.record(.programs, id: "p"))
            let s = try XCTUnwrap(tx.record(.accountSettings, id: "settings"))
            XCTAssertEqual(try JSON(json: Data(p.payload.utf8)), block)
            XCTAssertEqual(try JSON(json: Data(s.payload.utf8)), settings)
            XCTAssertEqual(p.refused, "real reason")
            XCTAssertNil(p.pending)
            XCTAssertEqual(s.pending, 1)
            XCTAssertNil(s.refused)
        }
    }

    func testReplicationMalformedWinnerRevisionsKeepEntireBatchPendingUntilValidRetry() async throws {
        let url = try temporaryStoreURL()
        let ids = ["a", "b", "c", "d"]
        do {
            let store = try WorkoutStore(url: url, initialSpace: room)
            try await store.command(in: room) { tx in
                for id in ids { try tx.write(.programs, program(id, 1)) }
            }
        }
        // A winner, an explicit refusal and an omitted acceptance precede the bad decision.
        let siblings = [remote(program("a", 2), 1), remote(program("b", 1), 0, refusal: "denied")]
        let winner = remote(program("d", 3), 2)
        let invalid: [(JSON?, String?)] = [
            (nil, nil), (.null, nil), (0, nil), (-1, nil), (.fraction(1.5), nil), ("2", nil), (true, nil),
            (0, ""), (nil, "denied"), (-1, "denied"),
        ]
        for (revision, reason) in invalid {
            var fields = try XCTUnwrap(winner.fields)
            fields["rev"] = revision
            fields["refused"] = reason.map(JSON.string)
            let bad = JSON.object(fields)
            let probe = Probe { call, _ in
                if call.has("table") { return [] }
                XCTAssertEqual(call["rows"].elements?.compactMap { $0["id"].text }, ids)
                return siblings + [bad]
            }
            let store = try WorkoutStore(url: url)
            await expectFailure(ReplicationError.invalidResponse) {
                try await Replicator(store: store, transport: probe).replicate(.space, in: room)
            }
            let reopened = try WorkoutStore(url: url)
            try await reopened.command(in: room) { tx in
                XCTAssertEqual(tx.version - 1, 1)
                XCTAssertNil(try tx.cursor(.space))
                for id in ids {
                    let row = try XCTUnwrap(tx.record(.programs, id: id))
                    XCTAssertEqual(row.pending, 1)
                    XCTAssertNil(row.refused)
                    XCTAssertEqual(row.updatedAt, 1)
                }
            }
        }
        let valid = Probe { call, _ in
            if call.has("table") { return [] }
            XCTAssertEqual(call["rows"].elements?.compactMap { $0["id"].text }, ids)
            return siblings + [winner]
        }
        let store = try WorkoutStore(url: url)
        let out = try await Replicator(store: store, transport: valid).replicate(.space, in: room)
        XCTAssertEqual(out.pushed, 1)
        XCTAssertEqual(out.refused, 1)
        XCTAssertEqual(out.changed.map(\.data), [program("a", 2), program("d", 3)])
        try await store.command(in: room) { tx in
            XCTAssertTrue(try tx.pendingKeys(.programs).isEmpty)
            XCTAssertEqual(try tx.record(.programs, id: "a")?.updatedAt, 2)
            XCTAssertEqual(try tx.record(.programs, id: "b")?.refused, "denied")
            XCTAssertNil(try tx.record(.programs, id: "c")?.refused)
            XCTAssertEqual(try tx.record(.programs, id: "d")?.updatedAt, 3)
        }
    }
}
