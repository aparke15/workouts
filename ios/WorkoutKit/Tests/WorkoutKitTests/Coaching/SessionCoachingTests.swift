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
        let folder: URL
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
        return Phone(folder: folder, store: store, account: account, authority: authority, coaching: coaching)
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

    // MARK: leaving and deleting

    private func note(_ phone: Phone, _ text: String) async throws {
        let opened = await phone.scope()
        let scope = try XCTUnwrap(opened)
        try await phone.account.perform(in: scope) { tx in
            try tx.write(.exerciseNotes, CoachingFixtures.note(exercise: "program-pat-row", program: "program-pat", week: 1,
                                                               text, at: CoachingFixtures.now))
        }
    }

    private func departs(_ remote: SyntheticAccountServer) -> Int { remote.events.count { $0 == "depart" } }

    /// The app opens again over the same files.
    private func relaunch(_ phone: Phone, _ remote: SyntheticAccountServer) throws -> AccountService {
        let store = try WorkoutStore(url: phone.folder.appending(path: "w.sqlite"))
        let ids = IDs(prefix: "again")
        return AccountService(store: store, environment: .synthetic(remote, folder: phone.folder), stamp: { [clock] in
            TrainingWrite(at: clock.withLock { $0 }, ids: ids)
        })
    }

    private func spaces(_ name: String, _ remote: SyntheticAccountServer) -> [String] {
        remote.memberIDs(name + "@example.invalid")
    }

    func testDepartureClientLeavesAndCannotReturnWithoutANewCode() async throws {
        let remote = server()
        let client = try await signIn("both", remote), trainer = try await signIn("pat", remote)
        let before = try await client.coaching.setBodyShare(true)
        XCTAssertEqual(before.departures, .available)
        let oldCode = remote.inviteCode("space-pat")
        // A note still waiting goes up before the trainer's space closes here.
        try await note(client, "Last words")
        let review = try await client.coaching.review(.leave)
        await expect(.needsConfirmation) { try await client.coaching.depart(review, confirmed: false) }
        await expect(.notAllowed) { _ = try await client.coaching.review(.deleteSpace) }
        XCTAssertEqual(departs(remote), 0)
        try await client.coaching.depart(review, confirmed: true)

        // The client: their own programs, and nothing of the trainer's.
        let snapshot = await client.account.snapshot()
        XCTAssertEqual(snapshot.departure?.answer, .accepted)
        XCTAssertEqual(snapshot.trainingScope?.shown.id, "space-both")
        let left = try await rows(client, mentioning: "Pat plan")
        XCTAssertEqual(left, 0)
        let after = try await client.coaching.refresh()
        XCTAssertTrue(after.trainers.isEmpty)
        XCTAssertEqual(after.clients.map(\.id), ["space-lee"])

        // The trainer: the program and the log stay, the shares end.
        let theirs = try await trainer.coaching.refresh()
        let space = try XCTUnwrap(theirs.clients.first { $0.id == "space-pat" })
        XCTAssertTrue(space.awaitingClient)
        XCTAssertTrue(texts(remote, "space-pat").contains("Last words"))
        let shared = try await trainer.coaching.sharedBodyEntries("space-pat")
        XCTAssertTrue(shared.isEmpty)

        // Only a new code lets the client back in.
        XCTAssertNotEqual(space.inviteCode, oldCode)
        let used = oldCode ?? "0000000000000000"
        await expect(.invalidCode) { _ = try await client.coaching.join(code: used) }
        let joined = try await client.coaching.join(code: try XCTUnwrap(space.inviteCode))
        XCTAssertEqual(joined.id, "space-pat")
        XCTAssertNotEqual(joined.membership, review.space.membership)
    }

    func testDepartureRemovedClientCannotReturnWithTheOldCode() async throws {
        let remote = server()
        let client = try await signIn("both", remote), trainer = try await signIn("pat", remote)
        let made = try await trainer.coaching.newInviteCode(for: "space-pat")
        let old = try XCTUnwrap(made.inviteCode)
        _ = try await trainer.coaching.refresh()
        _ = try await trainer.coaching.removeClient("space-pat", confirmed: true)
        _ = await client.account.sync(online: true)
        await expect(.invalidCode) { _ = try await client.coaching.join(code: old) }
        XCTAssertFalse(spaces("both", remote).contains("space-pat"))
    }

    func testDepartureTrainerDeletesForBothPeople() async throws {
        let remote = server()
        let client = try await signIn("both", remote), trainer = try await signIn("pat", remote)
        try await trainer.coaching.show("space-pat")
        await expect(.notAllowed) { _ = try await trainer.coaching.review(.leave) }
        // Deleting doesn't wait: unsent edits would be deleted with the space.
        try await note(client, "Never sent")
        let review = try await trainer.coaching.review(.deleteSpace)
        try await trainer.coaching.depart(review, confirmed: true)
        let shown = await trainer.scope()
        XCTAssertEqual(shown?.shown.id, "space-pat-own")
        XCTAssertTrue(remote.rows(in: "space-pat").isEmpty)
        XCTAssertFalse(spaces("both", remote).contains("space-pat"))

        // The client's phone finds out at its next sync. Their unsent note
        // has nowhere to go, and goes with the space.
        let synced = await client.account.sync(online: true)
        XCTAssertEqual(synced.trainingScope?.shown.id, "space-both")
        for needle in ["Pat plan", "Never sent"] {
            let left = try await rows(client, mentioning: needle)
            XCTAssertEqual(left, 0, needle)
        }
        XCTAssertFalse(remote.rows(in: "space-both").contains { $0.data.contains("Never sent") })
    }

    func testDepartureLostReplyIsAskedAgainOnce() async throws {
        for action in [CoachingDeparture.leave, .deleteSpace] {
            let remote = server()
            let phone = try await signIn(action == .leave ? "both" : "pat", remote)
            if action == .deleteSpace { try await phone.coaching.show("space-pat") }
            _ = try await phone.coaching.refresh()
            remote.disruptNextDeparture(.reply)
            let review = try await phone.coaching.review(action)
            try await phone.coaching.depart(review, confirmed: true)
            XCTAssertEqual(departs(remote), 2)
            XCTAssertEqual(remote.departedCount, 1, "the repeat did nothing more")
            let snapshot = await phone.account.snapshot()
            XCTAssertEqual(snapshot.departure?.answer, .accepted)
            XCTAssertEqual(snapshot.phase, .ready)
        }
    }

    /// The connection drops around the request. The space stays closed
    /// through a relaunch, until the server answers for that operation.
    func testDepartureWaitsThroughRelaunchForItsAnswer() async throws {
        for how in [SyntheticAccountServer.Disruption.connection, .request] {
            let remote = server()
            let phone = try await signIn("both", remote)
            remote.disruptNextDeparture(how)
            let review = try await phone.coaching.review(.leave)
            await expect(.departureUnconfirmed) { try await phone.coaching.depart(review, confirmed: true) }
            let waiting = await phone.account.snapshot()
            XCTAssertEqual(waiting.phase, .locked(.offline))
            XCTAssertEqual(waiting.departure?.answer, .waiting)
            XCTAssertNil(waiting.trainingScope)
            XCTAssertEqual(spaces("both", remote).contains("space-pat"), how == .request)

            let app = try relaunch(phone, remote)
            let offline = await app.start(online: false)
            XCTAssertEqual(offline.departure, waiting.departure)
            XCTAssertNil(offline.trainingScope)
            remote.setOnline(true)
            let online = await app.sync(online: true)
            XCTAssertEqual(online.departure?.id, waiting.departure?.id)
            XCTAssertEqual(online.departure?.answer, .accepted)
            XCTAssertEqual(online.trainingScope?.shown.id, "space-both")
            XCTAssertFalse(spaces("both", remote).contains("space-pat"))
            XCTAssertEqual(remote.departedCount, 1)
        }
    }

    /// A leave still waits for its answer when the account is deleted on
    /// another device. The phone says so, and can be cleared.
    func testDepartureStillWaitingWhenTheAccountIsDeletedElsewhere() async throws {
        for how in [SyntheticAccountServer.Disruption.connection, .request] {
            let remote = server()
            let phone = try await signIn("both", remote)
            let before = await phone.scope()
            remote.disruptNextDeparture(how)
            let review = try await phone.coaching.review(.leave)
            await expect(.departureUnconfirmed) { try await phone.coaching.depart(review, confirmed: true) }
            // The account can't be deleted from here until the leave is answered.
            do {
                _ = try await phone.account.deleteAccount(from: XCTUnwrap(before), online: true)
                XCTFail("the account is closed")
            } catch { XCTAssertEqual(error as? AccountError, .scopeChanged) }
            XCTAssertFalse(remote.events.contains("deleteAccount"))

            remote.deleteAccount("both@example.invalid")
            remote.setOnline(true)
            let gone = await phone.account.sync(online: true)
            XCTAssertEqual(gone.phase, .locked(.deleted))
            XCTAssertNil(gone.trainingScope)
            let cleared = try await phone.account.removeAccountData(online: true)
            XCTAssertEqual(cleared.phase, .signedOut)
            XCTAssertNil(cleared.departure)
            let left = try await phone.store.withWriter { db in
                try db.integer("SELECT (SELECT count(*) FROM lifecycle_pending) + (SELECT count(*) FROM records WHERE owner <> 'anonymous')")
            }
            XCTAssertEqual(left, 0)
        }
    }

    /// While this phone waits, the person joins the trainer again from another
    /// device. The old operation must not end the new stay.
    func testDepartureReplayNeverEndsALaterStay() async throws {
        let remote = server()
        let phone = try await signIn("both", remote), other = try await signIn("both", remote)
        let trainer = try await signIn("pat", remote)
        remote.disruptNextDeparture(.connection)
        let review = try await phone.coaching.review(.leave)
        await expect(.departureUnconfirmed) { try await phone.coaching.depart(review, confirmed: true) }
        remote.setOnline(true)
        let list = try await trainer.coaching.refresh()
        let code = try XCTUnwrap(list.clients.first { $0.id == "space-pat" }?.inviteCode)
        _ = await other.account.sync(online: true)
        let joined = try await other.coaching.join(code: code)

        let answered = await phone.account.sync(online: true)
        XCTAssertEqual(answered.departure?.answer, .accepted, "the first answer, for the first stay")
        XCTAssertTrue(spaces("both", remote).contains("space-pat"), "the new stay goes on")
        let state = try await phone.coaching.refresh()
        XCTAssertEqual(state.trainers.first?.membership, joined.membership)
        // It was away, so its copy came down again and nothing old was kept.
        XCTAssertEqual(state.shown?.id, "space-pat")
    }

    /// The person reviewed one stay, then left and joined again elsewhere.
    func testDepartureRefusesAStayThatWasReplacedAfterTheReview() async throws {
        let remote = server()
        let phone = try await signIn("both", remote), other = try await signIn("both", remote)
        let trainer = try await signIn("pat", remote)
        let review = try await phone.coaching.review(.leave)
        let elsewhere = try await other.coaching.review(.leave)
        try await other.coaching.depart(elsewhere, confirmed: true)
        let list = try await trainer.coaching.refresh()
        let code = try XCTUnwrap(list.clients.first { $0.id == "space-pat" }?.inviteCode)
        _ = try await other.coaching.join(code: code)
        let sent = departs(remote)
        await expect(.departureRefused) { try await phone.coaching.depart(review, confirmed: true) }
        XCTAssertEqual(departs(remote), sent, "nothing was sent")
        XCTAssertTrue(spaces("both", remote).contains("space-pat"))
        let open = await phone.account.snapshot()
        XCTAssertEqual(open.trainingScope?.shown.id, "space-pat")
        let again = try await phone.coaching.review(.leave)
        try await phone.coaching.depart(again, confirmed: true)
        XCTAssertFalse(spaces("both", remote).contains("space-pat"))
    }

    func testDepartureRefusalKeepsTheSpaceOpen() async throws {
        let remote = server()
        let phone = try await signIn("both", remote)
        remote.disruptNextDeparture(.refusal)
        let review = try await phone.coaching.review(.leave)
        await expect(.departureRefused) { try await phone.coaching.depart(review, confirmed: true) }
        let snapshot = await phone.account.snapshot()
        XCTAssertEqual(snapshot.departure?.answer, .refused)
        XCTAssertEqual(snapshot.trainingScope?.shown.id, "space-pat")
        let kept = try await rows(phone, mentioning: "Pat plan")
        XCTAssertGreaterThan(kept, 0)
        // Nothing waits any more: an edit and another attempt both work.
        try await note(phone, "Still here")
        let again = try await phone.coaching.review(.leave)
        try await phone.coaching.depart(again, confirmed: true)
        XCTAssertTrue(texts(remote, "space-pat").contains("Still here"))
    }

    /// Two phones of one person confirm at the same time. Both are told yes.
    func testDepartureFromTwoPhonesAtOnce() async throws {
        let remote = server()
        let first = try await signIn("both", remote), second = try await signIn("both", remote)
        let one = try await first.coaching.review(.leave), two = try await second.coaching.review(.leave)
        let hold = remote.holdNextDeparture()
        let coaching = first.coaching
        let held = Task { try await coaching.depart(one, confirmed: true) }
        await hold.arrived.wait()
        // The space is gone from the second phone's fresh list, so it sends nothing.
        await expect(.denied) { try await second.coaching.depart(two, confirmed: true) }
        hold.release.open()
        try await held.value
        for phone in [first, second] {
            let shown = await phone.scope()
            XCTAssertEqual(shown?.shown.id, "space-both")
        }
        XCTAssertEqual(remote.departedCount, 1)
    }

    func testDepartureOfflineSavesNothing() async throws {
        let remote = server()
        let phone = try await signIn("both", remote)
        let review = try await phone.coaching.review(.leave)
        remote.setOnline(false)
        await expect(.offline) { try await phone.coaching.depart(review, confirmed: true) }
        let grant = try await phone.authority.grant()
        let stay = try XCTUnwrap(review.space.membership)
        let account = phone.account
        let opened = await phone.scope()
        let scope = try XCTUnwrap(opened)
        do {
            _ = try await account.depart(.leave, membership: stay, from: scope, online: false)
            XCTFail("offline")
        } catch { XCTAssertEqual(error as? AccountError, .offline) }
        XCTAssertTrue(grant.isValid, "training stays open")
        let waiting = try await phone.store.waitingDeparture()
        XCTAssertNil(waiting)
        // The next launch is an ordinary offline one.
        try await note(phone, "Offline set")
        let app = try relaunch(phone, remote)
        let locked = await app.start(online: false)
        XCTAssertNil(locked.departure)
        remote.setOnline(true)
        let synced = await app.sync(online: true)
        XCTAssertEqual(synced.trainingScope?.shown.id, "space-pat")
        XCTAssertTrue(texts(remote, "space-pat").contains("Offline set"))
    }

    /// Leaving waits for edits that can still go up, as on web.
    func testDepartureWaitsForUnsentEditsAndNoneCanBeAddedAfterIt() async throws {
        let remote = server()
        let phone = try await signIn("both", remote)
        try await note(phone, "Unsent")
        let review = try await phone.coaching.review(.leave)
        remote.expireRecords(true)
        await expect(.unsentChanges(1)) { try await phone.coaching.depart(review, confirmed: true) }
        XCTAssertEqual(departs(remote), 0)
        remote.expireRecords(false)

        // Once the request is out, a late set can't slip in and be lost.
        let opened = await phone.scope()
        let scope = try XCTUnwrap(opened)
        let hold = remote.holdNextDeparture()
        let coaching = phone.coaching
        let again = try await coaching.review(.leave)
        let leaving = Task { try await coaching.depart(again, confirmed: true) }
        await hold.arrived.wait()
        do {
            try await phone.account.perform(in: scope) { tx in
                try tx.write(.exerciseNotes, CoachingFixtures.note(exercise: "program-pat-row", program: "program-pat", week: 2,
                                                                   "Too late", at: CoachingFixtures.now))
            }
            XCTFail("the space is closed")
        } catch {}
        hold.release.open()
        try await leaving.value
        XCTAssertTrue(texts(remote, "space-pat").contains("Unsent"))
    }

    /// An edit the server refused can never go up. It must not hold the
    /// client with a trainer, and the confirmation says it will be lost.
    func testDepartureIsNotBlockedByRefusedEdits() async throws {
        let remote = server()
        let phone = try await signIn("both", remote)
        try await note(phone, "Refused")
        _ = await phone.account.sync(online: true)
        try await phone.store.withWriter { db in
            try db.execute("UPDATE records SET refused = 'invalid' WHERE kind = 'exerciseNotes'")
        }
        let review = try await phone.coaching.review(.leave)
        XCTAssertEqual(review.refused, 1)
        try await phone.coaching.depart(review, confirmed: true)
        XCTAssertFalse(spaces("both", remote).contains("space-pat"))
    }

    /// The session ends while the answer is outstanding. One sign-in to the
    /// same account gets the answer and opens what is left.
    func testDepartureIsAnsweredByANewSignIn() async throws {
        for accepted in [true, false] {
            let remote = server()
            let phone = try await signIn("both", remote)
            remote.disruptNextDeparture(.request)
            let review = try await phone.coaching.review(.leave)
            await expect(.departureUnconfirmed) { try await phone.coaching.depart(review, confirmed: true) }
            remote.setOnline(true)
            remote.revokeSessions()
            let ended = await phone.account.sync(online: true)
            XCTAssertEqual(ended.phase, .locked(.signInAgain))
            XCTAssertEqual(ended.departure?.answer, .waiting)
            if !accepted { remote.disruptNextDeparture(.refusal) }
            let sent = try await phone.account.sendCode(to: "both@example.invalid", captcha: nil)
            let attempt = try XCTUnwrap(sent.attempt)
            let opened = try await phone.account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
            XCTAssertEqual(opened.phase, .ready)
            XCTAssertEqual(opened.departure?.answer, accepted ? .accepted : .refused)
            let synced = await phone.account.sync(online: true)
            XCTAssertEqual(synced.trainingScope?.shown.id, accepted ? "space-both" : "space-pat")
        }
    }

    func testDepartureIsAnsweredByAPasswordSignIn() async throws {
        for accepted in [true, false] {
            let remote = server()
            let phone = try await signIn("client", remote)
            remote.disruptNextDeparture(.request)
            let review = try await phone.coaching.review(.leave)
            await expect(.departureUnconfirmed) { try await phone.coaching.depart(review, confirmed: true) }
            remote.setOnline(true)
            remote.revokeSessions()
            let ended = await phone.account.sync(online: true)
            XCTAssertEqual(ended.phase, .locked(.signInAgain))
            if !accepted { remote.disruptNextDeparture(.refusal) }
            let opened = try await phone.account.signIn(email: "client@example.invalid",
                                                        password: SyntheticAccountServer.password, captcha: nil)
            XCTAssertEqual(opened.phase, .ready)
            XCTAssertEqual(opened.departure?.answer, accepted ? .accepted : .refused)
        }
    }

    /// Production until its schema is updated: nothing reaches the server.
    func testDepartureIsOnTheWebWithAnOlderServer() async throws {
        var options = SyntheticAccountServer.Options()
        options.departures = false
        let remote = SyntheticAccountServer(options: options, now: { [clock] in clock.withLock { $0 } })
        let client = try await signIn("both", remote), trainer = try await signIn("pat", remote)
        var state = try await client.coaching.refresh()
        XCTAssertEqual(state.departures, .web)
        await expect(.departuresUnavailable) { _ = try await client.coaching.review(.leave) }
        try await trainer.coaching.show("space-pat")
        await expect(.departuresUnavailable) { _ = try await trainer.coaching.review(.deleteSpace) }
        // Even a made-up stay can't be sent.
        let grant = try await trainer.authority.grant()
        do {
            try await trainer.authority.depart(.deleteSpace, membership: UUID(), from: grant)
            XCTFail("no stay to name")
        } catch { XCTAssertEqual(error as? AccountError, .departureChanged) }
        XCTAssertEqual(departs(remote), 0)
        state = try await client.coaching.refresh()
        XCTAssertEqual(state.shown?.members, 2)
        XCTAssertFalse(remote.rows(in: "space-pat").isEmpty)
    }
}
