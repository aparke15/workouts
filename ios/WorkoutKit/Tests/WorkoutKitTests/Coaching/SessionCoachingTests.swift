import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// Coaching through the signed-in account session (#122): the real
/// AccountService, SessionCoordinator and SQLite over the synthetic account
/// server. pat@ trains both@, who also has their own programs and a client.
final class SessionCoachingTests: XCTestCase {
    private struct IDs: IDSource {
        let prefix: String
        let counter = OSAllocatedUnfairLock(initialState: 0)
        func nextID() -> String { counter.withLock { $0 += 1; return "\(prefix)-\($0)" } }
    }

    private struct Phone {
        let store: WorkoutStore
        let account: AccountService
        let authority: SessionCoachingAuthority
        let coaching: CoachingCoordinator

        /// The scope training shows, or nil once the session has none.
        func scope() async -> ScopeToken? { await account.snapshot().trainingScope }
    }

    private let clock = OSAllocatedUnfairLock(initialState: CoachingFixtures.now)
    private static let week = "2026-12-13"

    private func server() -> SyntheticAccountServer {
        SyntheticAccountServer(now: { [clock] in clock.withLock { $0 } })
    }

    private func signIn(_ name: String, _ remote: SyntheticAccountServer) async throws -> Phone {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let store = try WorkoutStore(url: folder.appending(path: "w.sqlite"))
        let ids = IDs(prefix: "sync-" + name)
        let account = AccountService(store: store, environment: .synthetic(remote, folder: folder), stamp: { [clock] in
            TrainingWrite(at: clock.withLock { $0 }, ids: ids)
        })
        _ = await account.start(online: true)
        let sent = try await account.sendCode(to: name + "@example.invalid", captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        _ = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
        _ = await account.sync(online: true)
        let authority = SessionCoachingAuthority(service: account)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: CoachingFixtures.zone))
        let coaching = CoachingCoordinator(authority: authority, calendar: calendar, ids: IDs(prefix: "copy-" + name),
                                           now: { [clock] in clock.withLock { $0 } })
        return Phone(store: store, account: account, authority: authority, coaching: coaching)
    }

    private func expect(_ expected: CoachingError, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("expected \(expected)", line: line) }
        catch { XCTAssertEqual(error as? CoachingError, expected, "\(error)", line: line) }
    }

    /// Rows on this phone that mention `needle`, first loads included.
    private func rows(_ phone: Phone, mentioning needle: String) async throws -> Int64 {
        try await phone.store.withWriter { db in
            try db.integer("""
                SELECT (SELECT count(*) FROM records WHERE instr(payload, ?1) > 0)
                     + (SELECT count(*) FROM staged WHERE instr(payload, ?1) > 0)
                """, [.text(needle)])
        }
    }

    private func texts(_ remote: SyntheticAccountServer, _ space: String) -> String {
        remote.rows(in: space).map(\.data).joined(separator: "\n")
    }

    // MARK: spaces

    func testCoachingSessionReadsRolesAndSwitchesThroughTheAccount() async throws {
        let remote = server()
        let phone = try await signIn("both", remote)
        var state = try await phone.coaching.refresh()
        XCTAssertEqual(state.account, "synthetic-both")
        XCTAssertEqual(state.accountType, .trainer)
        XCTAssertEqual(state.shown?.id, "space-pat")
        XCTAssertEqual(state.shown?.isTrainerSpace, true)
        XCTAssertEqual(state.clients.map(\.id), ["space-lee"])
        XCTAssertEqual(state.clients.first?.inviteCode, "lee0invite00code")
        XCTAssertNil(state.shown?.inviteCode, "a client never sees the code")
        XCTAssertEqual(state.bodyShared, false)
        XCTAssertFalse(state.lostShown)

        let old = try await phone.authority.grant()
        for space in ["space-lee", "space-both", "space-pat"] {
            try await phone.coaching.show(space)
            state = try await phone.coaching.refresh()
            XCTAssertEqual(state.shown?.id, space)
            let scope = await phone.scope()
            XCTAssertEqual(scope?.shown.id, space, "training shows the same space")
        }
        // The first grant names space-pat too, and is still over.
        XCTAssertFalse(old.isValid)
        await expect(.stale) { _ = try await phone.authority.transport(for: old) }
        await expect(.stale) { _ = try await phone.authority.command(old) { try $0.coachingUnsentCount() } }
        await expect(.stale) { try await phone.authority.show("space-both", from: old) }
        await expect(.denied) { try await phone.coaching.show("space-pat-own") }
    }

    func testCoachingSessionSwitchKeepsUnsentEditsAndSaysHowMany() async throws {
        let remote = server()
        let phone = try await signIn("both", remote)
        _ = try await phone.coaching.refresh()
        try await phone.coaching.saveCheckIn(CheckInValues(sleep: 3), week: Self.week)
        let opened = await phone.scope()
        let scope = try XCTUnwrap(opened)
        try await phone.account.perform(in: scope) { tx in
            try tx.write(.exerciseNotes, CoachingFixtures.note(exercise: "program-pat-row", program: "program-pat", week: 1,
                                                               "Kept", at: CoachingFixtures.now))
        }
        remote.expireRecords(true)
        do {
            try await phone.coaching.show("space-both")
            XCTFail("unsent edits must refuse the switch")
        } catch CoachingError.unsentChanges(let count) {
            XCTAssertGreaterThan(count, 0)
        }
        let kept = await phone.scope()
        XCTAssertEqual(kept, scope)
        remote.expireRecords(false)
        try await phone.coaching.show("space-both")
        XCTAssertTrue(texts(remote, "space-pat").contains("Kept"))
        XCTAssertFalse(texts(remote, "space-both").contains("Kept"))
        let left = try await rows(phone, mentioning: "Kept")
        XCTAssertEqual(left, 0)
    }

    // MARK: both people

    func testCoachingSessionSharesCheckInsAndRepliesBetweenTwoPeople() async throws {
        let remote = server()
        let client = try await signIn("both", remote), trainer = try await signIn("pat", remote)
        _ = try await client.coaching.refresh()
        try await client.coaching.saveCheckIn(CheckInValues(sleep: 4, text: "Private week"), week: Self.week)
        try await client.coaching.syncNow()

        // Nothing crosses until the client shares it.
        var cards = try await trainer.coaching.overview()
        XCTAssertEqual(cards.map(\.id), ["space-pat"])
        XCTAssertEqual(cards.first?.checkIn, .notShared)
        XCTAssertEqual(cards.first?.summary?.active.map(\.name), ["Pat plan"])
        await expect(.notAllowed) { _ = try await trainer.coaching.setCheckInShare(true) }

        let shared = try await client.coaching.setCheckInShare(true)
        XCTAssertEqual(shared.checkInsShared, true)
        XCTAssertEqual(shared.bodyShared, false)
        cards = try await trainer.coaching.overview()
        guard case .reading(let reading)? = cards.first?.checkIn else { return XCTFail("shared check-in") }
        XCTAssertEqual(reading.values.sleep, 4)
        let weighIns = try await trainer.coaching.sharedBodyEntries("space-pat")
        XCTAssertTrue(weighIns.isEmpty)
        let onDisk = try await rows(trainer, mentioning: "Private week")
        XCTAssertEqual(onDisk, 0, "a trainer's reading stays in memory")

        // The client's note, the trainer's reply, and back.
        let opened = await client.scope()
        let scope = try XCTUnwrap(opened)
        try await client.account.perform(in: scope) { tx in
            try tx.write(.exerciseNotes, CoachingFixtures.note(exercise: "program-pat-row", program: "program-pat", week: 1,
                                                               "Felt heavy", at: CoachingFixtures.now))
        }
        try await client.coaching.syncNow()
        try await trainer.coaching.show("space-pat")
        let asked = try await trainer.coaching.noteThread(exercise: "program-pat-row", week: 1)
        XCTAssertEqual(asked.noteText, "Felt heavy")
        XCTAssertTrue(asked.waiting)
        clock.withLock { $0 += 1_000 }
        let saved = try await trainer.coaching.saveReply("Drop 5%", exercise: "program-pat-row", week: 1)
        XCTAssertTrue(saved)
        try await trainer.coaching.syncNow()
        try await client.coaching.syncNow()
        let answered = try await client.coaching.noteThread(exercise: "program-pat-row", week: 1)
        XCTAssertEqual(answered.replyText, "Drop 5%")
        await expect(.notAllowed) { _ = try await client.coaching.saveReply("Me", exercise: "program-pat-row", week: 1) }

        // Stopping takes effect on the trainer's next read.
        _ = try await client.coaching.setCheckInShare(false)
        cards = try await trainer.coaching.overview()
        XCTAssertEqual(cards.first?.checkIn, .notShared)
        XCTAssertFalse(remote.events.contains { $0.contains("Private") || $0.contains("@") })
    }

    func testCoachingSessionAssignsOnlyIntoTheChosenClientsSpace() async throws {
        let remote = server()
        let client = try await signIn("both", remote), trainer = try await signIn("pat", remote)
        _ = try await trainer.coaching.refresh()
        let programs = try await trainer.coaching.assignablePrograms()
        XCTAssertEqual(programs.map(\.name), ["Pat’s own plan"])
        let before = remote.rows(in: "space-pat-own").count
        let result = try await trainer.coaching.assign("program-pat-own", to: ["space-pat"], name: "Spring", keepWeights: true,
                                                       mode: .next)
        XCTAssertEqual(result.ok, ["space-pat"])
        XCTAssertTrue(texts(remote, "space-pat").contains("Spring"))
        XCTAssertEqual(remote.rows(in: "space-pat-own").count, before)
        for space in ["space-both", "space-lee"] { XCTAssertFalse(texts(remote, space).contains("Spring"), space) }
        let onTrainer = try await rows(trainer, mentioning: "Spring")
        XCTAssertEqual(onTrainer, 0)
        _ = await client.account.sync(online: true)
        let onClient = try await rows(client, mentioning: "Spring")
        XCTAssertGreaterThan(onClient, 0)
        // Someone else's client is not a target.
        await expect(.notAllowed) {
            _ = try await trainer.coaching.assign("program-pat-own", to: ["space-lee"], name: "No", keepWeights: true, mode: .next)
        }
    }

    func testCoachingSessionInvitesJoinsAndRemovesAClient() async throws {
        let remote = server()
        let trainer = try await signIn("pat", remote)
        let made = try await trainer.coaching.addClient(named: " Kim ")
        XCTAssertEqual(made.name, "Kim")
        XCTAssertTrue(made.awaitingClient)
        await expect(.longName) { _ = try await trainer.coaching.addClient(named: String(repeating: "k", count: 81)) }
        let code = try XCTUnwrap(made.inviteCode)

        // a@ has their own programs and no trainer yet.
        let kim = try await signIn("a", remote)
        await expect(.notAllowed) { _ = try await kim.coaching.addClient(named: "X") }
        await expect(.invalidCode) { _ = try await kim.coaching.join(code: "0000000000000000") }
        remote.expireInvite(made.id)
        await expect(.expiredCode) { _ = try await kim.coaching.join(code: code) }
        let renewed = try await trainer.coaching.newInviteCode(for: made.id)
        let fresh = try XCTUnwrap(renewed.inviteCode)
        XCTAssertNotEqual(fresh, code)
        await expect(.invalidCode) { _ = try await kim.coaching.join(code: code) }
        let joined = try await kim.coaching.join(code: InviteCode.grouped(fresh))
        XCTAssertEqual(joined.label, "training with pat@example.invalid")
        try await kim.coaching.show(joined.id)
        let other = try await signIn("b", remote)
        await expect(.usedCode) { _ = try await other.coaching.join(code: fresh) }

        await expect(.needsConfirmation) { _ = try await trainer.coaching.removeClient(made.id, confirmed: false) }
        // The trainer's phone learns who joined from its next list.
        let full = try await trainer.coaching.refresh()
        XCTAssertEqual(full.clients.first { $0.id == made.id }?.members, 2)
        let removed = try await trainer.coaching.removeClient(made.id, confirmed: true)
        XCTAssertTrue(removed.awaitingClient)
        // The client's phone finds out from a fresh list, then its next sync leaves.
        let lost = try await kim.coaching.refresh()
        XCTAssertTrue(lost.lostShown)
        let gone = try await kim.authority.grant()
        _ = await kim.account.sync(online: true)
        XCTAssertFalse(gone.isValid)
        let after = try await kim.coaching.refresh()
        XCTAssertEqual(after.shown?.id, "space-a")
        XCTAssertTrue(after.trainers.isEmpty)
    }

    // MARK: ended grants

    func testCoachingSessionDropsRepliesThatOutliveTheirScope() async throws {
        let remote = server()
        let phone = try await signIn("both", remote)
        for operation in [CoachingOperation.spaces, .sharedCheckIns, .records] {
            let opened = await phone.scope()
            let scope = try XCTUnwrap(opened)
            let target = scope.shown.id == "space-both" ? "space-pat" : "space-both"
            let hold = remote.hold(operation)
            let coaching = phone.coaching
            let late = Task { try await coaching.overview() }
            await hold.arrived.wait()
            // The switcher, outside the coaching screens.
            let moved = try await phone.account.request(.switchSpace(target), from: scope, online: true)
            XCTAssertEqual(moved.trainingScope?.shown.id, target)
            hold.release.open()
            await expect(.stale) { _ = try await late.value }
        }
    }

    func testCoachingSessionLocksWhenTheAccountEnds() async throws {
        let remote = server()
        for revoked in [true, false] {
            let phone = try await signIn("both", remote)
            _ = try await phone.coaching.refresh()
            let grant = try await phone.authority.grant()
            XCTAssertTrue(grant.isValid)
            if revoked {
                remote.revokeSessions()
                await expect(.locked) { _ = try await phone.coaching.refresh() }
                let locked = await phone.account.snapshot()
                XCTAssertEqual(locked.phase, .locked(.signInAgain))
            } else {
                _ = try await phone.account.signOut(discardUnsent: true, online: true)
            }
            XCTAssertFalse(grant.isValid)
            await expect(.locked) { _ = try await phone.coaching.refresh() }
            await expect(.stale) { _ = try await phone.authority.command(grant) { try $0.coachingUnsentCount() } }
        }
    }

    func testCoachingSessionOfflineKeepsTheListAndSavesLocally() async throws {
        let remote = server()
        let phone = try await signIn("both", remote)
        remote.setOnline(false)
        // Never read online, so the type is unknown rather than unset.
        var state = try await phone.coaching.refresh()
        XCTAssertNil(state.accountType)
        XCTAssertFalse(state.accountTypeKnown)
        remote.setOnline(true)
        _ = try await phone.coaching.refresh()
        remote.setOnline(false)
        state = try await phone.coaching.refresh()
        XCTAssertEqual(state.accountType, .trainer)
        XCTAssertEqual(state.spaces.map(\.id), ["space-both", "space-pat", "space-lee"])
        await expect(.offline) { _ = try await phone.coaching.setBodyShare(true) }
        await expect(.offline) { try await phone.coaching.show("space-both") }
        let saved = try await phone.coaching.saveCheckIn(CheckInValues(sleep: 5), week: Self.week)
        XCTAssertTrue(saved)
        await expect(.offline) { try await phone.coaching.syncNow() }
        remote.setOnline(true)
        try await phone.coaching.syncNow()
        let waiting = await phone.account.snapshot()
        XCTAssertEqual(waiting.pending, 0)
        XCTAssertEqual(waiting.trainingScope?.shown.id, "space-pat")
    }

    /// No safe replay contract yet, so nothing may reach the server.
    func testCoachingSessionNeverLeavesOrDeletes() async throws {
        let remote = server()
        let client = try await signIn("both", remote), trainer = try await signIn("pat", remote)
        XCTAssertFalse(client.coaching.allowsDepartures)
        await expect(.departuresUnavailable) { _ = try await client.coaching.review(.leave) }
        try await trainer.coaching.show("space-pat")
        await expect(.departuresUnavailable) { _ = try await trainer.coaching.review(.deleteSpace) }
        let grant = try await trainer.authority.grant()
        await expect(.departuresUnavailable) { try await trainer.authority.depart(.deleteSpace, from: grant) }
        let state = try await client.coaching.refresh()
        XCTAssertEqual(state.shown?.members, 2)
        XCTAssertFalse(remote.rows(in: "space-pat").isEmpty)
    }
}
