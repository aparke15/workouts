import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// Switching spaces in a signed-in account (#122), over the synthetic
/// provider and record server. Real SQLite, no network. both@ has their own
/// programs, a trainer (pat@) and a client (Lee).
final class SpaceSwitchingTests: XCTestCase {
    private struct IDs: IDSource {
        let counter = OSAllocatedUnfairLock(initialState: 0)
        func nextID() -> String { counter.withLock { $0 += 1; return "switch-\($0)" } }
    }

    private struct Phone {
        let store: WorkoutStore
        let account: AccountService
        let folder: URL
    }

    private let clock = OSAllocatedUnfairLock(initialState: Int64(1_000))
    private let ids = IDs()
    private static let programs = ["space-both": "program-both", "space-pat": "program-pat", "space-lee": "program-lee"]

    private func server() -> SyntheticAccountServer {
        SyntheticAccountServer(now: { [clock] in clock.withLock { $0 } })
    }

    private func write() -> TrainingWrite {
        TrainingWrite(at: clock.withLock { $0 += 10; return $0 }, ids: ids)
    }

    private func service(_ store: WorkoutStore, _ remote: SyntheticAccountServer, _ folder: URL) -> AccountService {
        AccountService(store: store, environment: .synthetic(remote, folder: folder), stamp: { [clock, ids] in
            TrainingWrite(at: clock.withLock { $0 }, ids: ids)
        })
    }

    /// Signed in, with the space onboarding picks on screen.
    private func signIn(_ email: String, _ remote: SyntheticAccountServer) async throws -> (Phone, ScopeToken) {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let store = try WorkoutStore(url: folder.appending(path: "w.sqlite"))
        let account = service(store, remote, folder)
        _ = await account.start(online: true)
        let sent = try await account.sendCode(to: email, captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        _ = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
        let ready = await account.sync(online: true)
        return (Phone(store: store, account: account, folder: folder), try XCTUnwrap(ready.trainingScope))
    }

    private func open(_ space: String, _ phone: Phone, from scope: ScopeToken) async throws -> ScopeToken {
        let next = try await phone.account.request(.switchSpace(space), from: scope, online: true)
        let opened = try XCTUnwrap(next.trainingScope)
        XCTAssertEqual(opened.shown.id, space)
        return opened
    }

    private func log(_ id: String, _ program: String, _ phone: Phone, _ scope: ScopeToken) async throws {
        let stamp = write()
        try await phone.account.perform(in: scope) { tx in
            try tx.write(.setLogs, ["id": .string(id), "programId": .string(program), "setPlanId": "elsewhere",
                                    "exerciseId": .string(program + "-row"), "week": 1, "done": true,
                                    "actualWeight": 20, "date": .integer(stamp.at), "updatedAt": .integer(stamp.at)])
        }
    }

    /// The programs and logs a screen in this scope reads.
    private func shown(_ phone: Phone, _ scope: ScopeToken) async throws -> (programs: Set<String>, logs: Set<String>) {
        try await phone.account.perform(in: scope) { tx in
            var programs = Set<String>(), logs = Set<String>()
            for id in ["program-both", "program-pat", "program-lee", "program-pat-own"] {
                if try tx.record(.programs, id: id) != nil { programs.insert(id) }
                for row in try tx.liveRows(.setLogs, program: RecordKey(id)) { logs.insert(row["id"].text ?? "") }
            }
            return (programs, logs)
        }
    }

    /// Rows of any other space left on the phone, first loads included.
    private func strays(_ phone: Phone, outside space: String) async throws -> Int64 {
        try await phone.store.withWriter { db in
            try db.integer("SELECT count(*) FROM records WHERE record_set = 'space' AND space <> ?", [.text(space)])
        }
    }

    private func logs(_ remote: SyntheticAccountServer, _ space: String) -> Set<String> {
        Set(remote.rows(in: space).filter { $0.kind == RecordKind.setLogs.rawValue }.map(\.id))
    }

    /// Every record the server holds for a space names only that space's program.
    private func checkServer(_ remote: SyntheticAccountServer, line: UInt = #line) throws {
        for (space, program) in Self.programs {
            for row in remote.rows(in: space) {
                let owner = try RecordValue(json: Data(row.data.utf8))["programId"].text ?? program
                XCTAssertEqual(owner, program, "\(row.kind) in \(space)", line: line)
            }
        }
    }

    private func fails(_ expected: AccountError, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("unexpected success", line: line) }
        catch { XCTAssertEqual(error as? AccountError, expected, "\(error)", line: line) }
    }

    // MARK: every direction

    func testSwitchSpacesEveryWayKeepsEachSpacesRowsApart() async throws {
        let remote = server()
        let (phone, first) = try await signIn("both@example.invalid", remote)
        var scope = first
        XCTAssertEqual(scope.shown.id, "space-pat", "a trainer's space opens first, as on web")
        var expected = ["space-both": Set<String>(), "space-pat": [], "space-lee": []]
        // All six directions, each with an edit the switch itself has to send.
        for (step, space) in ["space-both", "space-lee", "space-both", "space-pat", "space-lee", "space-pat", "space-both"].enumerated() {
            let from = scope.shown.id, program = try XCTUnwrap(Self.programs[from]), id = "log-\(step)"
            try await log(id, program, phone, scope)
            expected[from, default: []].insert(id)
            let old = scope
            scope = try await open(space, phone, from: old)
            let screen = try await shown(phone, scope)
            XCTAssertEqual(screen.programs, [try XCTUnwrap(Self.programs[space])], "step \(step)")
            XCTAssertEqual(screen.logs, expected[space], "step \(step)")
            let left = try await strays(phone, outside: space)
            XCTAssertEqual(left, 0, "step \(step)")
            for (place, ids) in expected { XCTAssertEqual(logs(remote, place), ids, "\(place), step \(step)") }
            try checkServer(remote)
            await fails(.scopeChanged) { _ = try await self.shown(phone, old) }
        }
    }

    func testSwitchSpacesNamesRolesAndGroupsLikeWeb() async throws {
        let remote = server()
        let (phone, first) = try await signIn("both@example.invalid", remote)
        var snapshot = await phone.account.snapshot()
        var context = try XCTUnwrap(snapshot.context)
        XCTAssertEqual(context.shownSpace?.title, "Training with pat@example.invalid")
        XCTAssertFalse(context.canEditPrograms)
        let groups = AccountSpaceGroups(context.spaces)
        XCTAssertEqual(groups.personal?.title, "My programs")
        XCTAssertEqual(groups.clients.map(\.title), ["Lee (client)"])
        XCTAssertEqual(groups.clients.map(\.members), [1])
        XCTAssertEqual(groups.trainers.map(\.id), ["space-pat"])
        snapshot = try await phone.account.request(.switchSpace("space-lee"), from: first, online: true)
        context = try XCTUnwrap(snapshot.context)
        XCTAssertEqual(context.shownSpace?.title, "Lee (client)")
        XCTAssertEqual(context.role, .trainer)
        XCTAssertTrue(context.canEditPrograms)
        let own = try await phone.account.openPersonalSpace(from: context.scope, online: true)
        XCTAssertEqual(own.context?.shownSpace?.title, "My programs")
    }

    /// The trainer and the client meet only in the space they share.
    func testSwitchSpacesClientAndTrainerSeeOnlyTheSharedSpace() async throws {
        let remote = server()
        let (client, inPat) = try await signIn("both@example.invalid", remote)
        try await log("for-pat", "program-pat", client, inPat)
        let own = try await open("space-both", client, from: inPat)
        try await log("private", "program-both", client, own)
        _ = await client.account.sync(online: true)

        let (trainer, atHome) = try await signIn("pat@example.invalid", remote)
        XCTAssertEqual(atHome.shown.id, "space-pat-own")
        let home = try await shown(trainer, atHome)
        XCTAssertEqual(home.programs, ["program-pat-own"])
        XCTAssertTrue(home.logs.isEmpty)
        await fails(.denied) {
            _ = try await trainer.account.request(.switchSpace("space-both"), from: atHome, online: true)
        }
        let still = await trainer.account.isCurrent(atHome)
        XCTAssertTrue(still, "a refused switch leaves the shown space open")
        let shared = try await open("space-pat", trainer, from: atHome)
        let seen = try await shown(trainer, shared)
        XCTAssertEqual(seen.programs, ["program-pat"])
        XCTAssertEqual(seen.logs, ["for-pat"])
        let stamp = write()
        try await trainer.account.perform(in: shared) { tx in
            let row = try XCTUnwrap(tx.record(.programs, key: "program-pat"))
            try tx.revise(.programs, RecordValue(json: Data(row.payload.utf8)), stamp) { $0["name"] = "From Pat" }
        }
        _ = try await open("space-pat-own", trainer, from: shared)
        let back = try await open("space-pat", client, from: own)
        let name = try await client.account.perform(in: back) { try $0.programLineup().schedule.entry("program-pat")?.name }
        XCTAssertEqual(name, "From Pat")
        try checkServer(remote)
    }

    // MARK: a space that is still loading

    /// Locked, but named, with everywhere else the account can go.
    private func checkLoading(_ snapshot: AccountSnapshot, line: UInt = #line) throws -> ScopeToken {
        XCTAssertEqual(snapshot.phase, .ready, line: line)
        XCTAssertTrue(snapshot.spaceLocked, line: line)
        XCTAssertNil(snapshot.trainingScope, line: line)
        let context = try XCTUnwrap(snapshot.context, line: line)
        XCTAssertEqual(context.shownSpace?.title, "Lee (client)", line: line)
        XCTAssertEqual(Set(context.spaces.map(\.id)), ["space-both", "space-pat", "space-lee"], line: line)
        return context.scope
    }

    func testSwitchSpacesAwayFromAFirstLoadThatStopped() async throws {
        let remote = server()
        let (phone, first) = try await signIn("both@example.invalid", remote)
        remote.setPullFault(.fails, space: "space-lee")
        let stopped = try await phone.account.request(.switchSpace("space-lee"), from: first, online: true)
        XCTAssertEqual(stopped.activity, .failed(.unavailable))
        _ = try checkLoading(stopped)
        // Closed and opened again before it ever finished.
        let next = Phone(store: phone.store, account: service(phone.store, remote, phone.folder), folder: phone.folder)
        let relaunched = await next.account.start(online: true)
        let scope = try checkLoading(relaunched)
        remote.setOnline(false)
        await fails(.offline) { _ = try await next.account.request(.switchSpace("space-both"), from: scope, online: true) }
        remote.setOnline(true)
        let home = try await open("space-both", next, from: scope)
        let screen = try await shown(next, home)
        XCTAssertEqual(screen.programs, ["program-both"])
        let left = try await strays(next, outside: "space-both")
        XCTAssertEqual(left, 0)
    }

    func testSwitchSpacesAwayFromAFirstLoadThatNeverAnswers() async throws {
        let remote = server(), stalled = SyntheticGate()
        let (phone, first) = try await signIn("both@example.invalid", remote)
        remote.setPullFault(.stalls(stalled), space: "space-lee")
        let entered = try await phone.account.request(.switchSpace("space-lee"), from: first, online: true, load: false)
        XCTAssertFalse(remote.events.suffix(1).contains("pull"), "the caller loads it")
        let scope = try checkLoading(entered)
        let load = Task { await phone.account.sync(online: true) }
        await stalled.wait()
        load.cancel()
        let cut = await load.value
        XCTAssertEqual(try checkLoading(cut), scope)
        let home = try await phone.account.openPersonalSpace(from: scope, online: true, load: false)
        XCTAssertTrue(home.spaceLocked)
        XCTAssertEqual(home.context?.shownSpace?.title, "My programs")
        let loaded = await phone.account.sync(online: true)
        let screen = try await shown(phone, XCTUnwrap(loaded.trainingScope))
        XCTAssertEqual(screen.programs, ["program-both"])
        let left = try await strays(phone, outside: "space-both")
        XCTAssertEqual(left, 0)
    }

    // MARK: refusals

    func testSwitchSpacesOfflineChangesNothing() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("both@example.invalid", remote)
        try await log("kept", "program-pat", phone, scope)
        await fails(.offline) { _ = try await phone.account.request(.switchSpace("space-both"), from: scope, online: false) }
        await fails(.offline) { _ = try await phone.account.openPersonalSpace(from: scope, online: false) }
        // The phone thinks it is online, but the server can't be reached.
        remote.setOnline(false)
        await fails(.offline) { _ = try await phone.account.request(.switchSpace("space-both"), from: scope, online: true) }
        let screen = try await shown(phone, scope)
        XCTAssertEqual(screen.programs, ["program-pat"])
        XCTAssertEqual(screen.logs, ["kept"])
        XCTAssertTrue(logs(remote, "space-pat").isEmpty)
        remote.setOnline(true)
        _ = try await open("space-both", phone, from: scope)
        XCTAssertEqual(logs(remote, "space-pat"), ["kept"])
        XCTAssertTrue(logs(remote, "space-both").isEmpty)
    }

    func testSwitchSpacesKeepsUnsentChangesThatCannotGoUp() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("both@example.invalid", remote)
        try await log("unsent", "program-pat", phone, scope)
        // Membership answers, but no record gets through.
        remote.expireRecords(true)
        await fails(.unsentChanges) { _ = try await phone.account.request(.switchSpace("space-both"), from: scope, online: true) }
        let screen = try await shown(phone, scope)
        XCTAssertEqual(screen.logs, ["unsent"])
        let waiting = await phone.account.snapshot()
        XCTAssertGreaterThan(waiting.pending, 0)
        remote.expireRecords(false)
        _ = try await open("space-both", phone, from: scope)
        XCTAssertEqual(logs(remote, "space-pat"), ["unsent"])
        XCTAssertTrue(logs(remote, "space-both").isEmpty)
    }

    func testSwitchSpacesWaitsForTheWorkoutInProgress() async throws {
        let remote = server(), program: RecordKey = "program-both", day: RecordKey = "program-both-day"
        let (phone, first) = try await signIn("both@example.invalid", remote)
        let scope = try await open("space-both", phone, from: first)
        let cycle = write(), start = write(), discard = write()
        try await phone.account.perform(in: scope) { try $0.addProgramCycle(program, reviewing: $0.programLineup(), cycle) }
        try await phone.account.perform(in: scope) { try $0.startWorkout(program: program, day: day, week: 1, start) }
        await fails(.activeWorkout) { _ = try await phone.account.request(.switchSpace("space-pat"), from: scope, online: true) }
        let open = try await phone.account.perform(in: scope) { try $0.session() != nil }
        XCTAssertTrue(open)
        _ = try await phone.account.perform(in: scope) { tx in
            try tx.correct(.discardWorkout(try XCTUnwrap(tx.trainingSnapshot().target)), discard) == nil
        }
        _ = try await self.open("space-pat", phone, from: scope)
        try checkServer(remote)
    }

    // MARK: lost access

    func testSwitchSpacesToARevokedSpaceStaysAndRefreshesTheList() async throws {
        let remote = server()
        let (phone, first) = try await signIn("both@example.invalid", remote)
        let scope = try await open("space-both", phone, from: first)
        remote.removeMembership("both@example.invalid", space: "space-pat")
        await fails(.denied) { _ = try await phone.account.request(.switchSpace("space-pat"), from: scope, online: true) }
        let after = await phone.account.snapshot()
        XCTAssertEqual(after.trainingScope, scope)
        XCTAssertEqual(after.context?.spaces.map(\.id), ["space-both", "space-lee"])
    }

    /// The trainer removed this client while their space was on screen.
    func testSwitchSpacesFromARevokedSpaceOpensTheAccountsOwn() async throws {
        for syncing in [true, false] {
            let remote = server()
            let (phone, scope) = try await signIn("both@example.invalid", remote)
            try await log("too-late", "program-pat", phone, scope)
            remote.removeMembership("both@example.invalid", space: "space-pat")
            if syncing {
                _ = await phone.account.sync(online: true)
            } else {
                await fails(.scopeChanged) {
                    _ = try await phone.account.request(.switchSpace("space-lee"), from: scope, online: true)
                }
            }
            let after = await phone.account.snapshot()
            let own = try XCTUnwrap(after.trainingScope)
            XCTAssertEqual(own.shown.id, "space-both")
            XCTAssertEqual(after.context?.spaces.map(\.id), ["space-both", "space-lee"])
            let screen = try await shown(phone, own)
            XCTAssertEqual(screen.programs, ["program-both"])
            XCTAssertTrue(screen.logs.isEmpty)
            let left = try await strays(phone, outside: "space-both")
            XCTAssertEqual(left, 0)
            XCTAssertTrue(logs(remote, "space-pat").isEmpty)
            await fails(.scopeChanged) { _ = try await self.shown(phone, scope) }
        }
    }

    // MARK: stale replies

    func testSwitchSpacesRefusesARequestMadeUnderAnOlderScope() async throws {
        let remote = server()
        let (phone, first) = try await signIn("both@example.invalid", remote)
        let own = try await open("space-both", phone, from: first)
        await fails(.scopeChanged) { _ = try await phone.account.request(.switchSpace("space-lee"), from: first, online: true) }
        await fails(.scopeChanged) { _ = try await phone.account.openPersonalSpace(from: first, online: true) }
        let current = await phone.account.isCurrent(own)
        XCTAssertTrue(current)
    }

    /// A pull of the old space is still out when the phone moves to another.
    func testSwitchSpacesDropsALateReplyForTheOldSpace() async throws {
        let remote = server()
        let (phone, scope) = try await signIn("both@example.invalid", remote)
        remote.peerRename(space: "space-pat", program: "program-pat", name: "Late", at: 5_000)
        let hold = remote.holdNextPull()
        let account = phone.account
        let late = Task { await account.sync(online: true) }
        await hold.arrived.wait()
        // Nothing overlaps within one service.
        await fails(.busy) { _ = try await account.request(.switchSpace("space-both"), from: scope, online: true) }
        // Another connection takes the account over and switches.
        let other = service(phone.store, remote, phone.folder)
        let taken = await other.start(online: true)
        let from = try XCTUnwrap(taken.context?.scope)
        let moved = try await other.request(.switchSpace("space-both"), from: from, online: true)
        XCTAssertEqual(moved.trainingScope?.shown.id, "space-both")
        hold.release.open()
        _ = await late.value
        let left = try await strays(phone, outside: "space-both")
        XCTAssertEqual(left, 0, "the late page is dropped")
        await fails(.scopeChanged) { _ = try await self.shown(phone, scope) }
        let settled = await account.sync(online: true)
        let own = try XCTUnwrap(settled.trainingScope)
        let screen = try await shown(phone, own)
        XCTAssertEqual(screen.programs, ["program-both"])
        try checkServer(remote)
    }
}
