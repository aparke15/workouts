import SQLite3
import os
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

private typealias JSON = RecordValue
private let setting: JSON = ["id": "settings", "unit": "kg", "updatedAt": 10]
private let changed: JSON = ["id": "settings", "unit": "lb", "updatedAt": 20]
private let memberships = [Membership(home.id, .personal), Membership("next", .trainer)]
private let choice = RestoreSelection.section(0, includeAccount: false)

private enum Step: Sendable {
    case list([Membership])
    case push(RecordSet, JSON, [JSON])
    case pull(RecordSet, Int, [JSON])
    case decide(Departure, Bool)

    func answer(_ request: LifecycleRequest) throws -> LifecycleResponse {
        switch (self, request) {
        case (.list(let list), .membership): return .membership(list)
        case (.decide(let action, let accepted), .depart(let decision)):
            XCTAssertEqual(action, decision.action)
            return .decision(decision, accepted: accepted)
        case (.push(let set, let expected, let reply), .records(let actual, let bytes)):
            XCTAssertEqual(set, actual)
            let kind: RecordKind = set == .account ? .accountSettings : .programs
            let row: JSON = ["kind": .string(kind.rawValue), "id": expected["id"], "data": expected,
                             "updated_at": expected["updatedAt"]]
            XCTAssertEqual(try JSON(json: bytes), ["rpc": set == .account ? "push_account_records" : "push_records",
                                                   "rows": .array([row])])
            return .records(try JSON.array(reply).jsonData())
        case (.pull(let set, let after, let rows), .records(let actual, let bytes)):
            XCTAssertEqual(set, actual)
            XCTAssertEqual(try JSON(json: bytes), [
                "table": set == .account ? "account_records" : "records",
                "after": .integer(Int64(after)), "kinds": .strings(set.kinds.map(\.rawValue)), "limit": 1000,
            ])
            return .records(try JSON.array(rows).jsonData())
        default:
            XCTFail("Wrong dispatch")
            throw Interrupted.unexpectedRequest
        }
    }
}

/// Pause either just before handoff or after the synthetic server has
/// inspected the bytes and calculated its reply. No polling or sleeps.
private final class Wire: LifecycleTransport {
    struct Events: Sendable {
        var starts = 0
        var departures = [PendingDeparture]()
    }
    let events = OSAllocatedUnfairLock(initialState: Events())
    let scope: SyncBinding
    let steps: [Step]
    let before: Bool
    let pause: @Sendable () async throws -> Void

    init(_ binding: SyncBinding, _ steps: [Step], before: Bool = false,
         pause: @escaping @Sendable () async throws -> Void = {}) {
        scope = binding
        self.steps = steps
        self.before = before
        self.pause = pause
    }

    func prepare() async throws -> PreparedTransport {
        let index = events.withLock { $0.starts }
        guard steps.indices.contains(index) else {
            XCTFail("Unexpected request at step \(index)")
            throw Interrupted.unexpectedRequest
        }
        let last = index + 1 == steps.count
        if last && before { try await pause() }
        return PreparedTransport(binding: scope) { [self] request in
            events.withLock {
                XCTAssertEqual($0.starts, index)
                $0.starts += 1
                if case .depart(let op) = request { $0.departures.append(op) }
            }
            let response = try steps[index].answer(request)
            return { [self] in
                if last && !before { try await pause() }
                return response
            }
        }
    }

    func runner(_ store: WorkoutStore) -> SyncLifecycle {
        SyncLifecycle(store: store, binding: scope, transport: self)
    }

    func check(_ count: Int? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(events.withLock { $0.starts }, count ?? steps.count, file: file, line: line)
    }
}

private func rejected<E: Error & Equatable>(_ error: E, line: UInt = #line,
                                            _ action: () async throws -> Void) async {
    do {
        try await action()
        XCTFail("Expected \(error)", line: line)
    } catch let thrown { XCTAssertEqual(thrown as? E, error, "\(thrown)", line: line) }
}

private enum Stage: CaseIterable {
    case discovery, accountPush, accountPage, accountEnd, spacePush, spacePage, spaceEnd
    case firstPage, firstEnd, stagedPage, stagedEnd

    var first: Bool { self == .firstPage || self == .firstEnd || staged }
    var staged: Bool { self == .stagedPage || self == .stagedEnd }
    var steps: [Step] {
        var result: [Step] = [.list(memberships)]
        if self == .discovery { return result }
        if self == .accountPush {
            return result + [.push(.account, setting, [arrival(3, .accountSettings, changed)])]
        }
        if self == .accountPage || self == .accountEnd {
            result.append(.pull(.account, 0, [arrival(3, .accountSettings, changed)]))
            if self == .accountEnd { result.append(.pull(.account, 3, [])) }
            return result
        }
        result.append(.pull(.account, 0, []))
        if self == .spacePush {
            return result + [.push(.space, block("private"), [arrival(4, .programs, block("private", 30))])]
        }
        result.append(.pull(.space, 0, [arrival(5, .programs, block("incoming"))]))
        if self == .spaceEnd || self == .firstEnd || self == .stagedEnd {
            result.append(.pull(.space, 5, []))
        }
        return result
    }

    func seed(_ store: WorkoutStore) async throws {
        try await store.command(in: home) { tx in
            if !first { try tx.setCursor(.space, revision: 0, knownKinds: RecordSet.space.kinds) }
            if staged { try tx.acceptRemote(.programs, data: block("local")) }
            if self == .spacePush { try tx.write(.programs, block("private")) }
            if self == .accountPush { try tx.write(.accountSettings, setting) }
            else { try tx.acceptRemote(.accountSettings, data: setting) }
        }
    }
}

private enum Intervention: CaseIterable {
    case renewal, leave, deleteSpace, deleteAccount, forget, change, switchSpace, restore

    func interrupt(_ other: WorkoutStore, _ binding: SyncBinding, stage: Stage) async throws {
        let offline = Wire(binding, [])
        switch self {
        case .renewal:
            await other.revokeSync(binding)
            _ = try await other.bindSync(account: "sam", in: home)
        case .forget, .change:
            _ = try await offline.runner(other).forget(replacingWith: self == .change ? "lee" : nil)
        case .switchSpace:
            let wire = Wire(binding, [.list(memberships)])
            if stage == .spacePush {
                await rejected(LifecycleError.unsentChanges) { _ = try await wire.runner(other).switchTo("next") }
            } else { _ = try await wire.runner(other).switchTo("next") }
            wire.check()
        case .leave where stage == .spacePush:
            // The trainer keeps the client's log, so it goes up first.
            let wire = Wire(binding, [.list([Membership(home.id, .client)])])
            await rejected(LifecycleError.unsentChanges) { _ = try await wire.runner(other).depart(.leave) }
            wire.check()
        case .leave, .deleteSpace, .deleteAccount:
            let action: Departure = self == .leave ? .leave : (self == .deleteSpace ? .deleteSpace : .deleteAccount)
            let list = [Membership(home.id, action == .leave ? .client : .trainer)]
            let wire = Wire(binding, (action == .deleteAccount ? [] : [.list(list)]) + [.decide(action, true)])
            _ = try await wire.runner(other).depart(action)
            wire.check()
        case .restore:
            let bytes = try BackupRules.phoneSnapshot([.programs: [block("restored")]], at: 10).jsonData()
            if stage.first {
                await rejected(PhoneBackupError.loading) {
                    _ = try await other.previewRoleRestore(bytes, in: home, selection: choice, now: 50)
                }
                await other.revokeRestoreSession()
            } else {
                let preview = try await other.previewRoleRestore(bytes, in: home, selection: choice, now: 50)
                let count = try await other.confirmRoleRestore(preview, confirmedOwner: "sam", selection: choice, stamp())
                XCTAssertEqual(count, 1)
            }
        }
        offline.check()
    }
}

// Independent of the store's visibility rules. These observations include
// locked and staged rows and never print IDs or payloads.
private struct Observation: Sendable, Equatable {
    let revision, rows, staged, spaceCursor, accountCursor: Int64

    static func read(_ store: WorkoutStore) async throws -> Self {
        try await store.withWriter { db in
            try Self(revision: db.integer("SELECT version FROM shown_space"),
                     rows: db.integer("SELECT count(*) FROM records"),
                     staged: db.integer("SELECT count(*) FROM staged"),
                     spaceCursor: db.integer("SELECT coalesce(max(revision), -1) FROM cursors WHERE record_set = 'space'"),
                     accountCursor: db.integer("SELECT coalesce(max(revision), -1) FROM cursors WHERE record_set = 'account'"))
        }
    }
}

private func committedRevision(_ store: WorkoutStore) async throws -> Int64 {
    try await store.withWriter { try $0.integer("SELECT version FROM shown_space") }
}

extension WorkoutStoreTests {
    func testLifecycleInterleavingsAtPreparationAndAfterServerRead() async throws {
        for stage in Stage.allCases {
            for event in Intervention.allCases {
                for before in [true, false] {
                    let url = try temporaryStoreURL()
                    let first = try WorkoutStore(url: url, initialSpace: home)
                    let other = try WorkoutStore(url: url)
                    try await stage.seed(first)
                    let grant = try await first.bindSync(account: "sam", in: home)
                    if event == .restore {
                        try await other.installRestoreSession(accountID: "sam",
                            membership: .trainer(spaceID: home.id, personal: true), in: home, binding: grant)
                    }
                    let stopped = OSAllocatedUnfairLock<Observation?>(initialState: nil)
                    let wire = Wire(grant, stage.steps, before: before) {
                        try await event.interrupt(other, grant, stage: stage)
                        let saved = try await Observation.read(other)
                        stopped.withLock { $0 = saved }
                    }
                    await rejected(ReplicationError.invalidated) {
                        try await wire.runner(first).sync { stamp() }
                    }
                    wire.check(stage.steps.count - (before ? 1 : 0))
                    let reopened = try WorkoutStore(url: url)
                    let initial = try XCTUnwrap(stopped.withLock { $0 })
                    let final = try await Observation.read(reopened)
                    let timing = before ? "prepare" : "reply"
                    let label = "\(stage) \(timing) -> \(event) -> resume -> reopen"
                    XCTAssertEqual(final, initial, label)
                    print("S4 \(label) expectedDelta=0 rows=\(final.rows - initial.rows) staged=\(final.staged - initial.staged) "
                          + "cursors=\(final.accountCursor),\(final.spaceCursor) revisionDelta=\(final.revision - initial.revision)")
                    let shown = try await reopened.shownSpace()
                    let retained = event == .renewal || event == .restore || ((event == .switchSpace || event == .leave) && stage == .spacePush)
                    if retained {
                        XCTAssertEqual(shown, home)
                        try await reopened.command(in: home) { tx in
                            if stage == .accountPush { XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["settings"]) }
                            if stage == .spacePush { XCTAssertEqual(try tx.pendingKeys(.programs).contains("private"), true) }
                            if stage.first {
                                XCTAssertEqual(tx.spaceAvailability, stage.staged ? .localPrograms : .locked)
                                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), stage == .stagedEnd ? 1 : 0)
                            }
                            if event == .restore && !stage.first {
                                XCTAssertNotNil(try tx.record(.programs, id: "restored"))
                            }
                        }
                    } else {
                        await rejected(StoreError.wrongSpace) { try await first.command(in: home) { _ in } }
                        let accountGone = event == .forget || event == .change || event == .deleteAccount
                        XCTAssertEqual(shown.owner, accountGone ? (event == .change ? .account("lee") : .anonymous) : home.owner)
                        XCTAssertEqual(shown.id, event == .switchSpace ? "next" : "local")
                        try await reopened.command(in: shown) { tx in
                            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE space IS NOT NULL"), 0)
                            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 0)
                            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM cursors WHERE space IS NOT NULL"), 0)
                            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM loading"), event == .switchSpace ? 1 : 0)
                            XCTAssertEqual(try tx.record(.accountSettings, id: "settings") == nil, accountGone)
                            if accountGone { XCTAssertNil(try tx.cursor(.account)) }
                        }
                    }
                }
            }
        }
    }
}

extension WorkoutStoreTests {
    func testLifecycleDepartureCrashRetryReusesDecisionAndBlocksOtherWork() async throws {
        for mode in ["lost", "rollback", "cancel", "newSession"] {
            let url = try temporaryStoreURL()
            let store = try WorkoutStore(url: url, initialSpace: home)
            _ = try await swapBeforeLoad(store, count: 2, moved: 1, staged: true)
            try await store.command(in: home) { tx in
                try tx.write(.accountSettings, setting)
                try tx.settle(.accountSettings, id: "settings", pending: tx.version, refused: "bad")
                try tx.write(.programs, block("unsent"))
                try tx.write(.programs, block("refused"))
                try tx.settle(.programs, id: "refused", pending: tx.version, refused: "denied")
                try tx.saveUndo(Data([1]))
                try tx.scheduleRegeneration("p")
                try tx.observeReturnedPlan("e:w1:s2", program: "p")
            }
            try await offline(store, [.pull(0, pages[0]), .offline(3)])
            let key = try await store.bindSync(account: "sam", in: home)
            let other = try WorkoutStore(url: url)
            let wire = Wire(key, [.list([Membership(home.id, .trainer)]), .decide(.deleteSpace, true)]) {
                let blocked = Wire(key, [])
                await rejected(ReplicationError.busy) { _ = try await blocked.runner(other).switchTo("next") }
                await rejected(LifecycleError.pendingDecision) { try await other.command(in: home) { _ in } }
                switch mode {
                case "lost": throw Interrupted.offline
                case "rollback":
                    try await store.withWriter { db in
                        try db.execute("""
                            CREATE TEMP TRIGGER abort_clear BEFORE UPDATE OF generation ON shown_space
                            BEGIN SELECT RAISE(ABORT, 'cleanup'); END
                            """)
                    }
                case "cancel": withUnsafeCurrentTask { $0?.cancel() }
                default: _ = try await other.bindSync(account: "sam", in: home)
                }
            }
            let op = Task { try await wire.runner(store).depart(.deleteSpace) }
            do {
                _ = try await op.value
                XCTFail("Expected suspended operation to fail")
            } catch Interrupted.offline { XCTAssertEqual(mode, "lost") }
            catch StoreError.sqlite(_, _, let message) { XCTAssertEqual(message, "cleanup"); XCTAssertEqual(mode, "rollback") }
            catch is CancellationError { XCTAssertEqual(mode, "cancel") }
            catch ReplicationError.invalidated { XCTAssertEqual(mode, "newSession") }
            wire.check()
            let saved = try XCTUnwrap(wire.events.withLock { $0.departures.first })
            let reopened = try WorkoutStore(url: url)
            let fresh = try await reopened.bindSync(account: "sam", in: home)
            let blocked = Wire(fresh, [])
            await rejected(LifecycleError.pendingDecision) { try await blocked.runner(reopened).sync { stamp() } }
            await rejected(LifecycleError.pendingDecision) { _ = try await blocked.runner(reopened).depart(.leave) }
            await rejected(LifecycleError.pendingDecision) { try await reopened.command(in: home) { _ in } }
            await rejected(LifecycleError.pendingDecision) {
                _ = try await reopened.switchShownSpace(owner: .anonymous, id: "local")
            }
            blocked.check()
            try await reopened.withWriter { db in
                XCTAssertEqual(try db.integer("SELECT count(*) FROM staged"), 3)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM active_session"), 1)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM workout_swap_slots"), 1)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM sync_returned_plans"), 1)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE refused IS NOT NULL"), 2)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE pending IS NOT NULL"), 1)
            }
            let retry = Wire(fresh, [.decide(.deleteSpace, true)])
            let empty = try await retry.runner(reopened).depart(.deleteSpace)
            XCTAssertEqual(retry.events.withLock { $0.departures }, [saved])
            try await WorkoutStore(url: url).command(in: empty) { tx in
                XCTAssertEqual(try tx.record(.accountSettings, id: "settings")?.refused, "bad")
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 1)
                XCTAssertEqual(try tx.db.integer("""
                    SELECT (SELECT count(*) FROM loading) + (SELECT count(*) FROM staged) +
                           (SELECT count(*) FROM sync_regeneration) + (SELECT count(*) FROM sync_swapped_plans) +
                           (SELECT count(*) FROM sync_returned_plans) + (SELECT count(*) FROM workout_swap_slots) +
                           (SELECT count(*) FROM undo) + (SELECT count(*) FROM active_session) +
                           (SELECT count(*) FROM cursors) + (SELECT count(*) FROM lifecycle_pending)
                    """), 0)
            }
        }
    }

    func testLifecycleRejectionKeepsPendingAndRefusedEditsAndIsolatesAccounts() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in try tx.write(.programs, block("anonymous")) }
        let original = try await store.switchShownSpace(owner: home.owner, id: home.id)
        try await store.command(in: original) { tx in
            try tx.write(.accountSettings, setting)
            try tx.write(.programs, block("private"))
            try tx.settle(.programs, id: "private", pending: tx.version, refused: "denied")
            try tx.setCursor(.space, revision: 23, knownKinds: RecordSet.space.kinds)
        }
        let key = try await store.bindSync(account: "sam", in: original)
        let switcher = Wire(key, [.list(memberships)])
        await rejected(LifecycleError.unsentChanges) { _ = try await switcher.runner(store).switchTo("next") }
        let denied = Wire(key, [.list(memberships)])
        await rejected(LifecycleError.denied) { _ = try await denied.runner(store).depart(.deleteSpace) }
        let changed = Wire(key, [.list([Membership(home.id, .client, membership: UUID())])])
        await rejected(LifecycleError.changed) { _ = try await changed.runner(store).depart(.leave, membership: UUID()) }
        let refusal = Wire(key, [.decide(.deleteAccount, false)])
        await rejected(LifecycleError.denied) { _ = try await refusal.runner(store).depart(.deleteAccount) }
        let reopened = try WorkoutStore(url: url)
        let same = try await reopened.shownSpace()
        XCTAssertEqual(same.generation, original.generation + 1)
        try await reopened.command(in: same) { tx in
            XCTAssertEqual(try tx.record(.programs, id: "private")?.refused, "denied")
            XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["settings"])
            XCTAssertEqual(try tx.cursor(.space)?.revision, 23)
        }
        let replacing = try await reopened.bindSync(account: "sam", in: same)
        let lee = try await Wire(replacing, []).runner(reopened).forget(replacingWith: "lee")
        let enter = try await reopened.bindSync(account: "lee", in: lee)
        let next = try await Wire(enter, [.list(memberships)]).runner(reopened).switchTo(home.id)
        let signedIn = try await reopened.bindSync(account: "lee", in: next)
        // Lee's own space adopts what the phone held before any account.
        // Sam's rows are gone. The first load comes before the push.
        let peer = Wire(signedIn, [.list(memberships), .pull(.account, 0, []), .pull(.space, 0, []),
                                   .push(.space, block("anonymous"), []), .pull(.space, 0, [])])
        try await peer.runner(reopened).sync { stamp() }
        peer.check()
        try await reopened.command(in: next) { tx in
            XCTAssertNil(try tx.record(.programs, id: "private"))
            XCTAssertNotNil(try tx.record(.programs, id: "anonymous"))
            XCTAssertNil(try tx.record(.accountSettings, id: "settings"))
        }
        let local = try await Wire(signedIn, []).runner(reopened).forget()
        try await store.command(in: local) { tx in
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
        }
    }

    func testLifecycleRegeneratedRestoredOverrideNeverReachesNewerManualGoal() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        try await store.installRestoreSession(accountID: "sam", membership: .trainer(spaceID: home.id, personal: true),
                                              in: home)
        var fields = try XCTUnwrap(manual.fields)
        fields["updatedAt"] = 10
        fields["goalWeight"] = 25
        fields["override"] = ["weight": 60, "reps": 5, "propagate": false]
        let bytes = try BackupRules.phoneSnapshot([.programs: [block("p")], .days: [day("d", "p")],
                                                     .exercises: [exercise], .setPlans: [.object(fields)]], at: 10).jsonData()
        let preview = try await store.previewRoleRestore(bytes, in: home, selection: choice, now: 100)
        _ = try await store.confirmRoleRestore(preview, confirmedOwner: "sam", selection: choice, stamp())
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: home) { tx in
            let restored = try payload(tx, .setPlans, "e:w1:s1")
            XCTAssertEqual(restored["override"]["weight"], 60)
            XCTAssertEqual(restored["goalWeight"], 20)
            XCTAssertEqual(restored["updatedAt"], 100)
        }
        XCTAssertEqual(manual["override"]["weight"], 80)
        XCTAssertEqual(manual["updatedAt"], 50)
        let key = try await reopened.bindSync(account: "sam", in: home)
        let blocked = Wire(key, [])
        await rejected(LifecycleError.incompatibleRestore) { try await blocked.runner(reopened).sync { stamp() } }
        blocked.check()
        await reopened.revokeSync(key)
        let server = GoalServer(rows: [arrival(7, .setPlans, manual)])
        await rejected(LifecycleError.incompatibleRestore) {
            try await Replicator(store: reopened, transport: server).syncSpace(in: home) { stamp() }
        }
        let untouched = await server.value(.setPlans, manual.id)
        let writes = await server.planWrites
        XCTAssertEqual(untouched, manual)
        XCTAssertTrue(writes.isEmpty)
        let phone = try WorkoutStore(url: temporaryStoreURL())
        let review = try await phone.previewPhoneRestore(bytes, in: .local, includeAccount: false, now: 100)
        _ = try await phone.confirmPhoneRestore(review, stamp())
        await rejected(ReplicationError.invalidScope) { _ = try await phone.bindSync(account: "sam", in: .local) }
        await rejected(LifecycleError.incompatibleRestore) {
            _ = try await phone.showSpaceForSync(from: .local, account: "sam", id: home.id)
        }
        try await phone.command(in: .local) { tx in
            XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s1")["override"]["weight"], 60)
        }
    }
}

extension WorkoutStoreTests {
    func testLifecycleFailedLocalWipeStaysLockedUntilRetryAfterRelaunch() async throws {
        for revoked in [false, true] {
            let url = try temporaryStoreURL()
            let original = try WorkoutStore(url: url, initialSpace: home)
            try await original.command(in: home) { tx in
                try tx.write(.accountSettings, setting)
                try tx.write(.programs, block("protected"))
            }
            let key = try await original.bindSync(account: "sam", in: home)
            try await original.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER protect BEFORE UPDATE OF generation ON shown_space
                    BEGIN SELECT RAISE(ABORT, 'failed cleanup'); END
                    """)
            }
            let fail = Wire(key, revoked ? [.list([])] : [])
            do {
                if revoked { try await fail.runner(original).sync { stamp() } }
                else { _ = try await fail.runner(original).forget(replacingWith: "lee") }
                XCTFail("Expected rollback")
            } catch StoreError.sqlite(_, _, let text) { XCTAssertEqual(text, "failed cleanup") }
            fail.check()
            let reopened = try WorkoutStore(url: url)
            await rejected(ReplicationError.invalidScope) { _ = try await reopened.bindSync(account: "lee", in: home) }
            let retryKey = try await reopened.bindSync(account: "sam", in: home)
            await rejected(LifecycleError.pendingDecision) { try await reopened.sessionCommand(retryKey) { _ in } }
            await rejected(LifecycleError.pendingDecision) { try await original.command(in: home) { _ in } }
            let retry = Wire(retryKey, [])
            if revoked {
                await rejected(LifecycleError.denied) { try await retry.runner(reopened).sync { stamp() } }
            } else {
                await rejected(LifecycleError.pendingDecision) { try await retry.runner(reopened).sync { stamp() } }
                _ = try await retry.runner(reopened).forget(replacingWith: "lee")
            }
            retry.check()
            let next = try await original.shownSpace()
            XCTAssertEqual(next.owner, revoked ? home.owner : .account("lee"))
            try await original.command(in: next) { tx in
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE space IS NOT NULL"), 0)
                XCTAssertEqual(try tx.pendingKeys(.accountSettings), revoked ? ["settings"] : [])
            }
        }
    }

    func testLifecycleWrongTransportOverlappingPassAndStaleSessionCannotReadOrDispatch() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        let other = try WorkoutStore(url: url)
        let wrong = try await WorkoutStore(url: temporaryStoreURL(), initialSpace: home).bindSync(account: "sam", in: home)
        let grant = try await store.bindSync(account: "sam", in: home)
        try await store.sessionCommand(grant) { tx in try tx.write(.accountSettings, setting) }
        let mixed = Wire(wrong, [.list(memberships)])
        let invalid = SyncLifecycle(store: store, binding: grant, transport: mixed)
        await rejected(ReplicationError.invalidated) { try await invalid.sync { stamp() } }
        mixed.check(0)
        let probe = Wire(grant, [.list(memberships), .push(.account, setting, [])]) {
            let blocked = Wire(grant, [])
            await rejected(ReplicationError.busy) { try await blocked.runner(other).sync { stamp() } }
            await rejected(ReplicationError.invalidated) {
                try await Replicator(store: other, transport: LoadTransport([])).syncSpace(in: home) { stamp() }
            }
            let fresh = try await other.bindSync(account: "sam", in: home)
            await store.revokeSync(grant)
            await rejected(ReplicationError.invalidated) { try await store.sessionCommand(grant) { _ in } }
            await rejected(ReplicationError.invalidated) { _ = try await blocked.runner(store).forget() }
            blocked.check()
            try await other.sessionCommand(fresh) { tx in try tx.write(.accountSettings, changed) }
            let next = Wire(fresh, [.list(memberships), .push(.account, changed, []), .pull(.account, 0, []),
                                    .pull(.space, 0, []), .pull(.space, 0, [])])
            try await next.runner(other).sync { stamp() }
            next.check()
        }
        await rejected(ReplicationError.invalidated) { try await probe.runner(store).sync { stamp() } }
        probe.check()
        try await store.command(in: home) { tx in
            XCTAssertEqual(try payload(tx, .accountSettings, "settings"), changed)
            XCTAssertTrue(try tx.pendingKeys(.accountSettings).isEmpty)
        }
        let accent = ShownSpace(owner: .account("caf\u{e9}"), id: "caf\u{e9}")
        let alternate = "cafe\u{301}"
        let unicode = try WorkoutStore(url: temporaryStoreURL(), initialSpace: accent)
        await rejected(ReplicationError.invalidScope) { _ = try await unicode.bindSync(account: alternate, in: accent) }
        let exact = try await unicode.bindSync(account: "caf\u{e9}", in: accent)
        let almost = Wire(exact, [.list([Membership(alternate, .personal)])])
        await rejected(LifecycleError.denied) { try await almost.runner(unicode).sync { stamp() } }
        almost.check()
    }

    func testLifecycleSwitchRechecksEditsAndStaleRestoreAcrossRoundTrip() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        let other = try WorkoutStore(url: url)
        let grant = try await store.bindSync(account: "sam", in: home)
        let pending = Wire(grant, [.list(memberships)]) {
            try await other.sessionCommand(grant) { tx in try tx.write(.programs, block("lastEdit")) }
        }
        await rejected(LifecycleError.unsentChanges) { _ = try await pending.runner(store).switchTo("next") }
        try await other.sessionCommand(grant) { tx in
            let previous = try XCTUnwrap(tx.record(.programs, id: "lastEdit")?.pending)
            try tx.settle(.programs, id: "lastEdit", pending: previous)
        }
        try await store.installRestoreSession(accountID: "sam", membership: .trainer(spaceID: home.id, personal: true),
                                              in: home, binding: grant)
        let file = try BackupRules.phoneSnapshot([.programs: [block("private")]], at: 10).jsonData()
        let review = try await store.previewRoleRestore(file, in: home, selection: choice, now: 100)
        let stale = Wire(grant, [.list(memberships)])
        let next = try await stale.runner(other).switchTo("next")
        let renewed = try await other.bindSync(account: "sam", in: next)
        let incoming = Wire(renewed, [.list(memberships), .pull(.account, 0, []),
                                      .pull(.space, 0, [arrival(2, .programs, block("public"))]),
                                      .pull(.space, 2, []), .pull(.space, 2, [])])
        try await incoming.runner(other).sync { stamp() }
        incoming.check()
        await rejected(PhoneBackupError.stalePreview) {
            _ = try await store.confirmRoleRestore(review, confirmedOwner: "sam", selection: choice, stamp())
        }
        try await other.sessionCommand(renewed) { tx in
            XCTAssertNotNil(try tx.record(.programs, id: "public"))
            XCTAssertNil(try tx.record(.programs, id: "private"))
            XCTAssertNil(try tx.record(.programs, id: "lastEdit"))
        }
        let back = try await Wire(renewed, [.list(memberships)]).runner(other).switchTo(home.id)
        XCTAssertEqual(back.generation, 2)
        await rejected(ReplicationError.invalidated) { _ = try await stale.runner(store).depart(.deleteAccount) }
        stale.check()
        await rejected(StoreError.wrongSpace) { _ = try await store.bindSync(account: "sam", in: home) }
        try await other.command(in: back) { tx in
            XCTAssertEqual(tx.spaceAvailability, .locked)
            XCTAssertNil(try tx.cursor(.space))
        }
    }

    func testLifecycleStaleMembershipAndDestructiveRepliesCannotClearNextAccount() async throws {
        for afterDispatch in [false, true] {
            let url = try temporaryStoreURL()
            let store = try WorkoutStore(url: url, initialSpace: home)
            let other = try WorkoutStore(url: url)
            let old = try await store.bindSync(account: "sam", in: home)
            let list = [Membership(home.id, .client)]
            let stale = Wire(old, afterDispatch ? [.list(list), .decide(.leave, true)] : [.list(list)]) {
                let renewal = try await other.bindSync(account: "sam", in: home)
                let next = try await Wire(renewal, []).runner(other).forget(replacingWith: "lee")
                let key = try await other.bindSync(account: "lee", in: next)
                try await other.sessionCommand(key) { tx in try tx.write(.accountSettings, changed) }
            }
            await rejected(ReplicationError.invalidated) { _ = try await stale.runner(store).depart(.leave) }
            stale.check()
            let reopened = try WorkoutStore(url: url)
            let next = try await reopened.shownSpace()
            XCTAssertEqual(next.owner, .account("lee"))
            try await reopened.command(in: next) { tx in
                XCTAssertEqual(try payload(tx, .accountSettings, "settings"), changed)
                XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["settings"])
            }
        }
    }

    func testLifecycleUpgradeFromEightRetainsUnsentAndStagedRowsAfterFailedMigration() async throws {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        for (index, migrate) in Database.migrations.prefix(8).enumerated() {
            try migrate(db, home)
            try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
        }
        let tx = StoreCommand(db: db, space: home, version: 1, loading: nil, receiving: nil)
        try tx.write(.programs, block("local"))
        _ = try tx.prepareFirstLoad()
        try tx.stage(.programs, payload: String(decoding: block("arrival").jsonData(), as: UTF8.self))
        try db.execute("CREATE TABLE lifecycle_pending (sentinel INTEGER)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 8)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM sqlite_schema WHERE name = 'restored_programs'"), 0)
        try db.execute("DROP TABLE lifecycle_pending")
        let store = try WorkoutStore(url: url)
        let original = try Database(url: url.appendingPathExtension("v8.recovery"), readOnly: true)
        XCTAssertEqual(try original.integer("SELECT max(version) FROM migrations"), 8)
        XCTAssertEqual(try original.integer("SELECT count(*) FROM staged"), 1)
        try await store.command(in: home) { tx in
            XCTAssertEqual(tx.spaceAvailability, .localPrograms)
            XCTAssertEqual(try tx.pendingKeys(.programs), ["local"])
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM staged"), 1)
            XCTAssertEqual(try tx.db.integer("SELECT max(version) FROM migrations"), 15)
        }
    }
}

extension WorkoutStoreTests {
    func testLifecycleLateClientPageCannotReachPersonalSpaceDuringOrAfterLoading() async throws {
        for partial in [false, true] {
            let url = try temporaryStoreURL()
            let client = ShownSpace(owner: home.owner, id: "client")
            let store = try WorkoutStore(url: url, initialSpace: client)
            let second = try WorkoutStore(url: url)
            let old = try await store.bindSync(account: "sam", in: client)
            let list = [Membership(client.id, .client)] + memberships
            let stale = Wire(old, [.list(list), .pull(.account, 0, []),
                                   .pull(.space, 0, [arrival(4, .programs, block("client-only"))])]) {
                let leave = Wire(old, [.list(list), .decide(.leave, true)])
                let none = try await leave.runner(second).depart(.leave)
                let empty = try await second.bindSync(account: "sam", in: none)
                let personal = try await Wire(empty, [.list(memberships)]).runner(second).switchTo(home.id)
                let grant = try await second.bindSync(account: "sam", in: personal)
                let prefix: [Step] = [.list(memberships), .pull(.account, 0, []),
                                      .pull(.space, 0, [arrival(3, .programs, block("mine"))]), .pull(.space, 3, [])]
                let start = Wire(grant, partial ? prefix : prefix + [.pull(.space, 3, [])]) {
                    if partial { throw Interrupted.offline }
                }
                do { try await start.runner(second).sync { stamp() } }
                catch Interrupted.offline { XCTAssertTrue(partial) }
                start.check()
            }
            await rejected(ReplicationError.invalidated) { try await stale.runner(store).sync { stamp() } }
            stale.check()
            let reopened = try WorkoutStore(url: url)
            let personal = try await reopened.shownSpace()
            XCTAssertEqual(personal.id, home.id)
            try await reopened.command(in: personal) { tx in
                XCTAssertEqual(tx.spaceAvailability, partial ? .locked : .ready)
                XCTAssertEqual(try tx.cursor(.space)?.revision, 3)
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE space = 'client' OR id = 'client-only'"), 0)
            }
            let grant = try await reopened.bindSync(account: "sam", in: personal)
            let peer = Wire(grant, [.list(memberships), .pull(.account, 0, []), .pull(.space, 3, [])]
                            + (partial ? [.pull(.space, 3, [])] : []))
            try await peer.runner(reopened).sync { stamp() }
            peer.check()
            try await reopened.sessionCommand(grant) { tx in
                XCTAssertEqual(tx.spaceAvailability, .ready)
                XCTAssertNotNil(try tx.record(.programs, id: "mine"))
                XCTAssertNil(try tx.record(.programs, id: "client-only"))
                XCTAssertFalse(try tx.hasPendingSpaceRows())
            }
        }
    }

    func testLifecycleSwitchFailureRollsBackClearAndRefusesActiveWorkout() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        _ = try await swapBeforeLoad(store, count: 1, moved: 1, staged: false)
        let key = try await store.bindSync(account: "sam", in: home)
        let transition = Wire(key, [.list(memberships)])
        await rejected(LifecycleError.activeWorkout) { _ = try await transition.runner(store).switchTo("next") }
        try await store.sessionCommand(key) { tx in
            XCTAssertNotNil(try tx.session())
            try tx.setActiveSession(nil)
        }
        try await store.withWriter { db in
            try db.execute("""
                CREATE TEMP TRIGGER stop_switch AFTER INSERT ON loading
                BEGIN SELECT RAISE(ABORT, 'new space'); END
                """)
        }
        let before = try await committedRevision(store)
        do {
            _ = try await Wire(key, [.list(memberships)]).runner(store).switchTo("next")
            XCTFail("Expected rollback")
        } catch StoreError.sqlite(_, _, let text) { XCTAssertEqual(text, "new space") }
        let reopened = try WorkoutStore(url: url)
        let after = try await committedRevision(reopened)
        XCTAssertEqual(before, after)
        try await reopened.sessionCommand(key) { tx in
            XCTAssertEqual(try tx.cursor(.space)?.revision, 5)
            XCTAssertNotNil(try tx.record(.programs, id: "p"))
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM workout_swap_slots"), 1)
        }
        let next = try await Wire(key, [.list(memberships)]).runner(reopened).switchTo("next")
        try await store.command(in: next) { tx in
            XCTAssertEqual(tx.spaceAvailability, .locked)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM workout_swap_slots"), 0)
        }
    }

    func testLifecycleInvalidatedPreparedDeleteNeverDispatchesAndResumesOnlyWithFreshGrant() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url, initialSpace: home)
        let old = try await store.bindSync(account: "sam", in: home)
        let prepare = Wire(old, [.decide(.deleteAccount, true)], before: true) {
            await store.revokeSync(old)
        }
        await rejected(ReplicationError.invalidated) { _ = try await prepare.runner(store).depart(.deleteAccount) }
        prepare.check(0)
        let reopened = try WorkoutStore(url: url)
        let key = try await reopened.bindSync(account: "sam", in: home)
        let saved = try await reopened.withWriter { db in
            try db.first("SELECT request FROM lifecycle_pending") { $0.text(0) }
        }
        let wire = Wire(key, [.decide(.deleteAccount, true)])
        let signedOut = try await wire.runner(reopened).depart(.deleteAccount)
        XCTAssertEqual(signedOut.owner, .anonymous)
        XCTAssertEqual(wire.events.withLock { $0.departures.first?.request.uuidString }, saved ?? nil)
    }
}

extension WorkoutStoreTests {
    func testLifecycleReviewRemovalCannotBeCancelledOrUndoneByAnAbortedInsert() async throws {
        enum Stop: CaseIterable { case reply, beforeCommit, abort }
        for stop in Stop.allCases {
            let url = try temporaryStoreURL()
            do {
                let store = try WorkoutStore(url: url, initialSpace: home)
                let other = try WorkoutStore(url: url)
                let old = try await store.bindSync(account: "sam", in: home)
                try await other.installRestoreSession(accountID: "sam",
                    membership: .trainer(spaceID: home.id, personal: true), in: home, binding: old)
                try await store.sessionCommand(old) { tx in
                    try tx.write(.programs, block("protected"))
                    try tx.write(.accountSettings, setting)
                }
                let wire = Wire(old, [.list([])]) {
                    switch stop {
                    case .reply:
                        withUnsafeCurrentTask { $0?.cancel() }
                    case .beforeCommit:
                        #if DEBUG
                        await store.withWriter { db in
                            _ = sqlite3_update_hook(db.testHandle, { _, op, _, table, _ in
                                if op == SQLITE_INSERT, let table, String(cString: table) == "lifecycle_pending" {
                                    withUnsafeCurrentTask { $0?.cancel() }
                                }
                            }, nil)
                        }
                        #else
                        withUnsafeCurrentTask { $0?.cancel() }
                        #endif
                    case .abort:
                        try await store.withWriter { db in
                            try db.execute("""
                                CREATE TEMP TRIGGER deny_lock BEFORE INSERT ON lifecycle_pending
                                BEGIN SELECT RAISE(ABORT, 'initial lock'); END
                                """)
                        }
                    }
                }
                let attempt = Task { try await wire.runner(store).sync { stamp() } }
                do {
                    try await attempt.value
                    XCTFail("Removal must stop sync")
                } catch is CancellationError { XCTAssertNotEqual(stop, .abort) }
                catch StoreError.sqlite(_, _, let text) {
                    XCTAssertEqual(stop, .abort)
                    XCTAssertEqual(text, "initial lock")
                }
                wire.check()
                await rejected(ReplicationError.invalidated) {
                    try await other.sessionCommand(old) { tx in _ = try tx.record(.programs, id: "protected") }
                }
                await rejected(ReplicationError.invalidated) {
                    try await store.sessionCommand(old) { tx in try tx.write(.programs, block("forbidden")) }
                }
                await rejected(LifecycleError.pendingDecision) { try await other.command(in: home) { _ in } }
                let file = try BackupRules.phoneSnapshot([.accountSettings: [changed]], at: 20).jsonData()
                await rejected(PhoneBackupError.stalePreview) {
                    _ = try await other.previewRoleRestore(file, in: home, selection: .accountOnly, now: 50)
                }
                try await other.withWriter { db in
                    XCTAssertEqual(try db.integer("SELECT count(*) FROM lifecycle_pending WHERE action = 'removed'"),
                                   stop == .abort ? 0 : 1)
                    XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 2)
                }
            }
            // Even when the first write failed, closing every connection
            // and reopening in this process must not bypass the denial.
            let reopened = try WorkoutStore(url: url)
            let fresh = try await reopened.bindSync(account: "sam", in: home)
            await rejected(LifecycleError.pendingDecision) {
                try await reopened.sessionCommand(fresh) { tx in try tx.write(.programs, block("too early")) }
            }
            let retry = Wire(fresh, [])
            await rejected(LifecycleError.denied) { try await retry.runner(reopened).sync { stamp() } }
            retry.check()
            let next = try await reopened.shownSpace()
            XCTAssertEqual(next, ShownSpace(owner: home.owner, id: "local", generation: 1))
            try await reopened.command(in: next) { tx in
                XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["settings"])
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE space IS NOT NULL"), 0)
            }
        }
    }

    func testLifecycleReviewStaleRemovalCannotRevokeSuccessorAtSameGeneration() async throws {
        let url = try temporaryStoreURL()
        let first = try WorkoutStore(url: url, initialSpace: home)
        let second = try WorkoutStore(url: url)
        let prior = try await first.bindSync(account: "sam", in: home)
        let replacement = OSAllocatedUnfairLock<SyncBinding?>(initialState: nil)
        let stale = Wire(prior, [.list([])]) {
            let next = try await second.bindSync(account: "sam", in: home)
            replacement.withLock { $0 = next }
            try await second.sessionCommand(next) { tx in try tx.write(.programs, block("new")) }
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let attempt = Task { try await stale.runner(first).switchTo("next") }
        await rejected(ReplicationError.invalidated) { _ = try await attempt.value }
        let current = try XCTUnwrap(replacement.withLock { $0 })
        try await first.sessionCommand(current) { tx in
            XCTAssertEqual(try tx.pendingKeys(.programs), ["new"])
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM lifecycle_pending"), 0)
            try tx.write(.accountSettings, changed)
        }
    }

    func testLifecycleReviewBoundRestoreConsumesGrantOnlyOnCommit() async throws {
        for selected in [RestoreSelection.accountOnly, choice] {
            let url = try temporaryStoreURL()
            let writer = try WorkoutStore(url: url, initialSpace: home)
            let peer = try WorkoutStore(url: url)
            let binding = try await writer.bindSync(account: "sam", in: home)
            let membership = RestoreMembership.trainer(spaceID: home.id, personal: true)
            try await peer.installRestoreSession(accountID: "sam", membership: membership, in: home, binding: binding)
            let file = try BackupRules.phoneSnapshot([.programs: [block("saved")], .accountSettings: [setting]], at: 10).jsonData()
            let newer = try BackupRules.phoneSnapshot([.accountSettings: [changed]], at: 20).jsonData()
            let preview = try await peer.previewRoleRestore(file, in: home, selection: selected, now: 50)
            try await peer.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER fail_restore BEFORE INSERT ON records
                    BEGIN SELECT RAISE(ABORT, 'retry restore'); END
                    """)
            }
            do {
                _ = try await peer.confirmRoleRestore(preview, confirmedOwner: "sam", selection: selected, stamp())
                XCTFail("Expected rollback")
            } catch StoreError.sqlite(_, _, let text) { XCTAssertEqual(text, "retry restore") }
            try await writer.sessionCommand(binding) { tx in
                XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records"), 0)
            }
            try await peer.withWriter { try $0.execute("DROP TRIGGER fail_restore") }
            let count = try await peer.confirmRoleRestore(preview, confirmedOwner: "sam", selection: selected, stamp())
            XCTAssertEqual(count, 1)
            await rejected(ReplicationError.invalidated) { try await writer.sessionCommand(binding) { _ in } }
            await rejected(RoleRestoreError.noSession) {
                _ = try await peer.confirmRoleRestore(preview, confirmedOwner: "sam", selection: selected, stamp())
            }
            await writer.revokeSync(binding)
            do {
                let forbidden = try await peer.previewRoleRestore(newer, in: home, selection: .accountOnly, now: 100)
                XCTFail("Consumed grant still issued a fresh preview")
                _ = try await peer.confirmRoleRestore(forbidden, confirmedOwner: "sam", selection: .accountOnly, stamp())
                XCTFail("Consumed grant still restored account records")
            } catch RoleRestoreError.noSession {}
            await rejected(RoleRestoreError.noSession) {
                _ = try await writer.previewRoleRestore(newer, in: home, selection: .accountOnly, now: 100)
            }
            let next = try await writer.bindSync(account: "sam", in: home)
            try await peer.installRestoreSession(accountID: "sam", membership: membership, in: home, binding: next)
            await writer.revokeSync(binding)
            await rejected(PhoneBackupError.stalePreview) {
                _ = try await peer.confirmRoleRestore(preview, confirmedOwner: "sam", selection: selected, stamp())
            }
            let review = try await peer.previewRoleRestore(newer, in: home, selection: .accountOnly, now: 100)
            let applied = try await peer.confirmRoleRestore(review, confirmedOwner: "sam", selection: .accountOnly, stamp())
            XCTAssertEqual(applied, 1)
        }
    }
}

extension WorkoutStoreTests {
    func testStandaloneTimerForgetRemovesOnlyAccountRunsAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            _ = try tx.changeTimer(.start(TimerDraft(.emom), fromEditor: true),
                                   reviewing: tx.timerLibrary(), stamp())
        }
        let original = try await store.switchShownSpace(owner: home.owner, id: home.id)
        let privateRun = try await store.command(in: original) { tx in
            var draft = TimerDraft(.tabata)
            draft.name = "Private"
            return try tx.changeTimer(.start(draft, fromEditor: true), reviewing: tx.timerLibrary(), stamp())
        }
        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: original) { tx in
            XCTAssertEqual(try tx.resumedTimers()?.running?.title, "Private")
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM standalone_runs"), 2)
        }
        let binding = try await reopened.bindSync(account: "sam", in: original)
        let lee = try await Wire(binding, []).runner(reopened).forget(replacingWith: "lee")
        let after = try WorkoutStore(url: url)
        try await after.command(in: lee) { tx in
            XCTAssertNil(try tx.resumedTimers())
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM standalone_runs"), 1)
            XCTAssertThrowsError(try tx.changeTimer(.run(.cancel), reviewing: privateRun, stamp()))
        }
        let other = try await after.bindSync(account: "lee", in: lee)
        let local = try await Wire(other, []).runner(after).forget()
        try await WorkoutStore(url: url).command(in: local) { tx in
            XCTAssertEqual(try tx.resumedTimers()?.running?.draft.timer, TimerPreset.emom.timer)
        }
        let again = try await after.switchShownSpace(owner: home.owner, id: home.id)
        try await WorkoutStore(url: url).command(in: again) { tx in
            XCTAssertNil(try tx.resumedTimers())
        }
    }
}
