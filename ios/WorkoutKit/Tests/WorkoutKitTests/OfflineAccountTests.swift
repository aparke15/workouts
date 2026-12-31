import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// Training after a relaunch without a connection (docs/adr/0013). Real
/// SQLite reopened from its file, and the synthetic provider.
final class OfflineAccountTests: XCTestCase {
    private struct IDs: IDSource {
        let counter = OSAllocatedUnfairLock(initialState: 0)
        func nextID() -> String { counter.withLock { $0 += 1; return "offline-\($0)" } }
    }

    private let clock = OSAllocatedUnfairLock(initialState: Int64(1_000))
    private let ids = IDs()
    private var folder: URL!
    private var remote: SyntheticAccountServer!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        remote = SyntheticAccountServer(now: { [clock] in clock.withLock { $0 } })
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private var session: URL { folder.appending(path: "synthetic-session") }

    private func write() -> TrainingWrite {
        TrainingWrite(at: clock.withLock { $0 += 10; return $0 }, ids: ids)
    }

    private func store() throws -> WorkoutStore { try WorkoutStore(url: folder.appending(path: "w.sqlite")) }

    /// A new store, coordinator and grant, as after the app was closed.
    private func launch() throws -> AccountService {
        AccountService(store: try store(), environment: .synthetic(remote, folder: folder), stamp: { [clock, ids] in
            TrainingWrite(at: clock.withLock { $0 }, ids: ids)
        })
    }

    @discardableResult
    private func signIn(_ account: AccountService, _ email: String) async throws -> AccountSnapshot {
        let sent = try await account.sendCode(to: email, captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        _ = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
        return await account.sync(online: true)
    }

    private func signedIn(_ email: String) async throws {
        let account = try launch()
        _ = await account.start(online: true)
        let ready = try await signIn(account, email)
        XCTAssertNotNil(ready.trainingScope)
        XCTAssertEqual(ready.activity, .idle)
    }

    private func offlineLaunch() async throws -> (AccountService, ScopeToken) {
        remote.setOnline(false)
        let account = try launch()
        let opened = await account.start(online: false)
        XCTAssertEqual(opened.phase, .ready)
        XCTAssertEqual(opened.activity, .offline)
        return (account, try XCTUnwrap(opened.trainingScope))
    }

    private func start(_ account: AccountService, _ scope: ScopeToken, _ program: String) async throws {
        let start = write()
        try await account.perform(in: scope) {
            try $0.startWorkout(program: RecordKey(program), day: RecordKey(program + "-day"), week: 1, start)
        }
    }

    private func log(_ account: AccountService, _ scope: ScopeToken, _ program: String, set: Int) async throws {
        let stamp = write()
        try await account.perform(in: scope) {
            try $0.logSet(plan: RecordKey(program + "-row:w1:s\(set)"), weight: 22, reps: 10, stamp)
        }
    }

    private func finish(_ account: AccountService, _ scope: ScopeToken) async throws {
        let stamp = write()
        _ = try await account.perform(in: scope) { try $0.finishWorkout(stamp) }
    }

    /// Regenerate the synthetic program's sets, which the seed leaves out.
    private func plan(_ program: String) async throws {
        let account = try launch()
        _ = await account.start(online: true)
        let ready = await account.sync(online: true)
        let scope = try XCTUnwrap(ready.trainingScope), stamp = write()
        try await account.perform(in: scope) {
            try $0.addProgramCycle(RecordKey(program), reviewing: $0.programLineup(), stamp)
        }
        let sent = await account.sync(online: true)
        XCTAssertEqual(sent.pending, 0)
    }

    private func logs(in space: String) -> Int {
        remote.rows(in: space).filter { $0.kind == "setLogs" }.count
    }

    private func closed(_ lock: AccountSnapshot.Lock, _ message: String, line: UInt = #line) async throws {
        let sent = remote.events.count
        let account = try launch()
        let opened = await account.start(online: false)
        XCTAssertEqual(opened.phase, .locked(lock), message, line: line)
        XCTAssertNil(opened.context, message, line: line)
        XCTAssertEqual(remote.events.count, sent, message, line: line)
    }

    func testOfflineAccountRelaunchMidWorkoutKeepsEverySetAndSendsAfterTheServerConfirms() async throws {
        try await signedIn("a@example.invalid")
        try await plan("program-a")
        // However long ago the phone last reached the server.
        clock.withLock { $0 += 400 * 86_400_000 }
        let (first, scope) = try await offlineLaunch()
        XCTAssertEqual(scope.shown.id, "space-a")
        XCTAssertEqual(scope.account, "synthetic-a")
        try await start(first, scope, "program-a")
        try await log(first, scope, "program-a", set: 1)

        // The app is closed between sets.
        let (second, reopened) = try await offlineLaunch()
        try await log(second, reopened, "program-a", set: 2)
        try await finish(second, reopened)
        let waiting = await second.sync(online: false)
        XCTAssertGreaterThanOrEqual(waiting.pending, 3)
        XCTAssertEqual(logs(in: "space-a"), 0)

        // The phone thinks it is connected, but nothing answers.
        let unreachable = await second.sync(online: true)
        XCTAssertEqual(unreachable.trainingScope, reopened)
        XCTAssertEqual(unreachable.activity, .offline)
        XCTAssertEqual(unreachable.pending, waiting.pending)

        let before = remote.events.count
        remote.setOnline(true)
        let synced = await second.sync(online: true)
        XCTAssertEqual(synced.trainingScope, reopened, "the same grant, so nothing on screen closes")
        XCTAssertEqual(synced.activity, .idle)
        XCTAssertEqual(synced.pending, 0)
        XCTAssertEqual(logs(in: "space-a"), 2)
        XCTAssertEqual(Array(remote.events[before...].prefix(2)), ["resume", "membership"])
    }

    func testOfflineAccountOpensBeforeAStalledServerAnswers() async throws {
        try await signedIn("a@example.invalid")
        try await plan("program-a")
        let hold = remote.holdNextRenewal()
        let account = try launch()
        let opened = await account.start(online: true)
        let scope = try XCTUnwrap(opened.trainingScope)
        XCTAssertEqual(opened.activity, .syncing, "not synced until the server says so")
        let round = Task { await account.sync(online: true) }
        await hold.arrived.wait()
        try await start(account, scope, "program-a")
        try await log(account, scope, "program-a", set: 1)
        XCTAssertEqual(logs(in: "space-a"), 0)
        hold.release.open()
        let synced = await round.value
        XCTAssertEqual(synced.trainingScope, scope)
        XCTAssertEqual(synced.pending, 0)
        XCTAssertEqual(logs(in: "space-a"), 1)
    }

    func testOfflineAccountSignedOutElsewhereKeepsUnsentSetsForItsOwnerOnly() async throws {
        try await signedIn("a@example.invalid")
        try await plan("program-a")
        let (account, scope) = try await offlineLaunch()
        try await start(account, scope, "program-a")
        try await log(account, scope, "program-a", set: 1)
        try await log(account, scope, "program-a", set: 2)
        try await finish(account, scope)
        remote.setOnline(true)
        remote.revokeSessions()
        let before = remote.events.count
        let locked = await account.sync(online: true)
        XCTAssertEqual(locked.phase, .locked(.signInAgain))
        XCTAssertNil(locked.context)
        XCTAssertEqual(remote.events[before...].filter { $0 != "resume" }, [], "no request follows the refusal")
        do {
            try await start(account, scope, "program-a")
            XCTFail("the space is closed")
        } catch { XCTAssertEqual(error as? AccountError, .scopeChanged) }
        try await closed(.signInAgain, "a refused session stays closed offline")

        // Someone else on this phone can neither open nor send them.
        let next = try launch()
        _ = await next.start(online: true)
        do {
            try await signIn(next, "b@example.invalid")
            XCTFail("another account took over")
        } catch { XCTAssertEqual(error as? AccountError, .otherAccount) }
        XCTAssertEqual(logs(in: "space-a") + logs(in: "space-b"), 0)

        let back = try await signIn(next, "a@example.invalid")
        XCTAssertEqual(back.pending, 0)
        XCTAssertEqual(logs(in: "space-a"), 2)
        XCTAssertEqual(logs(in: "space-b"), 0)
        // A new sign-in as the same person keeps the space available offline.
        _ = try await offlineLaunch()
    }

    func testOfflineAccountClientKeepsTheirRoleThenLosesARemovedSpaceUnsent() async throws {
        try await signedIn("client@example.invalid")
        let (account, scope) = try await offlineLaunch()
        let opened = await account.snapshot()
        XCTAssertEqual(opened.context?.role, .client)
        XCTAssertEqual(opened.context?.canEditPrograms, false)
        XCTAssertEqual(opened.context?.shownSpace?.title, "Training with coach@example.invalid")
        let stamp = write()
        do {
            _ = try await account.perform(in: scope) {
                try $0.copyProgram("program-coach", name: "Mine", asTemplate: false, reviewing: $0.programLineup(), stamp)
            }
            XCTFail("a client can't add programs")
        } catch { XCTAssertEqual(error as? ProgramPermissionError, .trainerOnly) }
        try await account.perform(in: scope) { tx in
            try tx.write(.setLogs, ["id": "client-log", "programId": "program-coach", "setPlanId": "elsewhere",
                "exerciseId": "program-coach-row", "week": 1, "done": true, "actualWeight": 20,
                "date": .integer(stamp.at), "updatedAt": .integer(stamp.at)])
        }

        remote.setOnline(true)
        remote.removeMembership("client@example.invalid", space: "space-coach")
        let before = remote.events.count
        let removed = await account.sync(online: true)
        XCTAssertEqual(removed.phase, .ready)
        XCTAssertNil(removed.trainingScope)
        XCTAssertFalse(remote.events[before...].prefix { $0 != "membership" }.contains("push"))
        XCTAssertEqual(logs(in: "space-coach"), 0)
        let kept = try await store().withWriter { db in
            (try db.integer("SELECT count(*) FROM records WHERE record_set = 'space'"),
             try db.integer("SELECT count(*) FROM account_session WHERE membership IS NOT NULL"))
        }
        XCTAssertEqual(kept.0, 0)
        XCTAssertEqual(kept.1, 0, "nothing is remembered of a lost space")
        try await closed(.offline, "no space is left to open")
    }

    func testOfflineAccountNeedsAReadableSessionForTheSameOwner() async throws {
        try await signedIn("a@example.invalid")
        let saved = try Data(contentsOf: session)
        try Data("unreadable".utf8).write(to: session)
        try await closed(.storage, "unreadable")
        try FileManager.default.removeItem(at: session)
        try await closed(.storage, "missing")
        // A well-formed item from another sign-in names another instance and owner.
        let text = String(decoding: saved, as: UTF8.self)
        try Data(text.replacingOccurrences(of: "synthetic-a", with: "synthetic-b").utf8).write(to: session)
        try await closed(.storage, "another owner")
        try saved.write(to: session)
        _ = try await offlineLaunch()
    }

    func testOfflineAccountStaysClosedWithoutAConfirmedSpaceOrDuringSignOut() async throws {
        try await signedIn("a@example.invalid")
        // A store from before the space was remembered needs one connection.
        try await store().withWriter { try $0.execute("UPDATE account_session SET membership = NULL") }
        try await closed(.offline, "never confirmed on this version")
        let account = try launch()
        let online = await account.start(online: true)
        XCTAssertNotNil(online.trainingScope)
        let (offline, _) = try await offlineLaunch()

        let leaving = try await offline.signOut(discardUnsent: false, online: false)
        XCTAssertEqual(leaving.phase, .signingOut)
        let relaunched = try launch()
        let waiting = await relaunched.start(online: false)
        XCTAssertEqual(waiting.phase, .signingOut)
        XCTAssertNil(waiting.context)
    }

    /// The server refuses a trainer's workout note in a client's space, so
    /// one written offline could never be sent.
    func testOfflineTrainerCannotWriteAClientsNotes() async throws {
        try await signedIn("coach@example.invalid")
        let online = try launch()
        _ = await online.start(online: true)
        let own = await online.sync(online: true)
        _ = try await online.request(.switchSpace("space-coach"), from: XCTUnwrap(own.trainingScope), online: true)
        let (offline, scope) = try await offlineLaunch()
        XCTAssertEqual(scope.shown.id, "space-coach")
        do {
            try await offline.perform(in: scope) { try $0.checkMayWriteNotes() }
            XCTFail("the client writes these")
        } catch { XCTAssertEqual(error as? ProgramPermissionError, .clientWritesNotes) }
        // A trainer still edits the program itself.
        try await offline.perform(in: scope) { try $0.checkMayEdit() }
    }

    /// What the server refused stays listed, to fix or discard, without it.
    func testOfflineAccountStillShowsRefusedChanges() async throws {
        var options = SyntheticAccountServer.Options()
        options.refuseSettings = true
        remote = SyntheticAccountServer(options: options, now: { [clock] in clock.withLock { $0 } })
        try await signedIn("a@example.invalid")
        let (account, scope) = try await offlineLaunch()
        try await account.perform(in: scope) {
            _ = try $0.put(.accountSettings, payload: #"{"id":"settings","unit":"kg","updatedAt":2000}"#)
        }
        remote.setOnline(true)
        let refused = await account.sync(online: true)
        XCTAssertEqual(refused.refusals.count, 1)

        let (offline, _) = try await offlineLaunch()
        let opened = await offline.snapshot()
        XCTAssertEqual(opened.refused, 1)
        XCTAssertEqual(opened.refusals, refused.refusals)
    }

    func testOfflineAccountStaysClosedWhileALeaveOrDeleteIsUnanswered() async throws {
        try await signedIn("a@example.invalid")
        for action in ["leave", "deleteSpace", "deleteAccount", "forget", "removed"] {
            let request = Departure(rawValue: action) == nil ? "" : UUID().uuidString
            try await store().withWriter {
                try $0.execute("""
                    INSERT INTO lifecycle_pending SELECT 1, owner, space, generation, ?, ? FROM shown_space
                    """, [.text(action), .text(request)])
            }
            if action == "deleteAccount" {
                let waiting = await (try launch()).start(online: false)
                XCTAssertEqual(waiting.phase, .deleting(.waiting))
                XCTAssertNil(waiting.context)
            } else {
                try await closed(.offline, action)
            }
            try await store().withWriter {
                XCTAssertEqual(try $0.integer("SELECT count(*) FROM lifecycle_pending"), 1, action)
                try $0.execute("DELETE FROM lifecycle_pending")
            }
        }
        _ = try await offlineLaunch()
    }

    func testOfflineAccountUpgradeKeepsTheSessionAndUnsentRows() async throws {
        try await signedIn("a@example.invalid")
        let (account, scope) = try await offlineLaunch()
        try await account.perform(in: scope) {
            _ = try $0.put(.accountSettings, payload: #"{"id":"settings","unit":"kg","updatedAt":2000}"#)
        }
        // The same database as the version before left it.
        let db = try Database(url: folder.appending(path: "w.sqlite"))
        try db.execute("ALTER TABLE account_session DROP COLUMN membership")
        try db.execute("DROP TABLE shared_library")
        try db.execute("DELETE FROM migrations WHERE version >= 14")
        try await closed(.offline, "nothing remembered yet")
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 15)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM account_session WHERE phase = 'active'"), 1)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE pending IS NOT NULL"), 1)

        remote.setOnline(true)
        let upgraded = try launch()
        _ = await upgraded.start(online: true)
        let synced = await upgraded.sync(online: true)
        XCTAssertEqual(synced.pending, 0)
        _ = try await offlineLaunch()
    }
}
