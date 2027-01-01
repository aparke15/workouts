import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// Deleting the account from the iPhone, over the synthetic provider and
/// record server. Real SQLite and a file for the saved session, no network.
/// "Killed" means a new store and service over the same files.
final class AccountDeletionTests: XCTestCase {
    private struct IDs: IDSource {
        func nextID() -> String { UUID().uuidString }
    }

    private final class Phone {
        let folder: URL
        let remote: SyntheticAccountServer
        let vault: FlakyVault
        let transport: any SessionTransport
        private(set) var store: WorkoutStore
        private(set) var account: AccountService

        init(_ folder: URL, _ remote: SyntheticAccountServer, transport: (any SessionTransport)? = nil) throws {
            self.folder = folder
            self.remote = remote
            self.transport = transport ?? remote
            vault = FlakyVault(file: SyntheticFileVault(url: folder.appending(path: "session")))
            store = try WorkoutStore(url: folder.appending(path: "w.sqlite"))
            account = Self.service(store, self.transport, vault, remote)
        }

        private static func service(_ store: WorkoutStore, _ transport: any SessionTransport, _ vault: FlakyVault,
                                    _ remote: SyntheticAccountServer) -> AccountService {
            AccountService(store: store, environment: AccountEnvironment(
                remote: transport, vault: vault, captchaRequired: false, google: nil, now: remote.now),
                stamp: { TrainingWrite(at: remote.now(), ids: IDs()) })
        }

        func relaunch(online: Bool) async throws -> AccountSnapshot {
            store = try WorkoutStore(url: folder.appending(path: "w.sqlite"))
            account = Self.service(store, transport, vault, remote)
            return await account.start(online: online)
        }

        func signIn(_ email: String) async throws -> AccountSnapshot {
            let sent = try await account.sendCode(to: email, captcha: nil)
            return try await account.verify(XCTUnwrap(sent.attempt).id, code: SyntheticAccountServer.code, captcha: nil)
        }
    }

    private final class FlakyVault: SessionVault {
        let file: SyntheticFileVault
        let failRemove = OSAllocatedUnfairLock(initialState: false)
        init(file: SyntheticFileVault) { self.file = file }
        func load() throws -> Data? { try file.load() }
        func save(_ bytes: Data) throws { try file.save(bytes) }
        func remove() throws {
            if failRemove.withLock({ $0 }) { throw CocoaError(.fileWriteUnknown) }
            try file.remove()
        }
    }

    /// The synthetic server, or one with an older database.
    private final class Wrapped: SessionTransport {
        let server: SyntheticAccountServer
        let knowsDeleted: Bool
        init(_ server: SyntheticAccountServer, knowsDeleted: Bool = true) {
            self.server = server
            self.knowsDeleted = knowsDeleted
        }
        func sendCode(email: String, captcha: String?) async throws { try await server.sendCode(email: email, captcha: captcha) }
        func verify(email: String, code: String, captcha: String?) async throws -> SessionCredentials {
            try await server.verify(email: email, code: code, captcha: captcha)
        }
        func signIn(email: String, password: String, captcha: String?) async throws -> SessionCredentials {
            try await server.signIn(email: email, password: password, captcha: captcha)
        }
        func exchangeGoogle(code: String, verifier: String) async throws -> SessionCredentials {
            try await server.exchangeGoogle(code: code, verifier: verifier)
        }
        func resume(_ saved: SessionCredentials) async throws -> SessionCredentials { try await server.resume(saved) }
        func signOut(_ saved: SessionCredentials, instance: UUID) async throws { try await server.signOut(saved, instance: instance) }
        func prepare(_ binding: SyncBinding, access: String) async throws -> PreparedTransport {
            try await server.prepare(binding, access: access)
        }
        func account(_ request: AccountRequest, for binding: SyncBinding, access: String) async throws -> AccountReply {
            try await server.account(request, for: binding, access: access)
        }
        func accountDeleted(_ account: String) async throws -> Bool {
            guard knowsDeleted else { throw SessionError.unavailable }
            return try await server.accountDeleted(account)
        }
    }

    private let clock = OSAllocatedUnfairLock(initialState: Int64(1_000))

    private func server() -> SyntheticAccountServer {
        SyntheticAccountServer(now: { [clock] in clock.withLock { $0 } })
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Signed in with one edit that never reached the server.
    private func signedIn(_ email: String = "a@example.invalid", transport: ((SyntheticAccountServer) -> any SessionTransport)? = nil)
        async throws -> (Phone, ScopeToken) {
        let remote = server()
        let phone = try Phone(folder(), remote, transport: transport?(remote))
        _ = await phone.account.start(online: true)
        _ = try await phone.signIn(email)
        let ready = await phone.account.sync(online: true)
        let scope = try XCTUnwrap(ready.trainingScope)
        _ = try await phone.account.perform(in: scope) {
            try $0.put(.accountSettings, payload: #"{"id":"settings","unit":"kg","updatedAt":2000}"#)
            try $0.queueSuggestion(XCTUnwrap(LibrarySuggestion(name: "Synthetic twist", metric: "reps_only")))
        }
        return (phone, scope)
    }

    private func fails(_ expected: AccountError, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("unexpected success", line: line) }
        catch { XCTAssertEqual(error as? AccountError, expected, "\(error)", line: line) }
    }

    /// No row, session, decision or credential of the account, and the next
    /// person sees only their own programs.
    private func checkClear(_ phone: Phone, _ snapshot: AccountSnapshot, deleted: Bool = true, line: UInt = #line) async throws {
        XCTAssertEqual(snapshot.phase, .signedOut, line: line)
        XCTAssertEqual(snapshot.accountDeleted, deleted, line: line)
        XCTAssertNil(snapshot.context, line: line)
        XCTAssertNil(try phone.vault.load(), line: line)
        let shown = try await phone.store.shownSpace()
        XCTAssertEqual(shown.owner, .anonymous, line: line)
        try await phone.store.withWriter { db in
            let left: [StaticString] = [
                "SELECT count(*) FROM records WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM cursors WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM undo WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM active_session WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM loading WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM staged WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM standalone_runs WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM workout_swap_slots WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM sync_returned_plans WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM sync_regeneration WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM sync_swapped_plans WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM restored_goals WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM restored_programs WHERE owner <> 'anonymous'",
                "SELECT count(*) FROM shared_library",
            ]
            for sql in left { XCTAssertEqual(try db.integer(sql), 0, "\(sql)", line: line) }
            XCTAssertEqual(try db.integer("SELECT count(*) FROM account_session"), 0, line: line)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM lifecycle_pending"), 0, line: line)
        }
        phone.remote.setOnline(true)
        _ = try await phone.signIn("b@example.invalid")
        let next = await phone.account.sync(online: true)
        XCTAssertFalse(next.accountDeleted, line: line)
        let (own, old, unit) = try await phone.account.perform(in: XCTUnwrap(next.trainingScope)) {
            (try $0.record(.programs, id: "program-b") != nil, try $0.record(.programs, id: "program-a") != nil,
             try $0.record(.accountSettings, id: "settings") != nil)
        }
        XCTAssertTrue(own, line: line)
        XCTAssertFalse(old || unit, line: line)
    }

    private func deletions(_ phone: Phone) -> Int { phone.remote.events.filter { $0 == "deleteAccount" }.count }

    func testAccountDeletionReviewsThenClearsThePhone() async throws {
        let (phone, scope) = try await signedIn()
        let review = try await phone.account.reviewDeletion(from: scope, online: true)
        XCTAssertEqual(review.clients, [])
        XCTAssertEqual(review.losses, AccountLosses(changes: 1, activeWorkout: false))
        XCTAssertEqual(deletions(phone), 0, "a review changes nothing")
        let gone = try await phone.account.deleteAccount(from: scope, online: true)
        XCTAssertEqual(deletions(phone), 1)
        await fails(.scopeChanged) { _ = try await phone.account.perform(in: scope) { try $0.record(.programs, id: "program-a") } }
        try await checkClear(phone, gone)
        // The address is free again, and starts from nothing.
        _ = try await phone.account.signOut(discardUnsent: true, online: true)
        let again = try await phone.signIn("a@example.invalid")
        XCTAssertEqual(again.context?.account, "synthetic-a-again1")
        let empty = await phone.account.sync(online: true)
        XCTAssertEqual(empty.context?.spaces, [])
    }

    func testAccountDeletionNamesTheClientSpacesThatGoWithIt() async throws {
        let (phone, scope) = try await signedIn("both@example.invalid")
        let review = try await phone.account.reviewDeletion(from: scope, online: true)
        XCTAssertEqual(review.clients.map(\.name), ["Lee"], "never a trainer's space they follow")
    }

    func testAccountDeletionNeedsAConnectionAndTheCurrentScope() async throws {
        let (phone, scope) = try await signedIn()
        await fails(.offline) { _ = try await phone.account.reviewDeletion(from: scope, online: false) }
        await fails(.offline) { _ = try await phone.account.deleteAccount(from: scope, online: false) }
        phone.remote.setOnline(false)
        await fails(.offline) { _ = try await phone.account.reviewDeletion(from: scope, online: true) }
        phone.remote.setOnline(true)
        _ = try await phone.account.signOut(discardUnsent: true, online: true)
        await fails(.scopeChanged) { _ = try await phone.account.deleteAccount(from: scope, online: true) }
        XCTAssertEqual(deletions(phone), 0)
    }

    func testAccountDeletionWorksBeforeAnySpaceExists() async throws {
        let phone = try Phone(folder(), server())
        _ = await phone.account.start(online: true)
        _ = try await phone.signIn("newcomer@example.invalid")
        let ready = await phone.account.sync(online: true)
        let scope = try XCTUnwrap(ready.context?.scope)
        XCTAssertFalse(scope.hasSpace)
        let gone = try await phone.account.deleteAccount(from: scope, online: true)
        try await checkClear(phone, gone)
    }

    func testAccountDeletionRefusedKeepsEverything() async throws {
        let (phone, scope) = try await signedIn()
        phone.remote.failNextDeletion(.refuse)
        await fails(.deletionRefused) { _ = try await phone.account.deleteAccount(from: scope, online: true) }
        let open = await phone.account.snapshot()
        XCTAssertEqual(open.phase, .ready)
        XCTAssertFalse(open.accountDeleted)
        XCTAssertEqual(open.pending, 1, "the unsent edit is still here")
        let waiting = try await phone.account.perform(in: XCTUnwrap(open.trainingScope)) { try $0.waitingSuggestions() }
        XCTAssertEqual(waiting.count, 1, "and so is the suggestion")
        let again = try await phone.account.deleteAccount(from: XCTUnwrap(open.trainingScope), online: true)
        try await checkClear(phone, again)
    }

    /// A reply can be lost after the server deleted the account, or the
    /// request may never have arrived. The app closes, and opens hours later.
    func testAccountDeletionSurvivesALostReplyRelaunchAndExpiry() async throws {
        for fault in [SyntheticAccountServer.DeletionFault.loseReply, .loseRequest] {
            for later in [Int64(0), 7_200_000] {
                let (phone, scope) = try await signedIn()
                phone.remote.failNextDeletion(fault)
                // Go offline right after the request, so the phone can't ask.
                phone.remote.goOfflineAfterDeletion()
                let waiting = try await phone.account.deleteAccount(from: scope, online: true)
                XCTAssertEqual(waiting.phase, .deleting(.waiting))
                XCTAssertNil(waiting.trainingScope)
                XCTAssertNil(waiting.context)
                await fails(.scopeChanged) { _ = try await phone.account.perform(in: scope) { try $0.record(.programs, id: "program-a") } }
                let closed = try await phone.relaunch(online: false)
                XCTAssertEqual(closed.phase, .deleting(.waiting))
                XCTAssertNil(closed.context)
                clock.withLock { $0 += later }
                phone.remote.setOnline(true)
                let gone = await phone.account.sync(online: true)
                XCTAssertEqual(deletions(phone), fault == .loseReply ? 1 : 2, "\(fault) \(later)")
                try await checkClear(phone, gone)
            }
        }
    }

    func testAccountDeletionSettlesALostReplyAtOnceWhenStillOnline() async throws {
        let (phone, scope) = try await signedIn()
        phone.remote.failNextDeletion(.loseReply)
        let gone = try await phone.account.deleteAccount(from: scope, online: true)
        try await checkClear(phone, gone)
    }

    /// The request never arrived and the session ended meanwhile, so only
    /// the owner can finish it. Nobody else can sign in over it.
    func testAccountDeletionFinishesWhenTheOwnerSignsInAgain() async throws {
        let (phone, scope) = try await signedIn()
        phone.remote.failNextDeletion(.loseRequest)
        phone.remote.goOfflineAfterDeletion()
        _ = try await phone.account.deleteAccount(from: scope, online: true)
        phone.remote.revokeSessions()
        phone.remote.setOnline(true)
        let ended = await phone.account.sync(online: true)
        XCTAssertEqual(ended.phase, .deleting(.signIn))
        XCTAssertTrue(ended.canRemoveAccountData)
        await fails(.otherAccount) { _ = try await phone.signIn("b@example.invalid") }
        let sent = try await phone.account.sendCode(to: "a@example.invalid", captcha: nil)
        // A foreground sync must not end the sign-in that waits for its code.
        let kept = await phone.account.sync(online: true)
        XCTAssertEqual(kept.attempt, sent.attempt)
        let gone = try await phone.account.verify(XCTUnwrap(sent.attempt).id, code: SyntheticAccountServer.code, captcha: nil)
        XCTAssertEqual(deletions(phone), 2)
        try await checkClear(phone, gone)
    }

    func testAccountDeletionFinishesWhenTheOwnerSignsInWithAPassword() async throws {
        let (phone, scope) = try await signedIn("client@example.invalid")
        phone.remote.failNextDeletion(.loseRequest)
        phone.remote.goOfflineAfterDeletion()
        _ = try await phone.account.deleteAccount(from: scope, online: true)
        phone.remote.revokeSessions()
        phone.remote.setOnline(true)
        let ended = await phone.account.sync(online: true)
        XCTAssertEqual(ended.phase, .deleting(.signIn))
        let password = SyntheticAccountServer.password
        await fails(.otherAccount) {
            _ = try await phone.account.signIn(email: "coach@example.invalid", password: password, captcha: nil)
        }
        let gone = try await phone.account.signIn(email: "client@example.invalid", password: password, captcha: nil)
        XCTAssertEqual(deletions(phone), 2)
        try await checkClear(phone, gone)
    }

    /// A database without account_deleted can't confirm a lost reply. The
    /// phone stays closed and offers the way out, and never claims success.
    func testAccountDeletionWithoutTheServerCheckStaysClosedUntilRemoved() async throws {
        let (phone, scope) = try await signedIn(transport: { Wrapped($0, knowsDeleted: false) })
        phone.remote.failNextDeletion(.loseReply)
        let unsure = try await phone.account.deleteAccount(from: scope, online: true)
        XCTAssertEqual(unsure.phase, .deleting(.signIn))
        let relaunched = try await phone.relaunch(online: true)
        XCTAssertEqual(relaunched.phase, .deleting(.signIn))
        XCTAssertNil(relaunched.context)
        let removed = try await phone.account.removeAccountData(online: true)
        try await checkClear(phone, removed, deleted: false)
    }

    /// Accepted, but the phone couldn't clean up before it was closed.
    func testAccountDeletionFinishesInterruptedCleanupOffline() async throws {
        for keychain in [true, false] {
            let (phone, scope) = try await signedIn()
            if keychain { phone.vault.failRemove.withLock { $0 = true } } else {
                try await phone.store.withWriter { db in
                    try db.execute("""
                        CREATE TEMP TRIGGER interrupted BEFORE DELETE ON records
                        BEGIN SELECT RAISE(ABORT, 'interrupted'); END
                        """)
                }
            }
            let closed = try await phone.account.deleteAccount(from: scope, online: true)
            XCTAssertEqual(closed.phase, .deleting(.waiting))
            XCTAssertNil(closed.context)
            phone.vault.failRemove.withLock { $0 = false }
            phone.remote.setOnline(false)
            let gone = try await phone.relaunch(online: false)
            XCTAssertEqual(deletions(phone), 1)
            try await checkClear(phone, gone)
        }
    }

    /// Another device deleted the account. An open app and one that was
    /// closed both lock, say why, and leave the unsent edit until asked.
    func testAccountDeletedElsewhereClosesThePhoneAndOffersCleanup() async throws {
        for relaunch in [false, true] {
            let (phone, scope) = try await signedIn()
            phone.remote.deleteAccount("a@example.invalid")
            // A relaunch opens what's on the phone first. The sync after it asks.
            if relaunch { _ = try await phone.relaunch(online: true) }
            let locked = await phone.account.sync(online: true)
            XCTAssertEqual(locked.phase, .locked(.deleted))
            XCTAssertNil(locked.context)
            let current = await phone.account.isCurrent(scope)
            XCTAssertFalse(current)
            XCTAssertTrue(locked.canRemoveAccountData)
            let losses = try await phone.account.accountLosses()
            XCTAssertEqual(losses.changes, 1)
            let still = await phone.account.sync(online: true)
            XCTAssertEqual(still.phase, .locked(.deleted))
            let removed = try await phone.account.removeAccountData(online: true)
            try await checkClear(phone, removed, deleted: false)
        }
    }

    /// No space to lose, so only asking about the account shows it is gone.
    func testAccountDeletedElsewhereBeforeAnySpaceExists() async throws {
        let phone = try Phone(folder(), server())
        _ = await phone.account.start(online: true)
        _ = try await phone.signIn("newcomer@example.invalid")
        _ = await phone.account.sync(online: true)
        phone.remote.deleteAccount("newcomer@example.invalid")
        let locked = await phone.account.sync(online: true)
        XCTAssertEqual(locked.phase, .locked(.deleted))
        let removed = try await phone.account.removeAccountData(online: true)
        try await checkClear(phone, removed, deleted: false)
    }

    func testAccountRevokedSessionIsNotMistakenForADeletedAccount() async throws {
        let (phone, _) = try await signedIn()
        phone.remote.revokeSessions()
        for _ in 0..<2 {
            let locked = await phone.account.sync(online: true)
            XCTAssertEqual(locked.phase, .locked(.signInAgain))
        }
    }
}
