import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// What the Account tab says about refused changes and the last sync (#120).
/// Synthetic provider and record server, real SQLite.
final class RefusedChangeTests: XCTestCase {
    private struct IDs: IDSource { func nextID() -> String { UUID().uuidString.lowercased() } }
    private let clock = OSAllocatedUnfairLock(initialState: Int64(1_000))

    private func write() -> TrainingWrite { TrainingWrite(at: clock.withLock { $0 += 10; return $0 }, ids: IDs()) }

    private func server(refuseSettings: Bool = false) -> SyntheticAccountServer {
        var options = SyntheticAccountServer.Options()
        options.refuseSettings = refuseSettings
        return SyntheticAccountServer(options: options, now: { [clock] in clock.withLock { $0 } })
    }

    private func phone(_ remote: SyntheticAccountServer) throws -> (dir: URL, store: WorkoutStore, account: AccountService) {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        return (dir, store, service(store, remote, dir))
    }

    private func service(_ store: WorkoutStore, _ remote: SyntheticAccountServer, _ dir: URL) -> AccountService {
        AccountService(store: store, environment: .synthetic(remote, folder: dir), stamp: { [clock] in
            TrainingWrite(at: clock.withLock { $0 }, ids: IDs())
        })
    }

    @discardableResult
    private func signIn(_ account: AccountService, _ email: String) async throws -> ScopeToken {
        _ = await account.start(online: true)
        let sent = try await account.sendCode(to: email, captcha: nil)
        _ = try await account.verify(XCTUnwrap(sent.attempt).id, code: SyntheticAccountServer.code, captcha: nil)
        let ready = await account.sync(online: true)
        return try XCTUnwrap(ready.trainingScope)
    }

    func testRefusedChangeWording() {
        func text(_ kind: RecordKind, _ row: RecordValue, _ reason: String) -> String {
            RefusedChange(kind: kind, row: row, reason: reason).text
        }
        XCTAssertEqual(text(.programs, ["id": "p", "name": " Block 1 "], "too large"),
                       "The program “Block 1”: too large to save to the server")
        XCTAssertEqual(text(.days, ["id": "d", "name": ""], "only the trainer can change programs"),
                       "The day: only your trainer can change programs")
        XCTAssertEqual(text(.exerciseNotes, ["id": "n"], "only your client writes their workout notes"),
                       "A workout note: only your client can write their workout notes")
        XCTAssertEqual(text(.programs, ["id": "p", "name": "New"], "not allowed for this role"),
                       "The program “New”: you don’t have permission to change it in this space")
        XCTAssertEqual(text(.bodyEntries, ["id": "b", "date": "2026-12-03"], "invalid"),
                       "The weigh-in on 2026-12-03: the server can’t read it")
        XCTAssertEqual(text(.timers, ["id": "t", "name": "Bike", "deletedAt": 5], "invalid"),
                       "Deleting the timer “Bike”: the server can’t read it")
        XCTAssertEqual(text(.accountSettings, ["id": "s"], "something new"), "Your settings: the server can’t read it")
        for kind in RecordKind.allCases { XCTAssertFalse(RefusedChange.describe(kind, ["id": "x"]).isEmpty) }
    }

    /// Account records are listed, but never keep someone in a space.
    func testRefusedSettingIsListedAndDoesNotBlockASwitch() async throws {
        let remote = server(refuseSettings: true)
        let (_, _, account) = try phone(remote)
        let scope = try await signIn(account, "both@example.invalid")
        let edit = write()
        try await account.perform(in: scope) { try $0.setWorkoutListView(.combined, reviewing: $0.programLineup(), edit) }
        let after = await account.sync(online: true)
        XCTAssertEqual(after.refused, 1)
        XCTAssertEqual(after.refusedInSpace, 0)
        XCTAssertEqual(after.refusals.map(\.text), ["Your settings: the server can’t read it"])
        let switched = try await account.request(.switchSpace("space-both"), from: scope, online: true)
        XCTAssertEqual(switched.context?.space, "space-both")
        XCTAssertEqual(switched.refused, 1)
    }

    func testRefusedSpaceChangeBlocksASwitchUntilItIsEdited() async throws {
        let remote = server()
        let (_, store, account) = try phone(remote)
        let first = try await signIn(account, "both@example.invalid")
        let ready = try await account.request(.switchSpace("space-both"), from: first, online: true)
        let scope = try XCTUnwrap(ready.trainingScope)
        let program: RecordKey = "program-both"
        try await store.withWriter {
            try $0.execute("UPDATE records SET refused = 'too large' WHERE kind = 'programs' AND id = 'program-both'")
        }
        let blocked = await account.sync(online: true)
        XCTAssertEqual(blocked.refusedInSpace, 1)
        XCTAssertEqual(blocked.refusals.map(\.text), ["The program “Both plan”: too large to save to the server"])
        do {
            _ = try await account.request(.switchSpace("space-pat"), from: scope, online: true)
            XCTFail("The switch would lose the change")
        } catch { XCTAssertEqual(error as? AccountError, .unsentChanges) }
        let edit = write()
        try await account.perform(in: scope) { tx in
            let row = try XCTUnwrap(tx.liveRows(.programs, program: program).first)
            try tx.revise(.programs, row, edit) { $0["name"] = "Shorter" }
        }
        let sent = await account.sync(online: true)
        XCTAssertEqual(sent.refused, 0)
        XCTAssertTrue(sent.refusals.isEmpty)
        let moved = try await account.request(.switchSpace("space-pat"), from: scope, online: true)
        XCTAssertEqual(moved.context?.space, "space-pat")
    }

    /// 42501 refuses the push. The row it was about says so.
    func testRefusedForPermissionSaysSo() async throws {
        let (_, _, account) = try phone(server())
        let scope = try await signIn(account, "client@example.invalid")
        try await account.perform(in: scope) {
            _ = try $0.put(.programs, payload: #"{"id":"mine","name":"Mine","weeks":4,"isTemplate":false,"updatedAt":2000}"#)
        }
        let after = await account.sync(online: true)
        XCTAssertEqual(after.refusals.map(\.text), ["The program “Mine”: you don’t have permission to change it in this space"])
        XCTAssertEqual(after.refusals.first?.reason, .role)
    }

    /// The way out when a refused change can be neither edited nor deleted.
    func testSigningOutAndBackInDropsARefusedChange() async throws {
        let (_, _, account) = try phone(server())
        let scope = try await signIn(account, "client@example.invalid")
        try await account.perform(in: scope) {
            _ = try $0.put(.programs, payload: #"{"id":"mine","name":"Mine","weeks":4,"isTemplate":false,"updatedAt":2000}"#)
        }
        let refused = await account.sync(online: true)
        XCTAssertEqual(refused.refused, 1)
        do {
            _ = try await account.signOut(discardUnsent: false, online: true)
            XCTFail("Signing out must warn first")
        } catch { XCTAssertEqual(error as? AccountError, .unsentChanges) }
        let warned = await account.snapshot()
        XCTAssertEqual(warned.refused, 1)
        let out = try await account.signOut(discardUnsent: true, online: true)
        XCTAssertEqual(out.phase, .signedOut)

        let again = try await signIn(account, "client@example.invalid")
        let back = await account.snapshot()
        XCTAssertEqual(back.refused, 0)
        XCTAssertTrue(back.refusals.isEmpty)
        let programs = try await account.perform(in: again) {
            (try $0.record(.programs, id: "mine") == nil, try $0.record(.programs, id: "program-coach")?.deletedAt)
        }
        XCTAssertTrue(programs.0)
        XCTAssertNil(programs.1)
    }

    /// The server refuses a trainer's workout note in a client's space.
    func testImportIntoAClientsSpaceLeavesTheNotesOut() async throws {
        let file: RecordValue = [
            "format": "liftlog", "version": 1,
            "program": ["id": "p", "name": "Imported", "weeks": 1, "isTemplate": false, "createdAt": 1, "updatedAt": 1],
            "days": .array([["id": "d", "programId": "p", "name": "A", "type": "strength", "order": 0, "createdAt": 1, "updatedAt": 1]]),
            "exercises": .array([]), "setPlans": .array([]), "setLogs": .array([]),
            "exerciseNotes": .array([["id": "e:w1:note", "programId": "p", "exerciseId": "e", "week": 1,
                                      "text": "Knee hurt", "createdAt": 1, "updatedAt": 1]]),
            "noteReplies": .array([["id": "e:w1:reply", "programId": "p", "exerciseId": "e", "week": 1,
                                    "text": "Go lighter", "createdAt": 1, "updatedAt": 1]]),
        ]
        let parsed = try ProgramImport.parse(file), picked = try ProgramFile(file.jsonData())
        for (space, kept) in [("space-own", 1), ("space-coach", 0)] {
            let (_, _, account) = try phone(server())
            var scope = try await signIn(account, "coach@example.invalid")
            if scope.shown.id != space {
                let moved = try await account.request(.switchSpace(space), from: scope, online: true)
                scope = try XCTUnwrap(moved.trainingScope)
            }
            // The review says so before anything is imported.
            let review = try await account.perform(in: scope) { try $0.previewProgramImport(picked) }
            XCTAssertEqual(review.notesLeftOut, 1 - kept, space)
            XCTAssertEqual(picked.count - review.count, 2 - 2 * kept, space)
            let edit = write()
            let result = try await account.perform(in: scope) { tx in
                let left = tx.programFile(parsed).left
                let id = try tx.importProgram(parsed, edit)
                return (id: id, notes: left.notes, rows: left.rows, days: try tx.liveRows(.days, program: id).count,
                        kept: try tx.liveRows(.exerciseNotes, program: id).count, replies: try tx.liveRows(.noteReplies, program: id).count)
            }
            XCTAssertEqual(result.notes, 1 - kept, space)
            XCTAssertEqual(result.rows, 2 - 2 * kept, space)
            XCTAssertEqual(result.days, 1, space)
            XCTAssertEqual(result.kept, kept, space)
            XCTAssertEqual(result.replies, kept, space)
            let synced = await account.sync(online: true)
            XCTAssertEqual(synced.pending, 0, space)
            XCTAssertEqual(synced.refused, 0, space)
        }
    }

    func testRefusedListIsCappedButCounted() async throws {
        let (_, store, account) = try phone(server())
        let scope = try await signIn(account, "a@example.invalid")
        try await account.perform(in: scope) { tx in
            for n in 0..<25 {
                try tx.put(.timers, payload: #"{"id":"t\#(n)","name":"T\#(n)","timer":{},"updatedAt":\#(100 + n)}"#)
            }
        }
        try await store.withWriter { try $0.execute("UPDATE records SET pending = NULL, refused = 'invalid' WHERE kind = 'timers'") }
        let after = await account.syncIfPending(online: false)
        XCTAssertEqual(after.refused, 25)
        XCTAssertEqual(after.refusals.count, SyncBacklog.listed)
        XCTAssertEqual(after.refusals.first?.subject, "the timer “T24”")
    }

    // MARK: last sync

    func testLastSyncSurvivesRelaunchAndGoesAtSignOut() async throws {
        let remote = server()
        let (dir, store, account) = try phone(remote)
        let first = try await signIn(account, "both@example.invalid")
        clock.withLock { $0 = 5_000 }
        let synced = await account.sync(online: true)
        XCTAssertEqual(synced.lastSyncedAt, 5_000)

        // The server answers the sign-in check, but no sync finishes.
        clock.withLock { $0 = 9_000 }
        remote.expireRecords(true)
        let relaunched = service(try WorkoutStore(url: dir.appending(path: "w.sqlite")), remote, dir)
        let opened = await relaunched.start(online: true)
        XCTAssertEqual(opened.phase, .ready)
        XCTAssertEqual(opened.lastSyncedAt, 5_000)
        let failed = await relaunched.sync(online: true)
        XCTAssertNotEqual(failed.activity, .idle)
        XCTAssertEqual(failed.lastSyncedAt, 5_000)

        remote.expireRecords(false)
        let scope = try XCTUnwrap(failed.trainingScope)
        XCTAssertEqual(scope.shown.id, first.shown.id)
        clock.withLock { $0 = 12_000 }
        let other = try await relaunched.request(.switchSpace("space-both"), from: scope, online: true)
        XCTAssertEqual(other.lastSyncedAt, 12_000)
        let rows = try await store.withWriter { try $0.rows("SELECT synced_at FROM backup_times", []) { $0.integer(0) } }
        XCTAssertEqual(rows, [12_000])

        let out = try await relaunched.signOut(discardUnsent: false, online: true)
        XCTAssertNil(out.lastSyncedAt)
        let left = try await store.withWriter { try $0.integer("SELECT count(*) FROM backup_times WHERE synced_owner IS NOT NULL") }
        XCTAssertEqual(left, 0)
    }

    /// Saving the time must not look like an edit: every review on screen
    /// names the version, and a sync that changed nothing leaves it alone.
    func testSavingTheSyncTimeKeepsTheStoreVersion() async throws {
        let (_, store, account) = try phone(server())
        try await signIn(account, "a@example.invalid")
        _ = await account.sync(online: true)
        let version: StaticString = "SELECT version FROM shown_space"
        let before = try await store.withWriter { try $0.integer(version) }
        clock.withLock { $0 = 7_000 }
        let after = await account.sync(online: true)
        XCTAssertEqual(after.lastSyncedAt, 7_000)
        let now = try await store.withWriter { try $0.integer(version) }
        XCTAssertEqual(now, before)
    }

    /// The database on phones today, with training in it.
    func testUpgradeFromTwelveKeepsRowsAndRetriesAfterAFailure() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "w.sqlite")
        let db = try Database(url: url)
        for (index, migrate) in Database.migrations.prefix(12).enumerated() {
            try migrate(db, .local)
            try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
        }
        let tx = StoreCommand(db: db, space: .local, version: 1, loading: nil, receiving: nil)
        _ = try tx.createProgram(name: "Strength", weeks: 2, write())
        try tx.setActiveSession(Data("{}".utf8))
        let rows: StaticString = "SELECT count(*) FROM records WHERE pending IS NOT NULL"
        let before = try db.integer(rows)
        XCTAssertGreaterThan(before, 0)
        try db.execute("CREATE TABLE backup_times (collision INTEGER)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 12)
        try db.execute("DROP TABLE backup_times")
        let store = try WorkoutStore(url: url)
        let copy = try Database(url: url.appendingPathExtension("v12.recovery"), readOnly: true)
        XCTAssertEqual(try copy.integer(rows), before)
        let after = try await store.withWriter { db in
            (try db.integer("SELECT max(version) FROM migrations"), try db.integer(rows),
             try db.integer("SELECT count(*) FROM active_session"), try db.integer("SELECT count(*) FROM backup_times WHERE synced_at IS NOT NULL"))
        }
        XCTAssertEqual(after.0, 15)
        XCTAssertEqual(after.1, before)
        XCTAssertEqual(after.2, 1)
        XCTAssertEqual(after.3, 0)
    }
}
