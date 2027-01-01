import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// The app-facing seam over S1–S5 with the synthetic provider and record
/// server. Real SQLite, synthetic identities on example.invalid, no network.
final class AccountServiceTests: XCTestCase {
    private struct IDs: IDSource {
        let counter = OSAllocatedUnfairLock(initialState: 0)
        func nextID() -> String { counter.withLock { $0 += 1; return "generated-\($0)" } }
    }

    private let clock = OSAllocatedUnfairLock(initialState: Int64(1_000))
    private let ids = IDs()

    private func folder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func server(_ configure: (inout SyntheticAccountServer.Options) -> Void = { _ in }) -> SyntheticAccountServer {
        var options = SyntheticAccountServer.Options()
        configure(&options)
        return SyntheticAccountServer(options: options, now: { [clock] in clock.withLock { $0 } })
    }

    private func service(_ store: WorkoutStore, _ server: SyntheticAccountServer, folder: URL) -> AccountService {
        AccountService(store: store, environment: .synthetic(server, folder: folder), stamp: { [clock, ids] in
            TrainingWrite(at: clock.withLock { $0 }, ids: ids)
        })
    }

    private func fails(_ expected: AccountError, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("unexpected success", line: line) }
        catch { XCTAssertEqual(error as? AccountError, expected, "\(error)", line: line) }
    }

    private func resumes(_ server: SyntheticAccountServer) -> Int {
        server.events.filter { $0 == "resume" }.count
    }

    /// Sign in by email and finish onboarding into the seeded space.
    private func signIn(_ account: AccountService, _ email: String) async throws -> AccountSnapshot {
        let sent = try await account.sendCode(to: email, captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        let ready = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
        XCTAssertEqual(ready.phase, .ready)
        XCTAssertEqual(ready.context?.space, nil, "a first login has only the account namespace")
        return await account.sync(online: true)
    }

    private func has(_ account: AccountService, _ scope: ScopeToken, program: String) async throws -> Bool {
        try await account.perform(in: scope) { try $0.record(.programs, id: program) != nil }
    }

    func testAccountUnconfiguredBuildStaysLocalOnly() async throws {
        let store = try WorkoutStore(url: folder().appending(path: "w.sqlite"))
        let account = AccountService(store: store, environment: .unconfigured, stamp: { [ids] in
            TrainingWrite(at: 1, ids: ids)
        })
        let start = await account.start(online: true)
        XCTAssertEqual(start.phase, .unavailable)
        XCTAssertNil(start.trainingScope)
        await fails(.notConfigured) { _ = try await account.sendCode(to: "a@example.invalid", captcha: nil) }
        _ = try await store.command(in: .local) { try $0.put(.programs, payload: #"{"id":"mine","name":"Mine","weeks":1,"isTemplate":false,"updatedAt":1}"#) }
        let after = await account.sync(online: true)
        XCTAssertEqual(after.phase, .unavailable)
        let kept = try await store.command(in: .local) { try $0.record(.programs, id: "mine") != nil }
        XCTAssertTrue(kept)
    }

    func testAccountEmailSignInLoadsPersonalSpaceAndScopesReads() async throws {
        let dir = try folder()
        let remote = server()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        let account = service(store, remote, folder: dir)
        let start = await account.start(online: true)
        XCTAssertEqual(start.phase, .signedOut)
        XCTAssertEqual(start.localTraining, .empty)
        await fails(.invalidEmail) { _ = try await account.sendCode(to: "someone@elsewhere.test", captcha: nil) }
        let sent = try await account.sendCode(to: " a@example.invalid ", captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        await fails(.invalidCode) { _ = try await account.verify(attempt.id, code: "111111", captcha: nil) }
        let ready = try await account.verify(attempt.id, code: "000 000", captcha: nil)
        XCTAssertEqual(ready.context?.account, "synthetic-a")
        let loaded = await account.sync(online: true)
        let scope = try XCTUnwrap(loaded.trainingScope)
        XCTAssertEqual(scope.shown.id, "space-a")
        XCTAssertEqual(loaded.context?.role, .personal)
        XCTAssertEqual(loaded.activity, .idle)
        XCTAssertEqual(loaded.pending, 0)
        let present = try await has(account, scope, program: "program-a")
        XCTAssertTrue(present)
        XCTAssertNotNil(loaded.lastSyncedAt)
        // The onboarding pick reissued the token. The first one is dead.
        let first = try XCTUnwrap(ready.context?.scope)
        await fails(.scopeChanged) { _ = try await self.has(account, first, program: "program-a") }
        // No payloads, codes or tokens in the server's event log.
        XCTAssertFalse(remote.events.contains { $0.contains("000000") || $0.contains("access-") })
    }

    /// The backup reminder: a sync counts across a relaunch and goes with the
    /// account. A saved file and "Later" belong to the phone.
    func testAccountSyncTimeSurvivesRelaunchAndGoesOnSignOut() async throws {
        let dir = try folder(), remote = server()
        let url = dir.appending(path: "w.sqlite")
        let store = try WorkoutStore(url: url)
        try await store.noteBackup(at: 5)
        try await store.snoozeBackupReminder(until: 6)
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        let ready = try await signIn(account, "a@example.invalid")

        clock.withLock { $0 = 9_000 }
        let relaunched = service(try WorkoutStore(url: url), remote, folder: dir)
        // Validated, but not synced yet since the launch.
        let start = await relaunched.start(online: true)
        XCTAssertEqual(start.lastSyncedAt, ready.lastSyncedAt)
        let scope = try XCTUnwrap(start.trainingScope)
        let kept = try await relaunched.perform(in: scope) { try $0.trainingSnapshot().backup }
        XCTAssertEqual(kept?.syncedAt, ready.lastSyncedAt)
        XCTAssertEqual(kept?.exportedAt, 5)
        XCTAssertEqual(kept?.signedIn, true)

        _ = try await relaunched.signOut(discardUnsent: false, online: true)
        let out = try WorkoutStore(url: url)
        let shown = try await out.shownSpace()
        let left = try await out.command(in: shown) { try $0.trainingSnapshot().backup }
        XCTAssertEqual(left, BackupFacts(exportedAt: 5, snoozedUntil: 6))
        let row = try await out.withWriter { try $0.integer("SELECT count(*) FROM backup_times WHERE synced_owner IS NOT NULL") }
        XCTAssertEqual(row, 0)
    }

    // MARK: data saved before sign-in (#204)

    /// A current program with one logged set, as local training leaves it.
    private func trainLocally(_ store: WorkoutStore) async throws {
        try await store.command(in: .local) { tx in
            try tx.write(.programs, block("mine"))
            try tx.write(.days, ["id": "mine-day", "programId": "mine", "name": "A", "type": "strength",
                                 "order": 0, "updatedAt": 10])
            try tx.write(.setLogs, ["id": "mine-log", "programId": "mine", "setPlanId": "elsewhere",
                "exerciseId": "mine-row", "week": 1, "done": true, "actualWeight": 20, "date": 10, "updatedAt": 10])
        }
    }

    private func anonymousRows(_ store: WorkoutStore) async throws -> Int64 {
        try await store.withWriter { try $0.integer("SELECT count(*) FROM records WHERE owner = 'anonymous'") }
    }

    private func liveLog(_ account: AccountService, _ scope: ScopeToken) async throws -> Bool {
        try await account.perform(in: scope) { try $0.record(.setLogs, id: "mine-log")?.deletedAt == nil
            && $0.record(.setLogs, id: "mine-log") != nil }
    }

    func testAccountAdoptsLocalProgramsAndLogsOnceBesideTheAccountsOwn() async throws {
        let dir = try folder(), remote = server()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        try await trainLocally(store)
        let account = service(store, remote, folder: dir)
        let start = await account.start(online: true)
        XCTAssertEqual(start.localTraining, .moves)
        let ready = try await signIn(account, "a@example.invalid")
        let scope = try XCTUnwrap(ready.trainingScope)
        XCTAssertEqual(scope.shown.id, "space-a")
        XCTAssertEqual(ready.pending, 0)
        XCTAssertEqual(ready.localTraining, .empty)
        for id in ["mine", "program-a"] {
            let present = try await has(account, scope, program: id)
            XCTAssertTrue(present, id)
        }
        let left = try await anonymousRows(store)
        XCTAssertEqual(left, 0)
        let (peer, seen) = try await openSpace("a@example.invalid", "space-a", remote)
        let programs = try await peer.perform(in: seen) { try $0.programLineup().schedule.entries.map(\.name) }
        XCTAssertEqual(programs.sorted(), ["Program A", "mine"])
        let logged = try await liveLog(peer, seen)
        XCTAssertTrue(logged)
        // Signing out leaves nothing to adopt twice.
        _ = try await account.signOut(discardUnsent: false, online: true)
        let after = try await anonymousRows(store)
        XCTAssertEqual(after, 0)
        let again = try await signIn(account, "a@example.invalid")
        let back = try XCTUnwrap(again.trainingScope)
        let count = try await account.perform(in: back) { try $0.programLineup().schedule.entries.count }
        XCTAssertEqual(count, 2)
    }

    /// A phone that trained signed out, then updated the app. The copy from the
    /// update stays until sign-out, when the account already has the training.
    func testAccountUpgradedPhoneKeepsItsTrainingThroughSignInAndSignOut() async throws {
        let dir = try folder(), remote = server()
        let url = dir.appending(path: "w.sqlite")
        let copy = url.appendingPathExtension("v11.recovery")
        let read: StaticString = """
            SELECT kind || '/' || id || '/' || payload FROM records
            WHERE kind IN ('programs', 'days', 'setLogs') ORDER BY kind, id
            """
        let before = try {
            let old = try Database(url: url)
            for (index, migrate) in Database.migrations.prefix(11).enumerated() {
                try migrate(old, .local)
                try old.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
            }
            for (kind, id, row) in [("programs", "mine", block("mine")), ("days", "mine-day", day("mine-day", "mine")),
                                    ("setLogs", "mine-log", ["id": "mine-log", "programId": "mine", "setPlanId": "elsewhere",
                                        "exerciseId": "mine-row", "week": 1, "done": true, "actualWeight": 20,
                                        "date": 10, "updatedAt": 10])] {
                try old.execute("""
                    INSERT INTO records(owner, record_set, space, kind, id, payload, updated_at)
                    VALUES ('anonymous', 'space', 'local', ?, ?, ?, 10)
                    """, [.text(kind), .text(id), .text(String(decoding: row.jsonData(), as: UTF8.self))])
            }
            return try old.rows(read, []) { $0.text(0) }
        }()
        let store = try WorkoutStore(url: url)
        let upgraded = try await store.withWriter { try $0.rows(read, []) { $0.text(0) } }
        XCTAssertEqual(upgraded, before)

        let account = service(store, remote, folder: dir)
        let start = await account.start(online: true)
        XCTAssertEqual(start.localTraining, .moves)
        let sent = try await account.sendCode(to: "a@example.invalid", captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        await fails(.invalidCode) { _ = try await account.verify(attempt.id, code: "111111", captcha: nil) }
        _ = await account.cancelSignIn()
        let cancelled = try await store.withWriter { try $0.rows(read, []) { $0.text(0) } }
        XCTAssertEqual(cancelled, before)
        let ready = try await signIn(account, "a@example.invalid")
        XCTAssertEqual(ready.pending, 0)
        XCTAssertEqual(try Database(url: copy, readOnly: true).rows(read, []) { $0.text(0) }, before)

        _ = try await account.signOut(discardUnsent: false, online: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        let again = try await signIn(account, "a@example.invalid")
        let logged = try await liveLog(account, XCTUnwrap(again.trainingScope))
        XCTAssertTrue(logged)
    }

    /// A new account gets its own space. A client's programs never reach the trainer.
    func testAccountLocalProgramsOnlyEverEnterThePersonalSpace() async throws {
        for email in ["new@example.invalid", "client@example.invalid"] {
            let dir = try folder(), remote = server()
            let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
            try await trainLocally(store)
            let account = service(store, remote, folder: dir)
            _ = await account.start(online: true)
            let ready = try await signIn(account, email)
            let scope = try XCTUnwrap(ready.trainingScope)
            XCTAssertEqual(ready.context?.role, .personal)
            let logged = try await liveLog(account, scope)
            XCTAssertTrue(logged)
            guard email.hasPrefix("client") else { continue }
            let coached = try await account.request(.switchSpace("space-coach"), from: scope, online: true)
            let client = try XCTUnwrap(coached.trainingScope)
            let leaked = try await has(account, client, program: "mine")
            XCTAssertFalse(leaked)
        }
    }

    func testAccountSettingsOnlyInstallSignsInAndAccountSettingsWin() async throws {
        let remote = server()
        for (unit, expected) in [("kg", "kg"), ("lb", "kg")] {
            let dir = try folder()
            let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
            // The second phone changed its unit later. The account already has one.
            let at: Int64 = unit == "kg" ? 10 : 500
            try await store.command(in: .local) {
                try $0.write(.accountSettings, ["id": "settings", "unit": .string(unit), "updatedAt": .integer(at)])
            }
            let account = service(store, remote, folder: dir)
            let start = await account.start(online: true)
            XCTAssertEqual(start.localTraining, .empty)
            let ready = try await signIn(account, "client@example.invalid")
            let scope = try XCTUnwrap(ready.trainingScope)
            XCTAssertEqual(scope.shown.id, "space-coach", "settings alone don't change where an account opens")
            XCTAssertEqual(ready.pending, 0)
            let kept = try await account.perform(in: scope) { try payload($0, .accountSettings, "settings")["unit"].text }
            XCTAssertEqual(kept, expected)
            let left = try await anonymousRows(store)
            XCTAssertEqual(left, 0)
        }
    }

    func testAccountDeletedLocalProgramNeverPicksTheSpace() async throws {
        for (email, space, moves) in [("client@example.invalid", "space-coach", false),
                                      ("a@example.invalid", "space-a", true)] {
            let dir = try folder(), remote = server()
            let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
            try await store.command(in: .local) { tx in
                try tx.write(.programs, ["id": "gone", "name": "Gone", "weeks": 1, "isTemplate": false,
                                         "updatedAt": 20, "deletedAt": 20])
            }
            let account = service(store, remote, folder: dir)
            let start = await account.start(online: true)
            XCTAssertEqual(start.localTraining, .empty)
            let ready = try await signIn(account, email)
            let scope = try XCTUnwrap(ready.trainingScope)
            XCTAssertEqual(scope.shown.id, space)
            let moved = try await has(account, scope, program: "gone")
            XCTAssertEqual(moved, moves)
            let left = try await anonymousRows(store)
            XCTAssertEqual(left, moves ? 0 : 1)
        }
    }

    func testAccountSignInWaitsForTheActiveWorkoutAndSendsNothing() async throws {
        let dir = try folder(), remote = server()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        try await trainLocally(store)
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        try await store.command(in: .local) { try $0.setActiveSession(Data("{}".utf8)) }
        let review = await account.reviewSignIn()
        XCTAssertEqual(review.localTraining, .activeWorkout)
        await fails(.activeWorkout) { _ = try await account.sendCode(to: "a@example.invalid", captcha: nil) }
        await fails(.activeWorkout) { _ = try await account.beginGoogle() }
        XCTAssertEqual(remote.events, [])
        try await store.command(in: .local) { try $0.setActiveSession(nil) }
        let ready = try await signIn(account, "a@example.invalid")
        XCTAssertNotNil(ready.trainingScope)
    }

    /// Offline between sign-in and the move, then a killed app, then a
    /// connection lost during the first load.
    func testAccountInterruptedAdoptionResumesWithoutLosingRows() async throws {
        let dir = try folder(), remote = server()
        let url = dir.appending(path: "w.sqlite")
        let store = try WorkoutStore(url: url)
        try await trainLocally(store)
        let before = try await anonymousRows(store)
        let first = service(store, remote, folder: dir)
        _ = await first.start(online: true)
        let sent = try await first.sendCode(to: "a@example.invalid", captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        _ = try await first.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
        remote.setOnline(false)
        let stuck = await first.sync(online: true)
        XCTAssertNil(stuck.trainingScope)
        let waiting = try await anonymousRows(store)
        XCTAssertEqual(waiting, before)

        remote.setOnline(true)
        remote.dropConnection(afterSpacePulls: 0)
        let relaunched = service(try WorkoutStore(url: url), remote, folder: dir)
        _ = await relaunched.start(online: true)
        let partial = await relaunched.sync(online: true)
        let open = try XCTUnwrap(partial.trainingScope, "moved programs stay usable during the first load")
        let usable = try await has(relaunched, open, program: "mine")
        XCTAssertTrue(usable)
        XCTAssertGreaterThan(partial.pending, 0)

        remote.setOnline(true)
        let done = await relaunched.sync(online: true)
        let scope = try XCTUnwrap(done.trainingScope)
        XCTAssertEqual(done.pending, 0)
        for id in ["mine", "program-a"] {
            let present = try await has(relaunched, scope, program: id)
            XCTAssertTrue(present, id)
        }
    }

    /// #109, #111: an older backup restored before sign-in regenerates its
    /// plans with a new clock. The goal set later on another phone still wins.
    func testAccountAdoptedBackupKeepsTheNewerGoalFromAnotherPhone() async throws {
        let remote = server()
        let (other, theirs) = try await openSpace("a@example.invalid", "space-a", remote)
        try await other.perform(in: theirs) { tx in
            try tx.write(.programs, block("p"))
            try tx.write(.days, day("d", "p"))
            try tx.write(.exercises, exercise)
            try tx.write(.setPlans, manual)
        }
        await synced(other)

        let dir = try folder()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        var old = try XCTUnwrap(manual.fields)
        old["updatedAt"] = 10
        old["override"] = ["weight": 60, "reps": 5, "propagate": false]
        let bytes = try BackupRules.phoneSnapshot([.programs: [block("p")], .days: [day("d", "p")],
                                                   .exercises: [exercise], .setPlans: [.object(old)]], at: 10).jsonData()
        let review = try await store.previewPhoneRestore(bytes, in: .local, includeAccount: false, now: 100)
        _ = try await store.confirmPhoneRestore(review, stamp())
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        let ready = try await signIn(account, "a@example.invalid")
        XCTAssertEqual(ready.activity, .idle)
        let scope = try XCTUnwrap(ready.trainingScope)
        let mine = try await account.perform(in: scope) { try payload($0, .setPlans, "e:w1:s1")["override"]["weight"].number }
        XCTAssertEqual(mine, 80)
        _ = await other.sync(online: true)
        let kept = try await other.perform(in: theirs) { try payload($0, .setPlans, "e:w1:s1")["override"]["weight"].number }
        XCTAssertEqual(kept, 80)
    }

    // MARK: restored goal review (#109, #111)

    /// One program in two versions. This iPhone's restored backup has 60 on
    /// set 1, logged here. The account has 80 there, with set 2 logged elsewhere.
    private func goalRows(account: Bool, at: Int64 = 40, perSide: Bool = false,
                          competing: Bool = false) throws -> Data {
        var lift = try XCTUnwrap(exercise.fields)
        if perSide {
            lift["perSide"] = ["weight": true]
            lift["updatedAt"] = 40
        }
        var first = try XCTUnwrap(manual.fields)
        first["createdAt"] = 1
        first["updatedAt"] = .integer(account ? at : 10)
        first["override"] = ["weight": account ? 80 : 60, "reps": 5, "propagate": false]
        let second: RecordValue = ["id": "e:w1:s2", "programId": "p", "exerciseId": "e", "week": 1, "setNumber": 2,
                                   "createdAt": 1, "updatedAt": 10, "goalWeight": 20, "goalReps": 12]
        let theirs = account && !competing
        let log: RecordValue = [
            "id": theirs ? "theirs" : "mine", "programId": "p", "exerciseId": "e",
            "setPlanId": theirs ? "e:w1:s2" : "e:w1:s1", "week": 1, "date": 20, "done": true,
            "actualWeight": account ? 22 : 60, "actualReps": 5, "updatedAt": 20,
        ]
        return try BackupRules.phoneSnapshot([
            .programs: [block("p")], .days: [day("d", "p")], .exercises: [.object(lift)],
            .programStates: [["id": "p", "programId": "p", "status": "active", "updatedAt": 1]],
            .setPlans: [.object(first), second], .setLogs: [log],
        ], at: 60).jsonData()
    }

    private struct HeldGoals {
        let store: WorkoutStore, account: AccountService, remote: SyntheticAccountServer
        let dir: URL, url: URL
        let snapshot: AccountSnapshot, scope: ScopeToken, review: GoalConflict
    }

    /// Restore, then sign in to an account whose goals differ in a trained week.
    private func holdGoals(_ incoming: Data) async throws -> HeldGoals {
        let remote = server()
        try remote.seedPersonalSpace("restored@example.invalid", backup: incoming)
        let dir = try folder()
        let url = dir.appending(path: "w.sqlite")
        let store = try WorkoutStore(url: url)
        let preview = try await store.previewPhoneRestore(goalRows(account: false), in: .local, includeAccount: false, now: 100)
        _ = try await store.confirmPhoneRestore(preview, stamp())
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        let held = try await signIn(account, "restored@example.invalid")
        XCTAssertEqual(held.activity, .failed(.goalReview))
        XCTAssertGreaterThan(held.pending, 0)
        return try HeldGoals(store: store, account: account, remote: remote, dir: dir, url: url, snapshot: held,
                             scope: XCTUnwrap(held.trainingScope, "training stays open"),
                             review: XCTUnwrap(held.goalReview))
    }

    private struct GoalState: Equatable { let first: Double?, mine: Double?, theirs: Double? }

    private func goals(_ account: AccountService, _ scope: ScopeToken) async throws -> GoalState {
        try await account.perform(in: scope) { tx in
            let mine = try tx.record(.setLogs, id: "mine") == nil ? nil : payload(tx, .setLogs, "mine")
            let theirs = try tx.record(.setLogs, id: "theirs") == nil ? nil : payload(tx, .setLogs, "theirs")
            return try GoalState(first: payload(tx, .setPlans, "e:w1:s1")["override"]["weight"].number,
                                 mine: mine?["actualWeight"].number, theirs: theirs?["actualWeight"].number)
        }
    }

    private func refusesGoals(_ expected: GoalReviewError, line: UInt = #line,
                              _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("unexpected success", line: line) }
        catch { XCTAssertEqual(error as? GoalReviewError, expected, "\(error)", line: line) }
    }

    func testAccountGoalReviewSurvivesRelaunchThenEitherChoiceFinishesSync() async throws {
        for side in [GoalSide.local, .incoming] {
            let held = try await holdGoals(goalRows(account: true))
            XCTAssertNil(held.review.blocked)
            XCTAssertNil(held.review.keepBothCopies())
            XCTAssertEqual(held.review.groups.map(\.week), [1])
            XCTAssertEqual(held.review.groups[0].goals(for: .local).first?.effective.weight, 60)
            XCTAssertEqual(held.review.groups[0].goals(for: .incoming).first?.effective.weight, 80)
            let old = try XCTUnwrap(held.review.resolution([0: side]))
            // Reading the review again changes nothing, so its choices still count.
            let again = await held.account.sync(online: true)
            XCTAssertEqual(again.goalReview, held.review)

            // Leave without deciding and close the app.
            let untouched = GoalState(first: 60, mine: 60, theirs: nil)
            let account = service(try WorkoutStore(url: held.url), held.remote, folder: held.dir)
            _ = await account.start(online: true)
            let reopened = await account.sync(online: true)
            XCTAssertEqual(reopened.pending, held.snapshot.pending)
            let scope = try XCTUnwrap(reopened.trainingScope)
            var here = try await goals(account, scope)
            XCTAssertEqual(here, untouched)
            await refusesGoals(.changed) { _ = try await account.resolveGoals(old, from: scope, online: true) }
            here = try await goals(account, scope)
            XCTAssertEqual(here, untouched)
            let (peer, seen) = try await openSpace("restored@example.invalid", "space-synthetic-restored", held.remote)
            let theirs = try await goals(peer, seen)
            XCTAssertEqual(theirs, GoalState(first: 80, mine: nil, theirs: 22), "nothing was sent")

            let current = await account.snapshot()
            let decision = try XCTUnwrap(current.goalReview?.resolution([0: side]))
            let done = try await account.resolveGoals(decision, from: scope, online: true)
            XCTAssertNil(done.goalReview)
            XCTAssertEqual(done.activity, .idle)
            XCTAssertEqual(done.pending, 0)
            XCTAssertEqual(done.trainingScope, scope, "training never closed")
            let settled = GoalState(first: side == .local ? 60 : 80, mine: 60, theirs: 22)
            here = try await goals(account, scope)
            XCTAssertEqual(here, settled)
            await synced(peer)
            let there = try await goals(peer, seen)
            XCTAssertEqual(there, settled)
            // A second tap on the same choices finds nothing left to decide.
            let repeated = try await account.resolveGoals(decision, from: scope, online: true)
            XCTAssertEqual(repeated.activity, .idle)
        }
    }

    func testAccountGoalReviewRefusesChoicesAfterEitherSideChanges() async throws {
        let held = try await holdGoals(goalRows(account: true))
        let first = try XCTUnwrap(held.review.resolution([0: .incoming]))
        held.remote.peerRename(space: "space-synthetic-restored", program: "p", name: "Renamed", at: 500)
        await refusesGoals(.changed) { _ = try await held.account.resolveGoals(first, from: held.scope, online: true) }
        let afterPeer = await held.account.snapshot()
        let second = try XCTUnwrap(afterPeer.goalReview)
        XCTAssertNotEqual(second, held.review)

        // Training goes on while the review waits.
        try await held.account.perform(in: held.scope) { tx in
            var log = try XCTUnwrap(payload(tx, .setLogs, "mine").fields)
            log["actualWeight"] = 65
            log["updatedAt"] = 600
            try tx.put(.setLogs, payload: String(decoding: RecordValue.object(log).jsonData(), as: UTF8.self))
        }
        let stale = try XCTUnwrap(second.resolution([0: .incoming]))
        await refusesGoals(.changed) { _ = try await held.account.resolveGoals(stale, from: held.scope, online: true) }
        let waiting = try await goals(held.account, held.scope)
        XCTAssertEqual(waiting, GoalState(first: 60, mine: 65, theirs: nil))
        let latest = await held.account.snapshot()
        let decision = try XCTUnwrap(latest.goalReview?.resolution([0: .incoming]))
        let done = try await held.account.resolveGoals(decision, from: held.scope, online: true)
        XCTAssertEqual(done.pending, 0)
        let result = try await goals(held.account, held.scope)
        XCTAssertEqual(result, GoalState(first: 80, mine: 65, theirs: 22))
        let name = try await held.account.perform(in: held.scope) { try payload($0, .programs, "p")["name"].text }
        XCTAssertEqual(name, "Renamed")
    }

    func testAccountGoalReviewKeepsChoicesOfflineAndAcrossTokenRenewal() async throws {
        let held = try await holdGoals(goalRows(account: true))
        let decision = try XCTUnwrap(held.review.resolution([0: .local]))
        await fails(.offline) { _ = try await held.account.resolveGoals(decision, from: held.scope, online: false) }
        held.remote.setOnline(false)
        await fails(.offline) { _ = try await held.account.resolveGoals(decision, from: held.scope, online: true) }
        let offline = await held.account.snapshot()
        XCTAssertEqual(offline.activity, .offline)
        XCTAssertEqual(offline.goalReview, held.review)
        held.remote.setOnline(true)
        clock.withLock { $0 += 4_000_000 }
        let before = resumes(held.remote)
        let done = try await held.account.resolveGoals(decision, from: held.scope, online: true)
        XCTAssertEqual(resumes(held.remote), before + 1)
        XCTAssertEqual(done.activity, .idle)
        XCTAssertNil(done.goalReview)
        let result = try await goals(held.account, held.scope)
        XCTAssertEqual(result, GoalState(first: 60, mine: 60, theirs: 22))
    }

    /// The choices commit with the first load. Losing the connection right
    /// after that must not report them as unsaved.
    func testAccountGoalReviewStaysSettledWhenTheNextPullFails() async throws {
        let held = try await holdGoals(goalRows(account: true))
        let decision = try XCTUnwrap(held.review.resolution([0: .incoming]))
        held.remote.dropConnection(afterSpacePulls: 1)
        let settled = try await held.account.resolveGoals(decision, from: held.scope, online: true)
        XCTAssertEqual(settled.activity, .offline)
        XCTAssertNil(settled.goalReview)
        let result = try await goals(held.account, held.scope)
        XCTAssertEqual(result, GoalState(first: 80, mine: 60, theirs: 22))
        held.remote.setOnline(true)
        await synced(held.account)
    }

    /// This clock is behind the account's goal, and the choice still replaces it.
    func testAccountGoalReviewKeepsLocalGoalsOnASlowClock() async throws {
        let held = try await holdGoals(goalRows(account: true, at: 2_000))
        let decision = try XCTUnwrap(held.review.resolution([0: .local]))
        let done = try await held.account.resolveGoals(decision, from: held.scope, online: true)
        XCTAssertNil(done.goalReview)
        XCTAssertEqual(done.pending, 0)
        let here = try await goals(held.account, held.scope)
        XCTAssertEqual(here.first, 60)
        let (peer, seen) = try await openSpace("restored@example.invalid", "space-synthetic-restored", held.remote)
        let there = try await goals(peer, seen)
        XCTAssertEqual(there.first, 60)
    }

    func testAccountGoalReviewKeepBothCopiesSurvivesInterruptionAndRetryOnAnotherPhone() async throws {
        for competing in [false, true] {
            let held = try await holdGoals(goalRows(account: true, perSide: !competing, competing: competing))
            let decision = try XCTUnwrap(held.review.keepBothCopies())
            let name = try XCTUnwrap(held.review.copyNames.first)
            XCTAssertEqual(held.review.copyNames.count, 1)
            XCTAssertTrue(name.contains(" (device copy "))
            let (peer, seen) = try await openSpace("restored@example.invalid", "space-synthetic-restored", held.remote)
            await fails(.offline) {
                _ = try await held.account.resolveGoals(decision, from: held.scope, online: false)
            }
            held.remote.dropConnection(afterSpacePulls: 1)
            let interrupted = try await held.account.resolveGoals(decision, from: held.scope, online: true)
            XCTAssertEqual(interrupted.activity, .offline)
            XCTAssertNil(interrupted.goalReview)
            held.remote.setOnline(true)
            let account = service(try WorkoutStore(url: held.url), held.remote, folder: held.dir)
            _ = await account.start(online: true)
            let reopened = await account.sync(online: true)
            let scope = try XCTUnwrap(reopened.trainingScope)
            XCTAssertNil(reopened.goalReview)
            XCTAssertEqual(reopened.pending, 0)
            let retry = try await account.resolveGoals(decision, from: scope, online: true)
            XCTAssertEqual(retry.activity, .idle)
            await synced(peer)
            var copyIDs = Set<RecordKey>()
            for (phone, space) in [(account, scope), (peer, seen)] {
                let id = try await phone.perform(in: space) { tx -> RecordKey in
                    let schedule = try tx.programSchedule()
                    XCTAssertEqual(schedule.entries.count, 2)
                    XCTAssertEqual(schedule.current.map(\.id), ["p"])
                    let copy = try XCTUnwrap(schedule.entries.first { $0.id != "p" })
                    XCTAssertTrue(copy.id.isDeviceCopy)
                    XCTAssertEqual(copy.name, name)
                    XCTAssertEqual(copy.status, .inactive)
                    XCTAssertEqual(try payload(tx, .setPlans, "e:w1:s1")["override"]["weight"], 80)
                    let local = try XCTUnwrap(tx.liveRows(.setPlans, program: copy.id).first { $0["setNumber"] == 1 })
                    XCTAssertEqual(local["override"]["weight"], 60)
                    let saved = try XCTUnwrap(tx.liveRows(.setLogs, program: copy.id).first)
                    XCTAssertEqual(saved["actualWeight"], 60)
                    XCTAssertEqual(saved["setPlanId"], local["id"])
                    XCTAssertEqual(saved["updatedAt"], 20)
                    XCTAssertEqual(saved["exerciseId"], local["exerciseId"])
                    let original = try XCTUnwrap(tx.liveRows(.setLogs, program: "p").first)
                    XCTAssertEqual(original["actualWeight"], 22)
                    let completed = RepsHistory.completedLogs([saved, original], programs: ["p", copy.id])
                    XCTAssertEqual(completed.count, competing ? 1 : 2)
                    if competing { XCTAssertEqual(completed.first, original) }
                    return copy.id
                }
                copyIDs.insert(id)
            }
            XCTAssertEqual(copyIDs.count, 1, "retry never creates an extra copy")
        }
    }

    func testAccountGoalReviewKeepBothRechecksLocalAndRemoteAndMovesRunningWorkout() async throws {
        let held = try await holdGoals(goalRows(account: true, perSide: true))
        let first = try XCTUnwrap(held.review.keepBothCopies())
        held.remote.peerRename(space: "space-synthetic-restored", program: "p", name: "Renamed", at: 500)
        await refusesGoals(.changed) { _ = try await held.account.resolveGoals(first, from: held.scope, online: true) }
        let changed = await held.account.snapshot()
        let second = try XCTUnwrap(changed.goalReview?.keepBothCopies())
        let start = write(), pause = write()
        try await held.account.perform(in: held.scope) { tx in
            try tx.startWorkout(program: "p", day: "d", week: 1, start)
            try tx.pauseWorkout(pause)
        }
        await refusesGoals(.changed) { _ = try await held.account.resolveGoals(second, from: held.scope, online: true) }
        let pending = await held.account.snapshot()
        try await held.account.perform(in: held.scope) { tx in
            XCTAssertEqual(try tx.programSchedule().entries.count, 1)
            XCTAssertEqual(try tx.session()?.programId, "p")
        }
        let decision = try XCTUnwrap(pending.goalReview?.keepBothCopies())
        let settled = try await held.account.resolveGoals(decision, from: held.scope, online: true)
        XCTAssertNil(settled.goalReview)
        XCTAssertEqual(settled.pending, 0)
        try await held.account.perform(in: held.scope) { tx in
            let session = try XCTUnwrap(tx.session())
            XCTAssertNotEqual(session.programId, "p")
            XCTAssertNotEqual(session.dayId, "d")
            XCTAssertEqual(session.startedAt, start.at)
            XCTAssertEqual(session.pausedAt, pause.at)
            let workout = try tx.workoutProgram(session)
            XCTAssertEqual(workout.program.id, RecordKey(session.programId))
            XCTAssertEqual(session.day(in: workout).next?["setNumber"], 2)
            XCTAssertEqual(try tx.programSchedule().current.first?.name, "Renamed")
        }
    }

    func testAccountGoalReviewKeepBothTargetsUndoAtOnlyTheCopiedWorkout() async throws {
        let held = try await holdGoals(goalRows(account: true, perSide: true))
        let start = write(), log = write()
        try await held.account.perform(in: held.scope) { tx in
            try tx.startWorkout(program: "p", day: "d", week: 1, start)
            try tx.logSet(plan: "e:w1:s2", weight: 21, reps: 8, log)
            XCTAssertNotNil(try tx.session()?.undoSequence)
        }
        let updated = await held.account.sync(online: true)
        let keep = try XCTUnwrap(updated.goalReview?.keepBothCopies())
        let done = try await held.account.resolveGoals(keep, from: held.scope, online: true)
        XCTAssertNil(done.goalReview)
        XCTAssertEqual(done.pending, 0)
        let reopened = service(try WorkoutStore(url: held.url), held.remote, folder: held.dir)
        let ready = await reopened.start(online: true)
        let scope = try XCTUnwrap(ready.trainingScope)
        let undo = write()
        try await reopened.perform(in: scope) { tx in
            let session = try XCTUnwrap(tx.session())
            let copy = RecordKey(session.programId)
            XCTAssertTrue(copy.isDeviceCopy)
            let original = try tx.liveRows(.setLogs, program: "p")
            XCTAssertEqual(original.map { $0["actualWeight"] }, [22])
            XCTAssertEqual(try tx.liveRows(.setLogs, program: copy).count, 2)
            try tx.undoLastSet(sequence: XCTUnwrap(session.undoSequence), undo)
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p"), original)
            XCTAssertEqual(try tx.liveRows(.setLogs, program: copy).map { $0["actualWeight"] }, [60])
        }
        await synced(reopened)
        let (peer, seen) = try await openSpace("restored@example.invalid", "space-synthetic-restored", held.remote)
        try await peer.perform(in: seen) { tx in
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "p").map { $0["actualWeight"] }, [22])
            let copy = try XCTUnwrap(tx.programSchedule().entries.first { $0.id.isDeviceCopy })
            XCTAssertEqual(try tx.liveRows(.setLogs, program: copy.id).map { $0["actualWeight"] }, [60])
        }
    }

    func testAccountBlockedGoalReviewKeepsBothVersionsAndMatchingSidesUnblocksIt() async throws {
        let competing = try await holdGoals(goalRows(account: true, competing: true))
        XCTAssertEqual(competing.review.blocked, .incompatible)
        XCTAssertNil(competing.review.resolution([0: .incoming]))
        let here = try await goals(competing.account, competing.scope)
        XCTAssertEqual(here, GoalState(first: 60, mine: 60, theirs: nil))
        await fails(.unsentChanges) { _ = try await competing.account.signOut(discardUnsent: false, online: true) }

        let held = try await holdGoals(goalRows(account: true, perSide: true))
        XCTAssertEqual(held.review.blocked, .perSide)
        clock.withLock { $0 += 1_000 }
        let edit = write()
        try await held.account.perform(in: held.scope) { tx in
            _ = try tx.correct(.perSide(program: "p", exercise: payload(tx, .exercises, "e"), weight: true,
                                        amount: false), edit)
        }
        let open = await held.account.sync(online: true)
        XCTAssertNil(open.goalReview?.blocked)
        let decision = try XCTUnwrap(open.goalReview?.resolution([0: .incoming]))
        let done = try await held.account.resolveGoals(decision, from: held.scope, online: true)
        XCTAssertEqual(done.activity, .idle)
        XCTAssertEqual(done.pending, 0)
        let result = try await goals(held.account, held.scope)
        XCTAssertEqual(result, GoalState(first: 80, mine: 60, theirs: 22))
    }

    func testAccountSignOutThenOtherAccountShowsNoPreviousRows() async throws {
        let dir = try folder()
        let remote = server()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        let aResult = try await signIn(account, "a@example.invalid").trainingScope
        let a = try XCTUnwrap(aResult)
        let out = try await account.signOut(discardUnsent: false, online: true)
        XCTAssertEqual(out.phase, .signedOut)
        XCTAssertNil(out.context)
        XCTAssertEqual(out.pending, 0)
        await fails(.scopeChanged) { _ = try await self.has(account, a, program: "program-a") }
        let anonymous = try await store.shownSpace()
        XCTAssertEqual(anonymous.owner, .anonymous)
        let bResult = try await signIn(account, "b@example.invalid").trainingScope
        let b = try XCTUnwrap(bResult)
        XCTAssertEqual(b.account, "synthetic-b")
        let leaked = try await has(account, b, program: "program-a")
        let own = try await has(account, b, program: "program-b")
        XCTAssertFalse(leaked)
        XCTAssertTrue(own)
        await fails(.scopeChanged) { _ = try await self.has(account, a, program: "program-b") }
    }

    func testAccountRapidAttemptsRejectStaleCodesAndCallbacks() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let firstResult = try await account.sendCode(to: "a@example.invalid", captcha: nil).attempt
        let first = try XCTUnwrap(firstResult)
        let secondResult = try await account.sendCode(to: "b@example.invalid", captcha: nil).attempt
        let second = try XCTUnwrap(secondResult)
        await fails(.staleAttempt) { _ = try await account.verify(first.id, code: SyntheticAccountServer.code, captcha: nil) }
        let google = try await account.beginGoogle()
        await fails(.staleAttempt) { _ = try await account.verify(second.id, code: SyntheticAccountServer.code, captcha: nil) }
        let done = try await account.finishGoogle(google.attempt, callback: remote.googleCallback(approve: true))
        XCTAssertEqual(done.context?.account, "synthetic-google")
        await fails(.staleAttempt) { _ = try await account.finishGoogle(google.attempt, callback: remote.googleCallback(approve: true)) }
    }

    func testAccountGoogleCancellationAndReplayConsumeTheAttempt() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let cancelled = try await account.beginGoogle()
        XCTAssertEqual(cancelled.callbackScheme, SyntheticAccountServer.callbackScheme)
        await fails(.cancelled) { _ = try await account.finishGoogle(cancelled.attempt, callback: remote.googleCallback(approve: false)) }
        await fails(.staleAttempt) { _ = try await account.finishGoogle(cancelled.attempt, callback: remote.googleCallback(approve: true)) }
        let closed = try await account.beginGoogle()
        await fails(.cancelled) { _ = try await account.finishGoogle(closed.attempt, callback: nil) }
        let blocked = try await account.beginGoogle()
        await fails(.blocked) {
            _ = try await account.finishGoogle(blocked.attempt, callback: URL(
                string: "\(SyntheticAccountServer.callbackScheme)://auth-callback?error=access_denied&error_code=user_banned"))
        }
        let foreign = try await account.beginGoogle()
        await fails(.unavailable) {
            _ = try await account.finishGoogle(foreign.attempt, callback: URL(string: "https://example.invalid/auth-callback?code=abcdefgh"))
        }
        XCTAssertFalse(remote.events.contains("google"), "no exchange for a cancelled, closed or foreign callback")
    }

    func testAccountCaptchaNeedsAFreshResponseForEachStep() async throws {
        let dir = try folder()
        let remote = server { $0.captchaRequired = true }
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        let start = await account.start(online: true)
        XCTAssertTrue(start.captchaRequired)
        await fails(.captchaRequired) { _ = try await account.sendCode(to: "a@example.invalid", captcha: nil) }
        let token = "synthetic-captcha-1"
        let attemptResult = try await account.sendCode(to: "a@example.invalid", captcha: token).attempt
        let attempt = try XCTUnwrap(attemptResult)
        await fails(.captchaRequired) { _ = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: token) }
        let ready = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: "synthetic-captcha-2")
        XCTAssertEqual(ready.phase, .ready)
    }

    func testAccountPasswordOpensOnlyListedAccountsAndIsNotKept() async throws {
        let dir = try folder(), remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let password = SyntheticAccountServer.password
        func refused(_ expected: AccountError, _ email: String, _ password: String, line: UInt = #line) async {
            await fails(expected, line: line) { _ = try await account.signIn(email: email, password: password, captcha: nil) }
            let state = await account.snapshot()
            XCTAssertEqual(state.phase, .signedOut, line: line)
            XCTAssertNil(state.attempt, line: line)
        }
        await refused(.invalidEmail, "coach", password)
        await refused(.invalidPassword, "coach@example.invalid", "")
        XCTAssertEqual(remote.events, [], "nothing to ask the server")
        // The same answer with a password, without one and without an account.
        await refused(.invalidPassword, "coach@example.invalid", "wrong")
        await refused(.invalidPassword, "a@example.invalid", password)
        await refused(.invalidPassword, "nobody@example.com", password)
        await refused(.blocked, "blocked@example.invalid", password)
        remote.setOnline(false)
        await refused(.offline, "coach@example.invalid", password)
        remote.setOnline(true)

        let ready = try await account.signIn(email: " coach@example.invalid ", password: password, captcha: nil)
        XCTAssertEqual(ready.phase, .ready)
        XCTAssertEqual(ready.context?.account, "synthetic-coach")
        XCTAssertFalse(String(reflecting: ready).contains(password))
        let relaunched = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        let again = await relaunched.start(online: true)
        XCTAssertEqual(again.phase, .ready)
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            XCTAssertNil(try Data(contentsOf: file).range(of: Data(password.utf8)), file.lastPathComponent)
        }
    }

    func testAccountPasswordNeedsAFreshCaptchaForEachTry() async throws {
        let dir = try folder(), remote = server { $0.captchaRequired = true }
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        func signIn(_ password: String, _ captcha: String?) async throws -> AccountSnapshot {
            try await account.signIn(email: "coach@example.invalid", password: password, captcha: captcha)
        }
        let password = SyntheticAccountServer.password
        await fails(.captchaRequired) { _ = try await signIn(password, nil) }
        await fails(.invalidPassword) { _ = try await signIn("wrong", "synthetic-captcha-1") }
        await fails(.captchaRequired) { _ = try await signIn(password, "synthetic-captcha-1") }
        XCTAssertEqual(remote.events, ["password"], "a used answer never leaves the phone")
        await fails(.captchaRequired) { _ = try await signIn(password, "refused by the server") }
        let ready = try await signIn(password, "synthetic-captcha-2")
        XCTAssertEqual(ready.phase, .ready)
    }

    func testAccountPasswordSignInTakesTheSamePathAsACode() async throws {
        let dir = try folder(), remote = server()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        try await trainLocally(store)
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        let password = SyntheticAccountServer.password
        try await store.command(in: .local) { try $0.setActiveSession(Data("{}".utf8)) }
        await fails(.activeWorkout) { _ = try await account.signIn(email: "coach@example.invalid", password: password, captcha: nil) }
        XCTAssertEqual(remote.events, [])
        try await store.command(in: .local) { try $0.setActiveSession(nil) }

        // Local training moves into the account's own space.
        _ = try await account.signIn(email: "coach@example.invalid", password: password, captcha: nil)
        let ready = await account.sync(online: true)
        let scope = try XCTUnwrap(ready.trainingScope)
        XCTAssertEqual(scope.shown.id, "space-own")
        for id in ["mine", "program-own"] {
            let present = try await has(account, scope, program: id)
            XCTAssertTrue(present, id)
        }
        let left = try await anonymousRows(store)
        XCTAssertEqual(left, 0)

        // A phone that holds this account's data takes no other one.
        remote.revokeSessions()
        let locked = await account.sync(online: true)
        XCTAssertEqual(locked.phase, .locked(.signInAgain))
        await fails(.otherAccount) { _ = try await account.signIn(email: "client@example.invalid", password: password, captcha: nil) }
        let back = try await account.signIn(email: "coach@example.invalid", password: password, captcha: nil)
        XCTAssertEqual(back.phase, .ready)
    }

    func testAccountOfflineRelaunchStaysClosedUntilValidated() async throws {
        let dir = try folder()
        let remote = server()
        let url = dir.appending(path: "w.sqlite")
        let first = service(try WorkoutStore(url: url), remote, folder: dir)
        _ = await first.start(online: true)
        _ = try await signIn(first, "a@example.invalid")
        remote.setOnline(false)
        let relaunched = service(try WorkoutStore(url: url), remote, folder: dir)
        let locked = await relaunched.start(online: false)
        XCTAssertEqual(locked.phase, .locked(.offline))
        XCTAssertNil(locked.context)
        XCTAssertEqual(locked.pending, 0)
        let still = await relaunched.sync(online: false)
        XCTAssertEqual(still.phase, .locked(.offline))
        remote.setOnline(true)
        let unlocked = await relaunched.sync(online: true)
        let scope = try XCTUnwrap(unlocked.trainingScope)
        XCTAssertEqual(scope.shown.id, "space-a")
        let present = try await has(relaunched, scope, program: "program-a")
        XCTAssertTrue(present)
    }

    func testAccountExpiredOfflineRelaunchRecoversWhenTheProviderReturns() async throws {
        let dir = try folder()
        let remote = server { $0.sessionLifetime = 8_000 }
        let url = dir.appending(path: "w.sqlite")
        let first = service(try WorkoutStore(url: url), remote, folder: dir)
        _ = await first.start(online: true)
        let signedIn = try await signIn(first, "a@example.invalid")
        let original = try XCTUnwrap(signedIn.trainingScope)
        let saved = try await has(first, original, program: "program-a")
        XCTAssertTrue(saved)

        clock.withLock { $0 += 60_000 }
        remote.setOnline(false)
        let relaunched = service(try WorkoutStore(url: url), remote, folder: dir)
        // The path monitor may still report connectivity when the provider is unreachable.
        let locked = await relaunched.start(online: true)
        XCTAssertEqual(locked.phase, .locked(.offline))
        XCTAssertNil(locked.context)
        XCTAssertNil(locked.trainingScope)
        let retry = await relaunched.sync(online: false)
        XCTAssertEqual(retry.phase, .locked(.offline))
        XCTAssertNil(retry.trainingScope)

        remote.setOnline(true)
        let recovered = await relaunched.sync(online: true)
        let restored = try XCTUnwrap(recovered.trainingScope)
        XCTAssertEqual(recovered.context?.account, "synthetic-a")
        XCTAssertEqual(restored.shown.id, original.shown.id)
        let present = try await has(relaunched, restored, program: "program-a")
        XCTAssertTrue(present)
    }

    func testAccountRevocationLocksButKeepsUnsentEditsForTheSameOwner() async throws {
        let dir = try folder()
        let remote = server()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        let scopeResult = try await signIn(account, "a@example.invalid").trainingScope
        let scope = try XCTUnwrap(scopeResult)
        _ = try await account.perform(in: scope) {
            try $0.put(.accountSettings, payload: #"{"id":"settings","unit":"kg","updatedAt":2000}"#)
        }
        remote.revokeSessions()
        let locked = await account.sync(online: true)
        XCTAssertEqual(locked.phase, .locked(.signInAgain))
        XCTAssertNil(locked.context)
        await fails(.scopeChanged) { _ = try await self.has(account, scope, program: "program-a") }
        // Another identity cannot take over the locked rows through sign-in.
        let otherResult = try await account.sendCode(to: "b@example.invalid", captcha: nil).attempt
        let other = try XCTUnwrap(otherResult)
        await fails(.otherAccount) { _ = try await account.verify(other.id, code: SyntheticAccountServer.code, captcha: nil) }
        let shown = try await store.shownSpace()
        XCTAssertEqual(shown.owner, .account("synthetic-a"))
        let againResult = try await account.sendCode(to: "a@example.invalid", captcha: nil).attempt
        let again = try XCTUnwrap(againResult)
        _ = try await account.verify(again.id, code: SyntheticAccountServer.code, captcha: nil)
        let synced = await account.sync(online: true)
        XCTAssertNotNil(synced.trainingScope)
        XCTAssertEqual(synced.pending, 0, "the edit survived the denial and went up after re-authentication")
    }

    /// A different person cannot claim a locked phone. Even a trainer with
    /// access to the very same space must never send the client's pending rows.
    private func reclaim(_ account: AccountService, as owner: String, refusing other: String) async throws {
        let request = try await account.sendCode(to: other, captcha: nil)
        let attempt = try XCTUnwrap(request.attempt)
        await fails(.otherAccount) {
            _ = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
        }
        let locked = await account.sync(online: true)
        XCTAssertNil(locked.context)
        XCTAssertNil(locked.trainingScope)
        let retry = try await account.sendCode(to: owner, captcha: nil)
        let original = try XCTUnwrap(retry.attempt)
        let reopened = try await account.verify(original.id, code: SyntheticAccountServer.code, captcha: nil)
        XCTAssertEqual(reopened.phase, .ready)
    }

    func testAccountUnsentWorkoutSurvivesRevocationAnotherLoginAndFailedRetry() async throws {
        for (owner, other, space, name) in [
            ("a@example.invalid", "b@example.invalid", "space-a", "program-a"),
            ("client@example.invalid", "coach@example.invalid", "space-coach", "program-coach")
        ] {
            let remote = server(), id = RecordKey(name)
            let (account, scope) = try await openSpace(owner, space, remote)
            let cycle = write()
            try await account.perform(in: scope) {
                try $0.addProgramCycle(id, reviewing: $0.programLineup(), cycle)
            }
            await synced(account)
            let start = write(), first = write(), second = write(), finish = write()
            let original = try await account.perform(in: scope) { tx in
                try tx.startWorkout(program: id, day: RecordKey(name + "-day"), week: 1, start)
                try tx.logSet(plan: RecordKey(name + "-row:w1:s1"), weight: 22, reps: 10, first)
                try tx.logSet(plan: RecordKey(name + "-row:w1:s2"), weight: 22, reps: 9, second)
                _ = try tx.finishWorkout(finish)
                return try tx.liveRows(.setLogs, program: id) + tx.liveRows(.workouts, program: id)
            }
            XCTAssertEqual(original.count, 3)
            remote.revokeSessions()
            let locked = await account.sync(online: true)
            XCTAssertEqual(locked.phase, .locked(.signInAgain))
            await fails(.scopeChanged) { _ = try await self.has(account, scope, program: name) }
            let sent = remote.events.filter { $0 == "push" }.count
            try await reclaim(account, as: owner, refusing: other)
            XCTAssertEqual(remote.events.filter { $0 == "push" }.count, sent)
            remote.setOnline(false)
            let interrupted = await account.sync(online: true)
            XCTAssertEqual(interrupted.activity, .offline)
            XCTAssertGreaterThanOrEqual(interrupted.pending, original.count)
            XCTAssertFalse(remote.rows(in: space).contains { $0.kind == "setLogs" || $0.kind == "workouts" })

            remote.setOnline(true)
            await synced(account)
            let (peer, seen) = try await openSpace(owner, space, remote)
            let recovered = try await peer.perform(in: seen) { tx in
                try tx.liveRows(.setLogs, program: id) + tx.liveRows(.workouts, program: id)
            }
            XCTAssertEqual(recovered, original)
            for outside in ["space-b", "space-own"] {
                XCTAssertFalse(remote.rows(in: outside).contains { $0.kind == "setLogs" || $0.kind == "workouts" })
            }
        }
    }

    func testAccountRevocationBeforeSpaceSelectionLeavesLocalTrainingForItsFirstOwner() async throws {
        let dir = try folder(), remote = server(), file = dir.appending(path: "w.sqlite")
        let store = try WorkoutStore(url: file)
        try await trainLocally(store)
        let count = try await anonymousRows(store)
        XCTAssertGreaterThan(count, 0)
        let first = service(store, remote, folder: dir)
        _ = await first.start(online: true)
        let request = try await first.sendCode(to: "a@example.invalid", captcha: nil)
        let original = try XCTUnwrap(request.attempt)
        let waiting = try await first.verify(original.id, code: SyntheticAccountServer.code, captcha: nil)
        XCTAssertEqual(waiting.context?.account, "synthetic-a")
        XCTAssertNil(waiting.trainingScope)
        remote.revokeSessions()
        let relaunched = service(try WorkoutStore(url: file), remote, folder: dir)
        let locked = await relaunched.start(online: true)
        XCTAssertEqual(locked.phase, .locked(.signInAgain))
        try await reclaim(relaunched, as: "a@example.invalid", refusing: "b@example.invalid")
        let stillLocal = try await anonymousRows(store)
        XCTAssertEqual(stillLocal, count)
        let finished = await relaunched.sync(online: true)
        XCTAssertEqual(finished.trainingScope?.shown.id, "space-a")
        let remaining = try await anonymousRows(store)
        XCTAssertEqual(remaining, 0)
        let (peer, seen) = try await openSpace("a@example.invalid", "space-a", remote)
        let recovered = try await liveLog(peer, seen)
        XCTAssertTrue(recovered)
        let (other, theirs) = try await openSpace("b@example.invalid", "space-b", remote)
        let wrongLog = try await liveLog(other, theirs)
        let wrongProgram = try await has(other, theirs, program: "mine")
        XCTAssertFalse(wrongLog)
        XCTAssertFalse(wrongProgram)
    }

    func testAccountRemovalOpensAClosedPhoneOffline() async throws {
        let dir = try folder()
        let remote = server()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        let scopeResult = try await signIn(account, "a@example.invalid").trainingScope
        let scope = try XCTUnwrap(scopeResult)
        await fails(.locked) { _ = try await account.accountLosses() }
        await fails(.locked) { _ = try await account.removeAccountData(online: true) }
        _ = try await account.perform(in: scope) {
            try $0.put(.accountSettings, payload: #"{"id":"settings","unit":"kg","updatedAt":2000}"#)
        }
        remote.revokeSessions()
        let locked = await account.sync(online: true)
        XCTAssertTrue(locked.canRemoveAccountData)
        let losses = try await account.accountLosses()
        XCTAssertEqual(losses, AccountLosses(changes: 1, activeWorkout: false))
        remote.setOnline(false)
        let removed = try await account.removeAccountData(online: false)
        XCTAssertEqual(removed.phase, .signedOut)
        XCTAssertEqual(removed.localTraining, .empty)
        XCTAssertFalse(removed.canRemoveAccountData)
        let shown = try await store.shownSpace()
        XCTAssertEqual(shown.owner, .anonymous)
        remote.setOnline(true)
        let bResult = try await signIn(account, "b@example.invalid").trainingScope
        let b = try XCTUnwrap(bResult)
        let leaked = try await has(account, b, program: "program-a")
        XCTAssertFalse(leaked)
    }

    func testAccountRemovalIsOfferedForAMissingSessionButNotForAFailedConnection() async throws {
        let dir = try folder()
        let remote = server()
        let url = dir.appending(path: "w.sqlite")
        let first = service(try WorkoutStore(url: url), remote, folder: dir)
        _ = await first.start(online: true)
        _ = try await signIn(first, "a@example.invalid")
        let second = service(try WorkoutStore(url: url), remote, folder: dir)
        let offline = await second.start(online: false)
        XCTAssertEqual(offline.phase, .locked(.offline))
        XCTAssertFalse(offline.canRemoveAccountData)
        await fails(.locked) { _ = try await second.removeAccountData(online: false) }
        try FileManager.default.removeItem(at: dir.appending(path: "synthetic-session"))
        let third = service(try WorkoutStore(url: url), remote, folder: dir)
        let locked = await third.start(online: true)
        XCTAssertEqual(locked.phase, .locked(.storage))
        XCTAssertTrue(locked.canRemoveAccountData)
        let removed = try await third.removeAccountData(online: true)
        XCTAssertEqual(removed.phase, .signedOut)
    }

    func testAccountRefusedEditsAreCountedAndKept() async throws {
        let dir = try folder()
        let remote = server { $0.refuseSettings = true }
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let scopeResult = try await signIn(account, "a@example.invalid").trainingScope
        let scope = try XCTUnwrap(scopeResult)
        _ = try await account.perform(in: scope) {
            try $0.put(.accountSettings, payload: #"{"id":"settings","unit":"kg","updatedAt":2000}"#)
        }
        let waiting = await account.syncIfPending(online: false)
        XCTAssertEqual(waiting.pending, 1)
        let refused = await account.syncIfPending(online: true)
        XCTAssertEqual(refused.pending, 0)
        XCTAssertEqual(refused.refused, 1)
        let kept = try await account.perform(in: scope) { try $0.record(.accountSettings, id: "settings")?.refused != nil }
        XCTAssertTrue(kept)
        await fails(.unsentChanges) { _ = try await account.signOut(discardUnsent: false, online: true) }
    }

    /// The server refuses the whole push for one row. Only that row stays behind.
    func testAccountClientsRefusedProgramNeitherSignsOutNorBlocksOtherEdits() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let scopeResult = try await signIn(account, "client@example.invalid").trainingScope
        let scope = try XCTUnwrap(scopeResult)
        // Opening the first space validates its new grant once.
        let resumed = resumes(remote)
        _ = try await account.perform(in: scope) { tx in
            _ = try tx.put(.programs, payload: #"{"id":"mine","name":"Mine","weeks":1,"isTemplate":false,"updatedAt":2000}"#)
            _ = try tx.put(.programs, payload: #"{"id":"program-coach","name":"Longer","weeks":5,"isTemplate":false,"updatedAt":2000}"#)
            _ = try tx.put(.workouts, payload: #"{"id":"w1","programId":"program-coach","dayId":"program-coach-day","week":1,"startedAt":2000,"endedAt":3000,"activeMs":1000,"updatedAt":3000}"#)
        }
        for _ in 0..<2 {
            let synced = await account.sync(online: true)
            XCTAssertEqual(synced.phase, .ready)
            XCTAssertEqual(synced.trainingScope, scope, "the same grant stays open")
            XCTAssertEqual(synced.pending, 0, "the other edits went up")
            XCTAssertEqual(synced.refused, 1)
        }
        let rows = try await account.perform(in: scope) { tx in
            (try tx.record(.programs, id: "mine")?.refused, try tx.record(.programs, id: "program-coach")?.refused,
             try tx.record(.workouts, id: "w1")?.refused)
        }
        XCTAssertNotNil(rows.0)
        XCTAssertNil(rows.1)
        XCTAssertNil(rows.2)
        XCTAssertEqual(resumes(remote), resumed)
    }

    func testAccountRefreshesOnceWhenTheServerKeepsCallingTheSessionExpired() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let scope = try await signIn(account, "a@example.invalid").trainingScope
        let resumed = resumes(remote)
        remote.expireRecords(true)
        let stopped = await account.sync(online: true)
        XCTAssertEqual(stopped.activity, .failed(.unavailable))
        XCTAssertEqual(stopped.trainingScope, scope, "training stays open")
        XCTAssertEqual(resumes(remote), resumed + 1)
        // The next trigger tries once more, then recovers when the server does.
        let again = await account.sync(online: true)
        XCTAssertEqual(again.activity, .failed(.unavailable))
        XCTAssertEqual(resumes(remote), resumed + 2)
        remote.expireRecords(false)
        let recovered = await account.sync(online: true)
        XCTAssertEqual(recovered.trainingScope, scope)
        XCTAssertEqual(recovered.activity, .idle)
    }

    /// A switch already renews the session for the new grant.
    func testAccountSwitchRefreshesOnceWhenTheServerCallsTheNewSessionExpired() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let sent = try await account.sendCode(to: "a@example.invalid", captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        let ready = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
        let placeholder = try XCTUnwrap(ready.context?.scope)
        remote.expireRecords(true)
        let stopped = try await account.request(.switchSpace("space-a"), from: placeholder, online: true)
        XCTAssertEqual(stopped.phase, .ready)
        XCTAssertNil(stopped.trainingScope, "nothing has loaded yet")
        XCTAssertEqual(resumes(remote), 1)
        remote.expireRecords(false)
        let recovered = await account.sync(online: true)
        XCTAssertEqual(recovered.trainingScope?.shown.id, "space-a")
    }

    func testAccountBodyAndTimerEditsSyncAsPrivateAccountRecords() async throws {
        let remote = server()
        let dir = try folder()
        let phone = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await phone.start(online: true)
        let ready = try await signIn(phone, "a@example.invalid")
        let a = try XCTUnwrap(ready.ownerJournalScope)
        let days = BodyDay(zone: try XCTUnwrap(TimeZone(identifier: "UTC")))
        let bodyWrite = write()
        let journal = try await phone.perform(in: a) { tx in
            try tx.changeBody(.save(day: "1970-01-01", weight: 80, bodyFat: 19, unit: "kg"),
                              reviewing: tx.bodyJournal(), days: days, bodyWrite)
        }
        let timerWrite = write()
        _ = try await phone.perform(in: a) { tx in
            var draft = TimerDraft(.tabata)
            draft.name = "Bike"
            return try tx.changeTimer(.save(draft), reviewing: tx.timerLibrary(), timerWrite)
        }
        let waiting = await phone.syncIfPending(online: false)
        XCTAssertEqual(waiting.pending, 2)
        let synced = await phone.syncIfPending(online: true)
        XCTAssertEqual(synced.pending, 0)
        XCTAssertEqual(synced.refused, 0)

        func contents(_ account: AccountService, _ scope: ScopeToken) async throws
            -> (weights: [Double], fat: [Double], timers: [String]) {
            try await account.perform(in: scope) { tx in
                let entries = try tx.bodyJournal().entries
                return (entries.compactMap { $0["weight"].number }, entries.compactMap { $0["bodyFat"].number },
                        try tx.timerLibrary().saved.map(\.name))
            }
        }
        let otherDir = try folder()
        let second = service(try WorkoutStore(url: otherDir.appending(path: "w.sqlite")), remote, folder: otherDir)
        _ = await second.start(online: true)
        let restoredAccount = try await signIn(second, "a@example.invalid")
        let restored = try await contents(second, XCTUnwrap(restoredAccount.ownerJournalScope))
        XCTAssertEqual(restored.weights, [80])
        XCTAssertEqual(restored.fat, [19])
        XCTAssertEqual(restored.timers, ["Bike"])

        let closed = try await phone.signOut(discardUnsent: false, online: true)
        XCTAssertNil(closed.ownerJournalScope)
        let next = try await signIn(phone, "b@example.invalid")
        let b = try XCTUnwrap(next.ownerJournalScope)
        await fails(.scopeChanged) { _ = try await phone.perform(in: a) { try $0.bodyJournal() } }
        let deletion = write()
        await fails(.scopeChanged) {
            _ = try await phone.perform(in: b) { tx in
                try tx.changeBody(.delete("w-1970-01-01"), reviewing: journal, days: days, deletion)
            }
        }
        let fresh = try await contents(phone, b)
        XCTAssertTrue(fresh.weights.isEmpty && fresh.fat.isEmpty && fresh.timers.isEmpty)
    }

    func testAccountJournalStaysOutOfTheTrainersClientView() async throws {
        let (coach, clientView) = try await openSpace("coach@example.invalid", "space-coach", server())
        let client = await coach.snapshot()
        XCTAssertEqual(client.context?.role, .trainer)
        XCTAssertEqual(client.trainingScope, clientView)
        XCTAssertNil(client.ownerJournalScope)
        let own = try await coach.request(.switchSpace("space-own"), from: clientView, online: true)
        XCTAssertEqual(own.context?.role, .personal)
        XCTAssertNotNil(own.ownerJournalScope)
        XCTAssertEqual(own.ownerJournalScope, own.trainingScope)
    }

    func testAccountPendingSignOutFinishesOnReconnect() async throws {
        let dir = try folder()
        let remote = server()
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        let scopeResult = try await signIn(account, "a@example.invalid").trainingScope
        let scope = try XCTUnwrap(scopeResult)
        remote.setOnline(false)
        _ = try await account.perform(in: scope) {
            try $0.put(.accountSettings, payload: #"{"id":"settings","unit":"kg","updatedAt":2000}"#)
        }
        await fails(.unsentChanges) { _ = try await account.signOut(discardUnsent: false, online: false) }
        let pending = try await account.signOut(discardUnsent: true, online: false)
        XCTAssertEqual(pending.phase, .signingOut)
        XCTAssertNil(pending.context)
        await fails(.scopeChanged) { _ = try await self.has(account, scope, program: "program-a") }
        let still = await account.sync(online: false)
        XCTAssertEqual(still.phase, .signingOut)
        remote.setOnline(true)
        let done = await account.sync(online: true)
        XCTAssertEqual(done.phase, .signedOut)
        let shown = try await store.shownSpace()
        XCTAssertEqual(shown.owner, .anonymous)
    }

    /// A set logged after the access token ran out, first offline then online.
    func testAccountExpiryKeepsTrainingOpenAndRenewsInPlace() async throws {
        let dir = try folder()
        let remote = server { $0.sessionLifetime = 10_000 }
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        let account = service(store, remote, folder: dir)
        _ = await account.start(online: true)
        let scopeResult = try await signIn(account, "a@example.invalid").trainingScope
        let scope = try XCTUnwrap(scopeResult)
        let resumed = resumes(remote)
        func edit(_ name: String, at: Int64) async throws {
            _ = try await account.perform(in: scope) {
                try $0.put(.programs, payload: #"{"id":"program-a","name":"\#(name)","weeks":4,"isTemplate":false,"updatedAt":\#(at)}"#)
            }
        }
        clock.withLock { $0 += 20_000 }
        remote.setOnline(false)
        try await edit("Offline", at: 21_000)
        let offline = await account.sync(online: false)
        XCTAssertEqual(offline.trainingScope, scope)
        let unreachable = await account.sync(online: true)
        XCTAssertEqual(unreachable.trainingScope, scope)
        XCTAssertEqual(unreachable.activity, .offline)
        XCTAssertEqual(unreachable.pending, 1)
        remote.setOnline(true)
        let renewed = await account.sync(online: true)
        XCTAssertEqual(renewed.trainingScope, scope, "the same grant, so nothing on screen closes")
        XCTAssertEqual(renewed.pending, 0)
        XCTAssertEqual(renewed.activity, .idle)
        let before = resumes(remote)
        XCTAssertGreaterThan(before, resumed)
        clock.withLock { $0 += 20_000 }
        try await edit("Online", at: 41_000)
        let again = await account.sync(online: true)
        XCTAssertEqual(again.trainingScope, scope)
        XCTAssertEqual(again.pending, 0)
        XCTAssertEqual(resumes(remote), before + 1)
        // A relaunch is different: it stays closed until validated online.
        let relaunched = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        let closed = await relaunched.start(online: false)
        XCTAssertEqual(closed.phase, .locked(.offline))
    }

    func testAccountRevokedWhileExpiredLocksAtTheNextRenewal() async throws {
        let dir = try folder()
        let remote = server { $0.sessionLifetime = 10_000 }
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let scopeResult = try await signIn(account, "a@example.invalid").trainingScope
        let scope = try XCTUnwrap(scopeResult)
        clock.withLock { $0 += 20_000 }
        remote.revokeSessions()
        let locked = await account.sync(online: true)
        XCTAssertEqual(locked.phase, .locked(.signInAgain))
        await fails(.scopeChanged) { _ = try await self.has(account, scope, program: "program-a") }
    }

    func testAccountNewAccountOnboardingChoosesTypeThenOwnSpace() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let fresh = try await signIn(account, "new@example.invalid")
        let context = try XCTUnwrap(fresh.context)
        XCTAssertNil(fresh.trainingScope)
        XCTAssertTrue(context.accountTypeKnown)
        XCTAssertNil(context.accountType)
        let typed = try await account.chooseAccountType(.trainer, from: context.scope)
        XCTAssertEqual(typed.context?.accountType, .trainer)
        let opened = try await account.openPersonalSpace(from: try XCTUnwrap(typed.context?.scope), online: true)
        XCTAssertEqual(opened.trainingScope?.shown.id, "space-synthetic-new-mine")
        XCTAssertEqual(opened.context?.role, .personal)
    }

    func testAccountClientRoleAndMembershipRemoval() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let client = try await signIn(account, "client@example.invalid")
        let scope = try XCTUnwrap(client.trainingScope)
        XCTAssertEqual(client.context?.role, .client)
        XCTAssertEqual(client.ownerJournalScope, scope)
        XCTAssertEqual(client.context?.canEditPrograms, false)
        let present = try await has(account, scope, program: "program-coach")
        XCTAssertTrue(present)
        remote.removeMembership("client@example.invalid", space: "space-coach")
        let removed = await account.sync(online: true)
        XCTAssertEqual(removed.phase, .ready)
        XCTAssertNil(removed.trainingScope, "no space left to show")
        XCTAssertNil(removed.ownerJournalScope)
        XCTAssertNil(removed.context?.space)
        await fails(.scopeChanged) { _ = try await self.has(account, scope, program: "program-coach") }
    }

    // MARK: programs in an account (#206)

    private func write() -> TrainingWrite {
        TrainingWrite(at: clock.withLock { $0 += 10; return $0 }, ids: ids)
    }

    /// Signed in with the given space on screen.
    private func openSpace(_ email: String, _ space: String, _ remote: SyntheticAccountServer) async throws
        -> (AccountService, ScopeToken) {
        let dir = try folder()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        var ready = try await signIn(account, email)
        if ready.trainingScope?.shown.id != space {
            let from = try XCTUnwrap(ready.trainingScope)
            ready = try await account.request(.switchSpace(space), from: from, online: true)
        }
        let scope = try XCTUnwrap(ready.trainingScope)
        XCTAssertEqual(scope.shown.id, space)
        return (account, scope)
    }

    private func synced(_ account: AccountService, line: UInt = #line) async {
        let after = await account.sync(online: true)
        XCTAssertEqual(after.activity, .idle, line: line)
        XCTAssertEqual(after.pending, 0, line: line)
        XCTAssertEqual(after.refused, 0, line: line)
    }

    /// Every program action, in a personal space and as a client's trainer.
    /// A second phone signed in to the space then sees each change.
    func testAccountOwnersAndTrainersChangeProgramsAndPeersSeeIt() async throws {
        for (email, space, name) in [("a@example.invalid", "space-a", "program-a"),
                                     ("coach@example.invalid", "space-coach", "program-coach")] {
            let remote = server(), id = RecordKey(name), day = RecordKey(name + "-day")
            let (account, scope) = try await openSpace(email, space, remote)
            let (peer, seen) = try await openSpace(email, space, remote)
            let cycle = write(), edit = write(), copy = write(), skip = write(), log = write(), delete = write()
            try await account.perform(in: scope) { try $0.addProgramCycle(id, reviewing: $0.programLineup(), cycle) }
            try await account.perform(in: scope) { tx in
                var value = try tx.programEdit(id, reviewing: tx.programLineup())
                XCTAssertEqual(value.initialWeeks, 8)
                value.name = "Edited"
                value.addDay()
                value.days[1].name = "B"
                try tx.saveProgramEdit(value, edit)
            }
            _ = try await account.perform(in: scope) {
                try $0.copyProgram(id, name: "Copied", asTemplate: false, reviewing: $0.programLineup(), copy)
            }
            _ = try await account.perform(in: scope) {
                try $0.changeWorkoutSkip(.skip(program: id, day: day, week: 1), reviewing: $0.programLineup(), skip)
            }
            let planned = try await account.perform(in: scope) {
                try $0.programResults(id, reviewing: $0.programLineup()).planned
            }
            XCTAssertGreaterThan(planned, 0)
            await synced(account)
            _ = await peer.sync(online: true)
            let names = try await peer.perform(in: seen) { tx in
                try tx.programLineup().schedule.entries.map(\.name)
            }
            XCTAssertEqual(Set(names), ["Edited", "Copied"])
            let arrived = try await peer.perform(in: seen) { tx in
                (try tx.trainingProgram(id).progress.days.count, try tx.liveRows(.setLogs, program: id).isEmpty)
            }
            XCTAssertEqual(arrived.0, 2)
            XCTAssertFalse(arrived.1)

            // Training asks first, and stays restorable on every phone.
            try await account.perform(in: scope) { tx in
                try tx.write(.setLogs, ["id": "trained", "programId": .stringUnits(id), "setPlanId": "elsewhere",
                    "exerciseId": .string(name + "-row"), "week": 2, "done": true, "actualWeight": 20,
                    "date": .integer(log.at), "updatedAt": .integer(log.at)])
            }
            try await account.perform(in: scope) { tx in
                XCTAssertThrowsError(try tx.recoverProgram(.delete(id, confirmed: false),
                                                           reviewing: tx.programLineup(), delete)) {
                    XCTAssertEqual($0 as? ProgramScheduleError, .needsConfirmation)
                }
            }
            _ = try await account.perform(in: scope) {
                try $0.recoverProgram(.delete(id, confirmed: true), reviewing: $0.programLineup(), delete)
            }
            await synced(account)
            _ = await peer.sync(online: true)
            let restore = write()
            _ = try await peer.perform(in: seen) { tx in
                let lineup = try tx.programLineup()
                XCTAssertNil(lineup.schedule.entry(id))
                XCTAssertEqual(lineup.recentlyDeleted(at: restore.at).map(\.id), [id])
                return try tx.recoverProgram(.restore(id), reviewing: lineup, restore)
            }
            await synced(peer)
            _ = await account.sync(online: true)
            let back = try await account.perform(in: scope) { try $0.programLineup().schedule.entry(id)?.name }
            XCTAssertEqual(back, "Edited")
        }
    }

    /// The sync that follows a delete must not end its Undo. Another phone
    /// changing the same program does.
    func testAccountUndoDeleteSurvivesSyncUntilTheProgramChanges() async throws {
        let remote = server(), id: RecordKey = "program-a"
        let (account, scope) = try await openSpace("a@example.invalid", "space-a", remote)
        let (peer, seen) = try await openSpace("a@example.invalid", "space-a", remote)
        func delete() async throws -> (ProgramDeletion, ProgramLineup) {
            let stamp = write()
            let gone = try await account.perform(in: scope) {
                try $0.recoverProgram(.delete(id, confirmed: true), reviewing: $0.programLineup(), stamp)
            }
            return (try XCTUnwrap(gone.deletion), try XCTUnwrap(gone.lineup))
        }

        // The button still holds the lineup from before the sync.
        let (first, shown) = try await delete()
        await synced(account)
        let offered = try await account.perform(in: scope) { try $0.canUndo(first) }
        XCTAssertTrue(offered)
        let undo = write()
        let restored = try await account.perform(in: scope) {
            try $0.recoverProgram(.undo(first), reviewing: shown, undo)
        }
        XCTAssertNotNil(restored.lineup?.schedule.entry(id))
        await synced(account)
        _ = await peer.sync(online: true)
        let back = try await peer.perform(in: seen) { try $0.programLineup().schedule.entry(id) != nil }
        XCTAssertTrue(back, "the other phone gets the program back")

        let (second, stale) = try await delete()
        await synced(account)
        _ = await peer.sync(online: true)
        let rename = write()
        try await peer.perform(in: seen) { tx in
            let row = try XCTUnwrap(tx.record(.programs, key: id))
            try tx.revise(.programs, RecordValue(json: Data(row.payload.utf8)), rename) { $0["name"] = "Renamed" }
        }
        await synced(peer)
        _ = await account.sync(online: true)
        let late = write()
        try await account.perform(in: scope) { tx in
            XCTAssertFalse(try tx.canUndo(second))
            XCTAssertThrowsError(try tx.recoverProgram(.undo(second), reviewing: stale, late)) {
                XCTAssertEqual($0 as? ProgramScheduleError, .stale)
            }
        }
    }

    /// The store refuses structure for a client, whatever a screen offers,
    /// and what a client may do is accepted by the server.
    func testAccountClientsSkipAndRepeatButCannotChangeStructure() async throws {
        let remote = server(), id: RecordKey = "program-coach", day: RecordKey = "program-coach-day"
        let (account, scope) = try await openSpace("client@example.invalid", "space-coach", remote)
        let refused: [@Sendable (borrowing StoreCommand, TrainingWrite) throws -> Void] = [
            { _ = try $0.programEdit(id, reviewing: $0.programLineup()); _ = $1 },
            { _ = try $0.copyProgram(id, name: "Copy", asTemplate: true, reviewing: $0.programLineup(), $1) },
            { _ = try $0.beginDraft(name: "Mine", from: .builtIn, reviewing: $0.programLineup(), $1) },
            { _ = try $0.recoverProgram(.delete(id, confirmed: true), reviewing: $0.programLineup(), $1) },
            { _ = try $0.addDay(program: id, name: "B", $1) },
            { tx, stamp in
                let exercise = try XCTUnwrap(tx.trainingProgram(id).progress.exercises.first)
                _ = try tx.correct(.editExercise(program: id, exercise: exercise, input: exercise), stamp)
            },
            { try $0.changeProgram(id, action: .changeType(.cardio), reviewing: $0.programLineup(), confirmed: true, $1) },
        ]
        for (index, action) in refused.enumerated() {
            let stamp = write()
            do {
                try await account.perform(in: scope) { try action($0, stamp) }
                XCTFail("action \(index) was allowed")
            } catch { XCTAssertEqual(error as? ProgramPermissionError, .trainerOnly, "action \(index)") }
        }
        let untouched = await account.syncIfPending(online: true)
        XCTAssertEqual(untouched.pending, 0)

        let cycle = write(), skip = write()
        try await account.perform(in: scope) { try $0.addProgramCycle(id, reviewing: $0.programLineup(), cycle) }
        _ = try await account.perform(in: scope) {
            try $0.changeWorkoutSkip(.skip(program: id, day: day, week: 1), reviewing: $0.programLineup(), skip)
        }
        let weeks = try await account.perform(in: scope) {
            try $0.programResults(id, reviewing: $0.programLineup()).weeks
        }
        XCTAssertEqual(weeks, 8)
        await synced(account)

        let (trainer, seen) = try await openSpace("coach@example.invalid", "space-coach", remote)
        let arrived = try await trainer.perform(in: seen) { tx in
            (try tx.trainingProgram(id).progress.weeks, try tx.liveRows(.setLogs, program: id).isEmpty)
        }
        XCTAssertEqual(arrived.0, 8)
        XCTAssertFalse(arrived.1)
    }

    func testAccountRoleIsKnownAsSoonAsTrainingOpens() async throws {
        let dir = try folder()
        let remote = server()
        let first = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await first.start(online: true)
        _ = try await signIn(first, "client@example.invalid")
        let relaunched = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        // Validated, but before any sync of this grant.
        let opened = await relaunched.start(online: true)
        XCTAssertEqual(opened.phase, .ready)
        XCTAssertEqual(opened.context?.role, .client)
        XCTAssertEqual(opened.context?.canEditPrograms, false)
    }

    /// A signed-in swap or discard works and offers Undo (SignedInUndoTests).
    func testAccountSwapsForTodayAndDiscardsAWorkout() async throws {
        let remote = server(), id: RecordKey = "program-a", day: RecordKey = "program-a-day"
        let (account, scope) = try await openSpace("a@example.invalid", "space-a", remote)
        let cycle = write(), start = write(), swap = write(), discard = write()
        try await account.perform(in: scope) { try $0.addProgramCycle(id, reviewing: $0.programLineup(), cycle) }
        try await account.perform(in: scope) { try $0.startWorkout(program: id, day: day, week: 1, start) }
        let swapped = try await account.perform(in: scope) { tx in
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            return try tx.correct(.swapToday(target, exercise: "program-a-row", name: "Pulldown", startWeight: 30), swap)?.kind == .swappedToday
        }
        XCTAssertTrue(swapped)
        let live = try await account.perform(in: scope) { try $0.liveRows(.exercises, program: id).map { $0["name"].text } }
        XCTAssertEqual(Set(live), ["Row", "Pulldown"])
        let discarded = try await account.perform(in: scope) { tx in
            let target = try XCTUnwrap(tx.trainingSnapshot().target)
            return try tx.correct(.discardWorkout(target), discard)?.kind == .workoutDiscarded
        }
        XCTAssertTrue(discarded)
        let after = try await account.perform(in: scope) { tx in
            (try tx.session() == nil, try tx.liveRows(.exercises, program: id).map { $0["name"].text })
        }
        XCTAssertTrue(after.0)
        XCTAssertEqual(after.1, ["Row"])
        await synced(account)
    }

    func testAccountConflictingPeerEditsSettleByRecordTime() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let scopeResult = try await signIn(account, "a@example.invalid").trainingScope
        let scope = try XCTUnwrap(scopeResult)
        func name() async throws -> String? {
            try await account.perform(in: scope) { tx in
                try tx.record(.programs, id: "program-a").flatMap { try RecordValue(json: Data($0.payload.utf8))["name"].text }
            }
        }
        // Local edit at 2000, newer peer at 3000: the peer wins on pull.
        _ = try await account.perform(in: scope) {
            try $0.put(.programs, payload: #"{"id":"program-a","name":"Local","weeks":4,"isTemplate":false,"updatedAt":2000}"#)
        }
        remote.peerRename(space: "space-a", program: "program-a", name: "Peer", at: 3000)
        let first = await account.sync(online: true)
        XCTAssertEqual(first.pending, 0)
        let peer = try await name()
        XCTAssertEqual(peer, "Peer")
        // Newer local edit at 4000 beats the stored 3000 on push.
        _ = try await account.perform(in: scope) {
            try $0.put(.programs, payload: #"{"id":"program-a","name":"Mine","weeks":4,"isTemplate":false,"updatedAt":4000}"#)
        }
        let second = await account.sync(online: true)
        XCTAssertEqual(second.pending, 0)
        let mine = try await name()
        XCTAssertEqual(mine, "Mine")
    }

    func testAccountFirstLoadInterruptedOfflineStaysHiddenThenSettles() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let sentResult = try await account.sendCode(to: "a@example.invalid", captcha: nil).attempt
        let sent = try XCTUnwrap(sentResult)
        let ready = try await account.verify(sent.id, code: SyntheticAccountServer.code, captcha: nil)
        let placeholder = try XCTUnwrap(ready.context?.scope)
        // The first space page lands, then the terminal page loses the connection.
        remote.dropConnection(afterSpacePulls: 1)
        let interrupted = try await account.request(.switchSpace("space-a"), from: placeholder, online: true)
        XCTAssertEqual(interrupted.phase, .ready)
        XCTAssertEqual(interrupted.activity, .offline, "say that the load stopped")
        XCTAssertTrue(interrupted.spaceLocked)
        XCTAssertNil(interrupted.ownerJournalScope)
        XCTAssertNil(interrupted.trainingScope, "arrivals stay hidden until the load settles")
        let hidden = try XCTUnwrap(interrupted.context?.scope)
        await fails(.loading) {
            _ = try await account.perform(in: hidden) { try $0.record(.programs, id: "program-a") != nil }
        }
        let relaunched = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        let offline = await relaunched.start(online: false)
        XCTAssertEqual(offline.phase, .locked(.offline))
        XCTAssertNil(offline.trainingScope)
        remote.setOnline(true)
        let settled = await relaunched.sync(online: true)
        let scope = try XCTUnwrap(settled.trainingScope)
        XCTAssertEqual(settled.activity, .idle)
        let present = try await has(relaunched, scope, program: "program-a")
        XCTAssertTrue(present)
    }

    func testAccountScopedRequestsNeedTheCurrentGrant() async throws {
        let dir = try folder()
        let remote = server()
        let account = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, folder: dir)
        _ = await account.start(online: true)
        let scopeResult = try await signIn(account, "a@example.invalid").trainingScope
        let scope = try XCTUnwrap(scopeResult)
        // An adapter refuses every name it doesn't know.
        await fails(.unavailable) { _ = try await account.scoped(ScopedRequest(operation: "clientOverview"), in: scope) }
        _ = try await account.signOut(discardUnsent: false, online: true)
        await fails(.scopeChanged) { _ = try await account.scoped(ScopedRequest(operation: "clientOverview"), in: scope) }
        await fails(.scopeChanged) { _ = try await account.request(.refresh, from: scope, online: true) }
    }

    func testGoogleCallbackParsingAcceptsOnlyOnePKCECode() {
        let scheme = "workoutguy-test"
        func parse(_ text: String) -> GoogleCallback? { GoogleCallback.parse(URL(string: text)!, scheme: scheme) }
        XCTAssertEqual(parse("workoutguy-test://auth-callback?code=abc-DEF_123.x"), .code("abc-DEF_123.x"))
        XCTAssertEqual(parse("WORKOUTGUY-TEST://auth-callback?code=abcdefgh"), .code("abcdefgh"))
        XCTAssertEqual(parse("workoutguy-test://auth-callback?error=access_denied&error_description=x"), .cancelled)
        XCTAssertEqual(parse("workoutguy-test://auth-callback?error=server_error"), .failed)
        // As Auth sends them: the error is in the query and again in the fragment.
        let refused = "error=access_denied&error_code=user_banned&error_description=User+is+banned"
        XCTAssertEqual(parse("workoutguy-test://auth-callback?\(refused)#\(refused)&sb="), .blocked)
        XCTAssertEqual(parse("workoutguy-test://auth-callback?error=access_denied#error=access_denied&sb="), .cancelled)
        XCTAssertEqual(parse("workoutguy-test://auth-callback?code=abcdefgh#access_token=leak"), .failed)
        XCTAssertEqual(parse("workoutguy-test://auth-callback?code=abcdefgh&code=ijklmnop"), .failed)
        XCTAssertEqual(parse("workoutguy-test://auth-callback?code=short"), .failed)
        XCTAssertEqual(parse("workoutguy-test://auth-callback?code=abc%20defgh"), .failed)
        XCTAssertEqual(parse("workoutguy-test://auth-callback#access_token=leak&refresh_token=x"), .failed)
        XCTAssertNil(parse("other://auth-callback?code=abcdefgh"))
        XCTAssertNil(parse("workoutguy-test://elsewhere?code=abcdefgh"))
        XCTAssertNil(parse("workoutguy-test://auth-callback/extra?code=abcdefgh"))
        XCTAssertNil(parse("workoutguy-test://auth-callback:123?code=abcdefgh"))
        XCTAssertNil(parse("workoutguy-test://other@auth-callback?code=abcdefgh"))
    }
}
