import Foundation
import os
import SQLite3
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

private let newYork: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: CoachingFixtures.zone)!
    calendar.locale = Locale(identifier: "en_US_POSIX")
    return calendar
}()

private final class Cards: Sendable {
    private let list = OSAllocatedUnfairLock(initialState: [ClientCard]())
    func add(_ card: ClientCard) { list.withLock { $0.append(card) } }
    var all: [ClientCard] { list.withLock { $0 } }
}

/// Rows on this phone (records and staged first-load rows, any owner or
/// space) whose JSON mentions `needle`, read through a second read-only
/// connection. Removed rows are gone from both tables.
private func rows(_ url: URL, mentioning needle: String) throws -> Int {
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        sqlite3_close(db)
        throw StoreError.unusable
    }
    defer { sqlite3_close(db) }
    var statement: OpaquePointer?
    let sql = """
        SELECT (SELECT count(*) FROM records WHERE instr(payload, ?1) > 0)
             + (SELECT count(*) FROM staged WHERE instr(payload, ?1) > 0)
        """
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw StoreError.unusable }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    sqlite3_bind_text(statement, 1, needle, -1, transient)
    guard sqlite3_step(statement) == SQLITE_ROW else { throw StoreError.unusable }
    return Int(sqlite3_column_int64(statement, 0))
}

/// The body must throw exactly `expected`.
private func expect(_ expected: CoachingError, file: StaticString = #filePath, line: UInt = #line,
                    _ body: () async throws -> Void) async {
    do {
        try await body()
        XCTFail("Expected \(expected)", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? CoachingError, expected, "\(error)", file: file, line: line)
    }
}

final class CoachingJourneyTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("coaching-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func coordinator(_ authority: SyntheticCoachingAuthority) -> CoachingCoordinator {
        CoachingCoordinator(authority: authority, calendar: newYork, ids: SyntheticIDs(prefix: "copy"),
                            now: { CoachingFixtures.now })
    }

    private func start(_ scenario: CoachingScenario, _ server: SyntheticCoachingServer)
        async throws -> (SyntheticCoachingAuthority, CoachingCoordinator) {
        let authority = try await scenario.make(in: directory, server: server)
        return (authority, coordinator(authority))
    }

    private func url(_ scenario: CoachingScenario) -> URL { scenario.storeURL(in: directory) }

    // MARK: Overview

    func testTrainerOverviewShowsOnlySharedContent() async throws {
        let server = CoachingFixtures.server()
        let (authority, avery) = try await start(.trainer, server)
        let seen = Cards()
        let cards = try await avery.overview { seen.add($0) }
        XCTAssertEqual(cards.map(\.space.name), ["Casey", "Jordan", "Riley", "Sam"])
        XCTAssertEqual(Set(seen.all.map(\.id)), Set(cards.map(\.id)))
        let sam = try XCTUnwrap(cards.first { $0.id == "space-sam" })
        XCTAssertEqual(sam.summary?.weeks, [0, 0, 2, 1])
        XCTAssertEqual(sam.summary?.flags, [.notes(1)])
        guard case .reading(let reading)? = sam.checkIn else { return XCTFail("Sam shares check-ins") }
        XCTAssertTrue(reading.thisWeek)
        XCTAssertEqual(CheckIns.ratingsLine(reading.values), "sleep 4 · soreness 2 · energy 3")
        let riley = try XCTUnwrap(cards.first { $0.id == "space-riley" })
        XCTAssertEqual(riley.checkIn, .notShared)
        XCTAssertEqual(riley.summary?.flags.count, 2)
        let jordan = try XCTUnwrap(cards.first { $0.id == "space-jordan" })
        XCTAssertTrue(jordan.space.awaitingClient)
        XCTAssertEqual(jordan.space.inviteCode, "jordan00invite01")
        // Riley's own check-in and weigh-in never cross: not on screen, not on disk.
        XCTAssertFalse(String(describing: cards).contains("Private: not shared"))
        let shared = try await avery.sharedBodyEntries("space-riley")
        XCTAssertTrue(shared.isEmpty)
        XCTAssertEqual(try rows(url(.trainer), mentioning: "Private: not shared"), 0)
        XCTAssertEqual(try rows(url(.trainer), mentioning: "Left shoulder"), 0)
        XCTAssertEqual(try rows(url(.trainer), mentioning: "Felt strong"), 0)
        // Nor in an export of this phone, where the store allows one for this space.
        let shown = try await authority.store.shownSpace()
        if let backup = try? await authority.store.exportPhoneBackup(in: shown, at: CoachingFixtures.now) {
            let text = String(decoding: backup, as: UTF8.self)
            for needle in ["Private: not shared", "Felt strong", "Left shoulder", "Overhead press"] {
                XCTAssertFalse(text.contains(needle), needle)
            }
        }
        // Requests are logged by name only.
        XCTAssertFalse(server.requests.contains { $0.contains("Sam") || $0.contains("@") })
    }

    func testClientCannotReadTrainerViews() async throws {
        let server = CoachingFixtures.server()
        let (_, sam) = try await start(.client, server)
        await expect(.notAllowed) { _ = try await sam.overview() }
        await expect(.notAllowed) { _ = try await sam.clientSchedule("space-sam") }
        await expect(.denied) { _ = try await sam.clientSchedule("space-riley") }
        await expect(.denied) { _ = try await sam.sharedBodyEntries("space-riley") }
        let transport = server.transport(for: "client-sam")
        await expect(.denied) { _ = try await transport.spaceRecords(space: "space-riley", kinds: [.programs], since: nil) }
        await expect(.denied) { _ = try await transport.sharedBodyEntries(space: "space-sam") }
        let shared = try await transport.sharedCheckIns(since: "2026-12-06")
        XCTAssertTrue(shared.isEmpty)
    }

    // MARK: Both directions

    func testCheckInAndReplyTravelBothWays() async throws {
        let server = CoachingFixtures.server()
        let (_, sam) = try await start(.client, server)
        let (_, coach) = try await start(.trainerInClient, server)

        // Client to trainer: a check-in.
        let (week, current) = try await sam.thisWeek()
        XCTAssertEqual(week, "2026-12-13")
        XCTAssertEqual(current?["text"], "Felt strong")
        let saved = try await sam.saveCheckIn(CheckInValues(sleep: 5, soreness: 1, energy: 4, text: "Best week yet"), week: week)
        XCTAssertTrue(saved)
        try await sam.syncNow()
        XCTAssertEqual(server.accountRows("client-sam", .checkIns).last?["text"], "Best week yet")

        // Trainer to client: a reply to the note.
        let thread = try await coach.noteThread(exercise: "e-sam-press", week: 5)
        XCTAssertEqual(thread.noteText, "Left shoulder felt tight on the last set")
        XCTAssertTrue(thread.waiting)
        let replied = try await coach.saveReply("Drop the weight 5% next time", exercise: "e-sam-press", week: 5)
        XCTAssertTrue(replied)
        try await coach.syncNow()
        XCTAssertEqual(server.rows("space-sam", .noteReplies).map { $0["text"] }, ["Drop the weight 5% next time"])

        try await sam.syncNow()
        let answered = try await sam.noteThread(exercise: "e-sam-press", week: 5)
        XCTAssertEqual(answered.replyText, "Drop the weight 5% next time")
        XCTAssertFalse(answered.waiting)

        // Neither can write the other's records.
        await expect(.notAllowed) { _ = try await sam.saveReply("Me", exercise: "e-sam-press", week: 5) }
        await expect(.notAllowed) { _ = try await coach.saveCheckIn(CheckInValues(sleep: 3), week: week) }
        await expect(.notAllowed) { _ = try await sam.saveCheckIn(CheckInValues(sleep: 3), week: "2026-12-06") }
    }

    func testServerRefusesRoleViolationsEvenIfAClientTries() async throws {
        let server = CoachingFixtures.server()
        let transport = server.transport(for: "client-sam")
        let reply = NoteReplies.write("Sneaky", exercise: server.rows("space-sam", .exercises)[0], week: 1,
                                      existing: nil, at: CoachingFixtures.now)!
        let verdicts = try await transport.push(space: "space-sam", rows: [AssignmentRow(.noteReplies, reply)])
        XCTAssertEqual(verdicts, [.refused(.noteReplies)])
        XCTAssertTrue(server.rows("space-sam", .noteReplies).isEmpty)
        let coach = server.transport(for: "trainer-avery")
        let note = CoachingFixtures.note(exercise: "e-sam-press", program: "p-sam", week: 1, "Fake", at: 1)
        let trainerVerdicts = try await coach.push(space: "space-sam", rows: [AssignmentRow(.exerciseNotes, note)])
        XCTAssertEqual(trainerVerdicts, [.refused(.exerciseNotes)])
        XCTAssertEqual(server.rows("space-sam", .exerciseNotes).count, 1)
    }

    // MARK: Consent

    func testRevokedSharingDisappearsFromTheTrainersNextRead() async throws {
        let server = CoachingFixtures.server()
        let (_, sam) = try await start(.client, server)
        let (_, avery) = try await start(.trainer, server)
        let before = try await avery.sharedBodyEntries("space-sam")
        XCTAssertEqual(before.map { $0["weight"].number }, [82, 81.5])

        var state = try await sam.refresh()
        XCTAssertEqual(state.bodyShared, true)
        XCTAssertEqual(state.checkInsShared, true)
        state = try await sam.setBodyShare(false)
        XCTAssertEqual(state.bodyShared, false)
        state = try await sam.setCheckInShare(false)
        XCTAssertEqual(state.checkInsShared, false)

        let after = try await avery.sharedBodyEntries("space-sam")
        XCTAssertTrue(after.isEmpty)
        let cards = try await avery.overview()
        XCTAssertEqual(cards.first { $0.id == "space-sam" }?.checkIn, .notShared)
        XCTAssertFalse(String(describing: cards).contains("Felt strong"))
        XCTAssertEqual(try rows(url(.trainer), mentioning: "Felt strong"), 0)
        XCTAssertEqual(try rows(url(.trainer), mentioning: "body-2026-12-10"), 0)

        // The trainer cannot share on the client's behalf.
        let (_, coach) = try await start(.trainerInClient, server)
        await expect(.notAllowed) { _ = try await coach.setBodyShare(true) }
    }

    // MARK: Membership changes

    func testRemovedClientLosesAccessAndTheTrainersRowsLeaveTheirPhone() async throws {
        let server = CoachingFixtures.server()
        let (_, sam) = try await start(.client, server)
        let (_, avery) = try await start(.trainer, server)
        XCTAssertGreaterThan(try rows(url(.client), mentioning: "Overhead press"), 0)

        await expect(.needsConfirmation) { _ = try await avery.removeClient("space-sam", confirmed: false) }
        let removed = try await avery.removeClient("space-sam", confirmed: true)
        XCTAssertEqual(removed.members, 1)
        XCTAssertNotNil(removed.inviteCode)
        XCTAssertNil(server.client(of: "space-sam"))

        let state = try await sam.refresh()
        XCTAssertTrue(state.lostShown)
        // The next sync finds the membership gone and clears the space.
        do { try await sam.syncNow() } catch {}
        XCTAssertEqual(try rows(url(.client), mentioning: "Overhead press"), 0)
        XCTAssertEqual(try rows(url(.client), mentioning: "Left shoulder"), 0)
        // The trainer keeps the program and the client's logs.
        XCTAssertFalse(server.rows("space-sam", .programs).isEmpty)
        XCTAssertEqual(server.rows("space-sam", .workouts).count, 3)
        // And a removed client's shares end with the membership.
        let shared = try await avery.sharedBodyEntries("space-sam")
        XCTAssertTrue(shared.isEmpty)
    }

    func testLeavingNeedsConfirmationSyncedEditsAndAFreshReview() async throws {
        let server = CoachingFixtures.server()
        let (_, sam) = try await start(.client, server)
        let review = try await sam.review(.leave)
        XCTAssertEqual(review.message, CoachingCopy.leave(review.space))
        XCTAssertEqual(review.refused, 0)
        await expect(.needsConfirmation) { try await sam.depart(review, confirmed: false) }

        // With no connection nothing is left, and the check-in still waits.
        _ = try await sam.saveCheckIn(CheckInValues(energy: 2), week: "2026-12-13")
        server.setOnline(false)
        await expect(.offline) { try await sam.depart(review, confirmed: true) }
        server.setOnline(true)
        XCTAssertEqual(server.client(of: "space-sam"), "client-sam")

        // A review from before invalidation cannot act after it.
        await sam.invalidate()
        await expect(.stale) { try await sam.depart(review, confirmed: true) }

        try await sam.syncNow()
        let fresh = try await sam.review(.leave)
        try await sam.depart(fresh, confirmed: true)
        XCTAssertNil(server.client(of: "space-sam"))
        XCTAssertEqual(try rows(url(.client), mentioning: "Sam strength"), 0)
        XCTAssertEqual(try rows(url(.client), mentioning: "Overhead press"), 0)
        // Their check-ins stay theirs, on the server and on this phone.
        XCTAssertFalse(server.accountRows("client-sam", .checkIns).isEmpty)
        XCTAssertEqual(server.rows("space-sam", .workouts).count, 3)
        let after = try await sam.refresh()
        XCTAssertNil(after.shown)
        XCTAssertTrue(after.trainers.isEmpty)
    }

    func testTrainerDeletesTheShownClientSpaceForBoth() async throws {
        let server = CoachingFixtures.server()
        let (_, sam) = try await start(.client, server)
        let (_, coach) = try await start(.trainerInClient, server)
        await expect(.notAllowed) { _ = try await coach.review(.leave) }
        let review = try await coach.review(.deleteSpace)
        XCTAssertEqual(review.message, CoachingCopy.delete(review.space))
        try await coach.depart(review, confirmed: true)
        XCTAssertFalse(server.exists("space-sam"))
        XCTAssertEqual(try rows(url(.trainerInClient), mentioning: "Sam strength"), 0)

        let state = try await sam.refresh()
        XCTAssertTrue(state.lostShown)
        do { try await sam.syncNow() } catch {}
        XCTAssertEqual(try rows(url(.client), mentioning: "Sam strength"), 0)
    }

    func testInvitationsJoinOnceAndRenewing() async throws {
        let server = CoachingFixtures.server()
        server.addSpace("jordan-home", name: "Jordan", trainer: "client-jordan", personal: true)
        let jordan = try await CoachingScenario.client.make(in: directory, server: server, account: "client-jordan",
                                                            space: "jordan-home")
        let joiner = coordinator(jordan)
        let (_, avery) = try await start(.trainer, server)

        await expect(.notAllowed) { _ = try await joiner.addClient(named: "Someone") }
        await expect(.invalidName) { _ = try await avery.addClient(named: "   ") }
        let added = try await avery.addClient(named: " Taylor ")
        XCTAssertEqual(added.name, "Taylor")
        XCTAssertTrue(added.awaitingClient)

        // Renewing makes the old code stop working.
        let renewed = try await avery.newInviteCode(for: "space-jordan")
        XCTAssertNotEqual(renewed.inviteCode, "jordan00invite01")
        await expect(.invalidCode) { _ = try await joiner.join(code: "jord-an00-invi-te01") }
        await expect(.invalidCode) { _ = try await joiner.join(code: "short") }

        let fresh = try XCTUnwrap(renewed.inviteCode)
        let code = InviteCode.grouped(fresh)
        let joined = try await joiner.join(code: code.uppercased())
        XCTAssertEqual(joined.role, .client)
        XCTAssertEqual(joined.trainerEmail, "avery@trainer.test")
        XCTAssertEqual(server.client(of: "space-jordan"), "client-jordan")

        // Works once.
        let riley = server.transport(for: "client-riley")
        await expect(.usedCode) { _ = try await riley.joinSpace(code: fresh) }
        // Expired.
        server.addSpace("space-old", name: "Old", trainer: "trainer-avery", code: "expired000code01",
                        expiresAt: CoachingFixtures.now - 1)
        await expect(.expiredCode) { _ = try await riley.joinSpace(code: "expired000code01") }

        // The new client then opens the trainer's space through the one lifecycle.
        try await joiner.show("space-jordan")
        let state = try await joiner.refresh()
        XCTAssertEqual(state.shown?.id, "space-jordan")
        XCTAssertEqual(state.shown?.role, .client)
    }

    // MARK: Role reversal

    func testOneAccountIsAClientInOneSpaceAndATrainerInAnother() async throws {
        let server = CoachingFixtures.server()
        let (_, casey) = try await start(.dualRole, server)
        var state = try await casey.refresh()
        XCTAssertEqual(state.shown?.role, .client)
        XCTAssertEqual(state.trainers.map(\.id), ["space-casey"])
        XCTAssertEqual(state.clients.map(\.id), ["space-morgan"])

        // As Avery's client: check in, no replies, no assigning Avery's program.
        _ = try await casey.saveCheckIn(CheckInValues(sleep: 3), week: "2026-12-13")
        await expect(.notAllowed) { _ = try await casey.saveReply("x", exercise: "e", week: 1) }
        await expect(.notAllowed) {
            _ = try await casey.assign("p-casey", to: ["space-morgan"], name: "Copy", keepWeights: true, mode: .inactive)
        }
        let programs = try await casey.assignablePrograms()
        XCTAssertTrue(programs.isEmpty)
        // As a trainer, Casey's overview lists Morgan only, never Casey's own trainer.
        let cards = try await casey.overview()
        XCTAssertEqual(cards.map(\.id), ["space-morgan"])

        // Avery sees Casey as a client but never Casey's own programs.
        let avery = server.transport(for: "trainer-avery")
        await expect(.denied) { _ = try await avery.spaceRecords(space: "casey-home", kinds: [.programs], since: nil) }
        await expect(.denied) { _ = try await avery.spaceRecords(space: "space-morgan", kinds: [.programs], since: nil) }

        try await casey.syncNow()
        try await casey.show("casey-home")
        state = try await casey.refresh()
        XCTAssertEqual(state.shown?.personal, true)
        let clients = try await casey.assignableClients()
        XCTAssertEqual(clients.map(\.id), ["space-morgan"])
        // Avery's program left Casey's phone with the switch.
        XCTAssertEqual(try rows(url(.dualRole), mentioning: "Casey conditioning"), 0)
    }

    // MARK: Assigning

    func testAssignModesWriteTheClientsSpaceAndNothingHere() async throws {
        let server = CoachingFixtures.server()
        let (_, avery) = try await start(.trainer, server)
        let programs = try await avery.assignablePrograms()
        XCTAssertEqual(programs.map { $0.name }, ["Strength block"])
        await expect(.notAllowed) {
            _ = try await avery.assign("p-avery", to: ["space-unknown"], name: "x", keepWeights: true, mode: .next)
        }
        let result = try await avery.assign("p-avery", to: ["space-sam", "space-jordan", "space-riley"],
                                            name: "Strength block", keepWeights: false, mode: .next)
        XCTAssertEqual(result.ok, ["space-sam", "space-jordan", "space-riley"])
        XCTAssertEqual(result.promoted, ["space-jordan"])
        XCTAssertTrue(result.failed.isEmpty)

        let samStates = server.rows("space-sam", .programStates)
        let copy = try XCTUnwrap(server.rows("space-sam", .programs).first { $0["name"] == "Strength block" })
        XCTAssertEqual(samStates.last?["status"], "next")
        XCTAssertEqual(samStates.last?["after"], "p-sam")
        XCTAssertEqual(server.rows("space-sam", .exercises).filter { $0["programId"] == copy["id"] }
            .map { $0.has("startWeight") }, [false, false])
        XCTAssertEqual(server.rows("space-sam", .setPlans).filter { $0["programId"] == copy["id"] }.count, 24)
        XCTAssertEqual(server.rows("space-jordan", .programStates).last?["status"], "active")

        // Nothing changed on the trainer's phone.
        XCTAssertEqual(try rows(url(.trainer), mentioning: "copy-"), 0)
        let after = try await avery.assignablePrograms()
        XCTAssertEqual(after.count, 1)

        let activate = try await avery.assign("p-avery", to: ["space-riley"], name: "Block two", keepWeights: true,
                                              mode: .activate)
        XCTAssertEqual(activate.ok, ["space-riley"])
        let riley = server.rows("space-riley", .programStates)
        XCTAssertTrue(riley.contains { $0["programId"] == "p-riley" && $0["status"] == "inactive" })
    }

    func testPartialAssignmentRetryLeavesTheSuccessfulClientUntouched() async throws {
        let server = CoachingFixtures.server()
        let (_, trainer) = try await start(.trainer, server)
        let sam = "space-sam", riley = "space-riley"
        for mode in AssignMode.allCases {
            let originalSam = server.rows(sam, .programs)
            let originalRiley = server.rows(riley, .programs)
            let originalStates = server.rows(riley, .programStates)
            server.failNextPush(in: riley)
            let first = try await trainer.assign("p-avery", to: [sam, riley], name: "Block",
                                                 keepWeights: false, mode: mode)
            XCTAssertEqual(first.ok, [sam])
            XCTAssertEqual(first.retryClients, [riley])
            XCTAssertEqual(first.failed.map(\.error), [.unavailable])
            let programs = server.rows(sam, .programs)
            let states = server.rows(sam, .programStates)
            XCTAssertEqual(programs.count, originalSam.count + 1)
            XCTAssertEqual(server.rows(riley, .programs), originalRiley)
            XCTAssertEqual(server.rows(riley, .programStates), originalStates)

            let retry = try await trainer.assign("p-avery", to: first.retryClients, name: "Block",
                                                 keepWeights: false, mode: mode)
            XCTAssertEqual(retry.ok, [riley])
            XCTAssertTrue(retry.failed.isEmpty)
            XCTAssertTrue(retry.retryClients.isEmpty)
            XCTAssertEqual(server.rows(sam, .programs), programs)
            XCTAssertEqual(server.rows(sam, .programStates), states)
            XCTAssertEqual(server.rows(riley, .programs).count, originalRiley.count + 1)
        }
    }

    /// The server kept the copy but the answer never arrived.
    func testARetryAfterALostReplySendsNoSecondCopy() async throws {
        let server = CoachingFixtures.server()
        let (_, trainer) = try await start(.trainer, server)
        let riley = "space-riley"
        for mode in AssignMode.allCases {
            let before = server.rows(riley, .programs).count
            server.loseNextPushReply(in: riley)
            let first = try await trainer.assign("p-avery", to: [riley], name: "Lost", keepWeights: true, mode: mode)
            XCTAssertEqual(first.failed.map(\.error), [.offline])
            let landed = server.rows(riley, .programs)
            let states = server.rows(riley, .programStates)
            XCTAssertEqual(landed.count, before + 1)
            let retry = try await trainer.assign("p-avery", to: [riley], name: "Lost", keepWeights: true, mode: mode)
            XCTAssertEqual(retry.ok, [riley])
            XCTAssertEqual(server.rows(riley, .programs), landed)
            XCTAssertEqual(server.rows(riley, .programStates), states)
            // Confirmed now, so sending it once more on purpose is a new copy.
            let another = try await trainer.assign("p-avery", to: [riley], name: "Lost", keepWeights: true, mode: mode)
            XCTAssertEqual(another.ok, [riley])
            XCTAssertEqual(server.rows(riley, .programs).count, before + 2)
        }
    }

    func testAChangedModeAfterALostReplyMovesTheCopyThatLanded() async throws {
        let server = CoachingFixtures.server()
        let (_, trainer) = try await start(.trainer, server)
        let riley = "space-riley"
        server.loseNextPushReply(in: riley)
        _ = try await trainer.assign("p-avery", to: [riley], name: "Moved", keepWeights: true, mode: .next)
        let landed = server.rows(riley, .programs)
        let copy = try XCTUnwrap(landed.first { $0["name"] == "Moved" })
        let retry = try await trainer.assign("p-avery", to: [riley], name: "Moved", keepWeights: true, mode: .activate)
        XCTAssertEqual(retry.ok, [riley])
        XCTAssertEqual(server.rows(riley, .programs), landed)
        XCTAssertEqual(server.rows(riley, .programStates).first { $0["programId"] == copy["id"] }?["status"], "active")
    }

    /// One copy lands, then the grant changes while the other client's
    /// programs are still being read.
    func testAGrantChangeReportsTheCopiesThatLanded() async throws {
        let server = CoachingFixtures.server()
        let (_, trainer) = try await start(.trainer, server)
        let clients = ["space-sam", "space-riley"]
        let before = clients.map { server.rows($0, .programs).count }
        let hold = server.hold("spaceRecords")
        let (done, landed) = AsyncStream<String>.makeStream()
        let running = Task {
            try await trainer.assign("p-avery", to: clients, name: "Block", keepWeights: true, mode: .next,
                                     onDone: { client, _ in landed.yield(client) })
        }
        await hold.arrived.wait()
        var iterator = done.makeAsyncIterator()
        let next = await iterator.next()
        let arrived = try XCTUnwrap(next)
        await trainer.invalidate()
        hold.release.open()
        let first = try await running.value
        XCTAssertEqual(first.ok, [arrived])
        XCTAssertEqual(first.failed.map(\.error), [.stale])
        let retry = try await trainer.assign("p-avery", to: first.retryClients, name: "Block", keepWeights: true, mode: .next)
        XCTAssertEqual(retry.ok, first.retryClients)
        XCTAssertEqual(clients.map { server.rows($0, .programs).count }, before.map { $0 + 1 })
    }

    // MARK: Staleness and delayed replies

    func testADelayedOverviewIsDroppedAfterInvalidation() async throws {
        let server = CoachingFixtures.server()
        let (_, avery) = try await start(.trainer, server)
        let hold = server.hold("sharedCheckIns")
        let seen = Cards()
        let running = Task { try await avery.overview { seen.add($0) } }
        await hold.arrived.wait()
        await avery.invalidate() // a switch, leave or account change
        hold.release.open()
        do {
            _ = try await running.value
            XCTFail("A stale overview must not return")
        } catch { XCTAssertEqual(error as? CoachingError, .stale) }
        XCTAssertTrue(seen.all.isEmpty)
    }

    func testAnAssignmentStopsSendingWhenTheSessionEnds() async throws {
        let server = CoachingFixtures.server()
        let (authority, avery) = try await start(.trainer, server)
        let hold = server.hold("spaceRecords")
        let before = server.rows("space-sam", .programs).count
        let running = Task {
            try await avery.assign("p-avery", to: ["space-sam"], name: "Late", keepWeights: true, mode: .activate)
        }
        await hold.arrived.wait()
        await authority.endSession()
        hold.release.open()
        do {
            _ = try await running.value
            XCTFail("A stale assignment must not report")
        } catch { XCTAssertEqual(error as? CoachingError, .stale) }
        XCTAssertEqual(server.rows("space-sam", .programs).count, before)
        XCTAssertFalse(server.requests.contains("push"))
    }

    func testAShareReplyForAnEndedSessionIsDropped() async throws {
        let server = CoachingFixtures.server()
        let (authority, sam) = try await start(.client, server)
        let hold = server.hold("setBodyShare")
        let running = Task { try await sam.setBodyShare(false) }
        await hold.arrived.wait()
        await authority.endSession()
        hold.release.open()
        do {
            _ = try await running.value
            XCTFail("A stale share must not update the screen")
        } catch { XCTAssertEqual(error as? CoachingError, .stale) }
        await expect(.locked) { _ = try await sam.refresh() }
    }

    // MARK: Offline

    func testOfflineEditsWaitAndTrainerReadsNeedAConnection() async throws {
        let server = CoachingFixtures.server()
        let (_, sam) = try await start(.client, server)
        server.setOnline(false)
        let saved = try await sam.saveCheckIn(CheckInValues(soreness: 4, text: "Offline note"), week: "2026-12-13")
        XCTAssertTrue(saved)
        do { try await sam.syncNow(); XCTFail("offline") } catch {}
        XCTAssertNotEqual(server.accountRows("client-sam", .checkIns).last?["text"], "Offline note")
        server.setOnline(true)
        try await sam.syncNow()
        XCTAssertEqual(server.accountRows("client-sam", .checkIns).last?["text"], "Offline note")

        let (_, avery) = try await start(.offline, server)
        let cards = try await avery.overview()
        XCTAssertEqual(cards.count, 4)
        XCTAssertTrue(cards.allSatisfy { $0.summary == nil && $0.checkIn == nil })
        let result = try await avery.assign("p-avery", to: ["space-sam"], name: "x", keepWeights: true, mode: .inactive)
        XCTAssertEqual(result.failed, [AssignResult.Failure(space: "space-sam", error: .offline)])
        server.setOnline(true)
    }
}
