import CryptoKit
import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

private final class SyntheticVault: SessionVault {
    struct State: Sendable {
        var data: Data?
        var failSave = false
        var failRemove = false
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    func load() -> Data? { state.withLock { $0.data } }
    func save(_ bytes: Data) throws {
        try state.withLock {
            if $0.failSave { throw Interrupted.offline }
            $0.data = bytes
        }
    }
    func remove() throws {
        try state.withLock {
            if $0.failRemove { throw Interrupted.offline }
            $0.data = nil
        }
    }
}

/// Two one-shot streams let the test interrupt a reply without sleeps.
private final class SuspendedReply: Sendable {
    let arrived = AsyncStream<Void>.makeStream()
    let released = AsyncStream<Void>.makeStream()
    func hold() async {
        arrived.continuation.yield()
        for await _ in released.stream { break }
    }
    func wait() async { for await _ in arrived.stream { break } }
    func resume() { released.continuation.yield() }
}

private final class SyntheticAuth: SessionTransport {
    enum Event: String, Sendable { case send, verify, google, resume, signOut, membership, records }
    struct State: Sendable {
        var events = [Event]()
        var fault: (Event, SessionError)?
        var pause: (Event, SuspendedReply)?
        var owner = "sam"
        var expires: Int64 = 200
        var spaces = [Membership("personal", .personal)]
        var captcha = false
        var pkce: String?
        var signOutIDs = [UUID]()
        var access: String?
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    let vault = SyntheticVault()
    let time = OSAllocatedUnfairLock(initialState: Int64(100))
    var events: [Event] { state.withLock { $0.events } }

    func open(_ store: WorkoutStore) async throws -> SessionCoordinator {
        try await SessionCoordinator(store: store, remote: self, vault: vault,
                                     captchaRequired: state.withLock { $0.captcha },
                                     now: { [time] in time.withLock { $0 } })
    }

    func pause(_ event: Event) -> SuspendedReply {
        let reply = SuspendedReply()
        state.withLock { $0.pause = (event, reply) }
        return reply
    }

    private func reply(_ event: Event) async throws {
        let (pause, fault) = state.withLock { current -> (SuspendedReply?, SessionError?) in
            current.events.append(event)
            let pause = current.pause?.0 == event ? current.pause?.1 : nil
            if pause != nil { current.pause = nil }
            let fault = current.fault?.0 == event ? current.fault?.1 : nil
            if fault != nil { current.fault = nil }
            return (pause, fault)
        }
        await pause?.hold()
        if let fault { throw fault }
    }

    private func issue() -> SessionCredentials {
        let access = UUID().uuidString
        return state.withLock {
            $0.access = access
            return SessionCredentials(account: $0.owner, access: access, refresh: UUID().uuidString, expiresAt: $0.expires)
        }
    }

    func sendCode(email: String, captcha: String?) async throws {
        XCTAssertTrue(email == "sample@example.invalid")
        XCTAssertTrue((captcha != nil) == state.withLock { $0.captcha })
        try await reply(.send)
    }

    func verify(email: String, code: String, captcha: String?) async throws -> SessionCredentials {
        XCTAssertTrue(email == "sample@example.invalid" && code == "000000")
        XCTAssertTrue((captcha != nil) == state.withLock { $0.captcha })
        try await reply(.verify)
        return issue()
    }

    func exchangeGoogle(code: String, verifier: String) async throws -> SessionCredentials {
        let hash = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertTrue(hash == state.withLock { $0.pkce })
        try await reply(.google)
        return issue()
    }

    func resume(_ saved: SessionCredentials) async throws -> SessionCredentials {
        XCTAssertFalse(saved.refresh.isEmpty)
        XCTAssertTrue(String(reflecting: saved) == "[private session]")
        try await reply(.resume)
        return issue()
    }

    func signOut(_ saved: SessionCredentials, instance: UUID) async throws {
        XCTAssertTrue(saved.account == "sam")
        state.withLock { $0.signOutIDs.append(instance) }
        try await reply(.signOut)
    }

    func prepare(_ binding: SyncBinding, access: String) async throws -> PreparedTransport {
        XCTAssertTrue(state.withLock { $0.access == access && binding.space.owner == .account($0.owner) })
        return PreparedTransport(binding: binding) { [self] request in
            switch request {
            case .membership:
                return { [self] in
                    try await reply(.membership)
                    return .membership(state.withLock { $0.spaces })
                }
            case .records:
                return { [self] in
                    try await reply(.records)
                    return .records(Data("[]".utf8))
                }
            case .depart:
                XCTFail("unexpected departure")
                throw Interrupted.unexpectedRequest
            }
        }
    }
}

// Run the coordinator against the same Security adapter used in the
// isolated Keychain test, with a synthetic identity and real SQLite.
func exerciseTemporaryVault(_ vault: KeychainSessionVault, url: URL) async throws {
    let remote = SyntheticAuth()
    func open() async throws -> SessionCoordinator {
        try await SessionCoordinator(store: WorkoutStore(url: url), remote: remote, vault: vault,
                                     captchaRequired: false, now: { 100 })
    }
    defer { try? vault.remove() }
    let first = try await open()
    try await first.login()
    try await first.writeSetting()
    let previous = try vault.load()
    XCTAssertNotNil(previous)
    let next = try await open()
    try await next.resume(online: true)
    XCTAssertTrue(try vault.load() != previous)
    let visible = try await next.hasSetting()
    XCTAssertTrue(visible)
    try await next.signOut(discardUnsent: true)
    XCTAssertNil(try vault.load())
}

// Logs contain only event labels, counts and cursors from synthetic stores.
private func trace(_ step: String, _ remote: SyntheticAuth, _ store: WorkoutStore, rows: Int64, pending: Int64) async throws {
    let (count, unsent, account, space) = try await store.withWriter { db in
        try (db.integer("SELECT count(*) FROM records"),
             db.integer("SELECT count(pending) FROM records"),
             db.integer("SELECT coalesce(max(revision), -1) FROM cursors WHERE record_set = 'account'"),
             db.integer("SELECT coalesce(max(revision), -1) FROM cursors WHERE record_set = 'space'"))
    }
    let events = remote.events.map(\.rawValue).joined(separator: " → ")
    print("S5 \(step) \(events) rows expected/actual \(rows)/\(count) pending \(pending)/\(unsent) cursors \(account),\(space)")
    XCTAssertEqual(count, rows)
    XCTAssertEqual(unsent, pending)
}

private let email = " sample@example.invalid "
private let settings = #"{"id":"settings","unit":"kg","updatedAt":1}"#

private extension SessionCoordinator {
    func login() async throws {
        let id = try await sendCode(to: email)
        try await verify(id, code: "000 000")
    }
    func writeSetting() async throws {
        _ = try await command { try $0.put(.accountSettings, payload: settings) }
    }
    func hasSetting() async throws -> Bool {
        try await command { try $0.record(.accountSettings, id: "settings") != nil }
    }
}

private func fails<E: Error & Equatable>(_ expected: E, _ body: () async throws -> Void,
                                        line: UInt = #line) async {
    do { try await body(); XCTFail("unexpected success", line: line) }
    catch { XCTAssertTrue(error as? E == expected, "unexpected error type or case \(type(of: error))", line: line) }
}

private func sqliteFailure(_ body: () async throws -> Void, line: UInt = #line) async {
    do { try await body(); XCTFail("unexpected success", line: line) }
    catch StoreError.sqlite {}
    catch { XCTFail("expected database failure", line: line) }
}

extension WorkoutStoreTests {
    func testSessionEmailRequiresFreshCaptchaForBothStepsAndRetry() async throws {
        let remote = SyntheticAuth()
        remote.state.withLock { $0.captcha = true }
        let client = try await remote.open(WorkoutStore(url: temporaryStoreURL()))
        await fails(SessionError.invalidEmail) { _ = try await client.sendCode(to: "invalid") }
        await fails(SessionError.captchaRequired) { _ = try await client.sendCode(to: email) }
        let challenge = UUID().uuidString
        let id = try await client.sendCode(to: email, captcha: challenge)
        await fails(SessionError.captchaRequired) { try await client.verify(id, code: "000000", captcha: challenge) }
        await fails(SessionError.captchaRequired) { try await client.verify(id, code: "000000") }
        await fails(SessionError.invalidCode) { try await client.verify(id, code: "00000a") }
        let second = UUID().uuidString
        remote.state.withLock { $0.fault = (.verify, .invalidCode) }
        await fails(SessionError.invalidCode) { try await client.verify(id, code: "000000", captcha: second) }
        await fails(SessionError.captchaRequired) { try await client.verify(id, code: "000000", captcha: second) }
        try await client.verify(id, code: "000 000", captcha: UUID().uuidString)
        await fails(SessionError.staleAttempt) { try await client.verify(id, code: "000000") }
        XCTAssertEqual(remote.events, [.send, .verify, .verify, .membership])
        let ready = try await client.status()
        XCTAssertEqual(ready, .ready)
        try await client.writeSetting()
    }

    func testSessionGoogleCancellationReplayAndSupersededCallbacks() async throws {
        let url = try temporaryStoreURL()
        let remote = SyntheticAuth()
        let client = try await remote.open(WorkoutStore(url: url))
        let cancelled = try await client.beginGoogle()
        do { try await client.finishGoogle(state: cancelled.state, code: nil); XCTFail("cancelled") }
        catch is CancellationError {}
        await fails(SessionError.staleAttempt) { try await client.finishGoogle(state: cancelled.state, code: "unused") }
        let old = try await client.beginGoogle()
        let next = try await client.beginGoogle()
        await fails(SessionError.staleAttempt) { try await client.finishGoogle(state: old.state, code: "unused") }
        remote.state.withLock { $0.pkce = next.challenge }
        let pause = remote.pause(.google)
        let task = Task { try await client.finishGoogle(state: next.state, code: UUID().uuidString) }
        await pause.wait()
        await fails(SessionError.staleAttempt) { try await client.finishGoogle(state: next.state, code: "unused") }
        await client.cancel(next.state)
        pause.resume()
        await fails(SessionError.staleAttempt) { try await task.value }
        XCTAssertNil(remote.vault.load())
        let last = try await client.beginGoogle()
        remote.state.withLock { $0.pkce = last.challenge }
        try await client.finishGoogle(state: last.state, code: UUID().uuidString)
        await fails(SessionError.staleAttempt) { try await client.finishGoogle(state: last.state, code: "unused") }
        let replacement = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.staleAttempt) { try await replacement.finishGoogle(state: last.state, code: "unused") }
        await fails(ReplicationError.invalidated) { try await client.writeSetting() }
        XCTAssertEqual(remote.events, [.google, .google, .membership])
    }

    func testSessionLateEmailCannotOverwriteReplacementOrRestoreAnonymousRows() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let first = try await remote.open(store)
        let pause = remote.pause(.verify)
        let task = Task { try await first.login() }
        await pause.wait()
        let successor = try await remote.open(WorkoutStore(url: url))
        try await successor.login()
        let saved = remote.vault.load()
        pause.resume()
        await fails(ReplicationError.invalidated) { try await task.value }
        XCTAssertTrue(remote.vault.load() == saved)
        try await successor.writeSetting()

        let anonymous = try WorkoutStore(url: temporaryStoreURL())
        try await anonymous.command(in: .local) { tx in
            try tx.put(.programs, payload: #"{"id":"local","name":"A","weeks":1,"isTemplate":false,"updatedAt":1}"#)
        }
        let another = SyntheticAuth()
        let denied = try await another.open(anonymous)
        await fails(LifecycleError.incompatibleRestore) { try await denied.login() }
        XCTAssertNil(another.vault.load())
        let kept = try await anonymous.command(in: .local) { try $0.record(.programs, id: "local") != nil }
        XCTAssertTrue(kept)
    }

    func testSessionOfflineRelaunchExpiryAndRefreshRequireMembershipBeforeAccess() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let first = try await remote.open(store)
        try await first.login()
        try await first.writeSetting()
        let scope = try await store.shownSpace()
        let reopened = try WorkoutStore(url: url)
        await fails(ReplicationError.invalidated) { _ = try await reopened.command(in: scope) { _ in } }
        await fails(ReplicationError.invalidated) { _ = try await reopened.bindSync(account: "sam", in: scope) }
        await fails(ReplicationError.invalidated) { _ = try await reopened.switchShownSpace(owner: .anonymous, id: "local") }
        let next = try await remote.open(reopened)
        await fails(SessionError.offline) { try await next.resume(online: false) }
        await fails(SessionError.locked) { _ = try await next.hasSetting() }
        XCTAssertEqual(remote.events, [.send, .verify, .membership])
        let pause = remote.pause(.membership)
        let task = Task { try await next.resume(online: true) }
        await pause.wait()
        await fails(SessionError.locked) { try await next.writeSetting() }
        pause.resume()
        try await task.value
        let visible = try await next.hasSetting()
        XCTAssertTrue(visible)
        let push = remote.pause(.records)
        let round = Task { try await next.sync { stamp() } }
        await push.wait()
        remote.time.withLock { $0 = 200 }
        push.resume()
        await fails(ReplicationError.invalidated) { try await round.value }
        await fails(SessionError.expired) { _ = try await next.hasSetting() }
        remote.time.withLock { $0 = 199 }
        await fails(SessionError.expired) { _ = try await next.hasSetting() }
        remote.state.withLock { $0.expires = 300 }
        try await next.resume(online: true)
        try await trace("expired reply", remote, store, rows: 1, pending: 1)
        let pending = try await next.command { try $0.record(.accountSettings, id: "settings")?.pending != nil }
        XCTAssertTrue(pending)
        try await next.sync { stamp() }
        let settled = try await next.command { try $0.record(.accountSettings, id: "settings")?.pending == nil }
        XCTAssertTrue(settled)
        try await trace("refresh and retry", remote, store, rows: 1, pending: 0)
    }

    func testSessionPendingSignOutLostAckRetryAndCleanupAfterCrash() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let first = try await remote.open(store)
        try await first.login()
        try await first.writeSetting()
        await fails(LifecycleError.unsentChanges) { try await first.signOut() }
        let before = try await first.hasSetting()
        XCTAssertTrue(before)
        remote.state.withLock { $0.fault = (.signOut, .offline) }
        await fails(SessionError.offline) { try await first.signOut(discardUnsent: true) }
        await fails(SessionError.locked) { _ = try await first.hasSetting() }
        let scope = try await store.shownSpace()
        let reopened = try WorkoutStore(url: url)
        let retry = try await remote.open(reopened)
        let phase = try await retry.status()
        XCTAssertEqual(phase, .pendingSignOut)
        await fails(SessionError.pendingSignOut) { try await retry.resume(online: false) }
        await fails(SessionError.pendingSignOut) { _ = try await retry.beginGoogle() }
        await fails(ReplicationError.invalidated) { _ = try await reopened.command(in: scope) { _ in } }
        try await reopened.withWriter { db in
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE pending IS NOT NULL"), 1)
            try db.execute("""
                CREATE TEMP TRIGGER fail_wipe BEFORE DELETE ON records BEGIN SELECT RAISE(ABORT, 'test'); END
                """)
        }
        await sqliteFailure { try await retry.resume(online: true) }
        try await trace("wipe rolled back", remote, store, rows: 1, pending: 1)
        let ids = remote.state.withLock { $0.signOutIDs }
        XCTAssertEqual(ids.count, 2)
        XCTAssertTrue(ids.first == ids.last)
        XCTAssertNil(remote.vault.load())
        let final = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.locked) { _ = try await final.hasSetting() }
        try await final.resume(online: false)
        let anonymous = try await store.shownSpace()
        XCTAssertEqual(anonymous.owner, .anonymous)
        XCTAssertGreaterThan(anonymous.generation, scope.generation)
        try await store.withWriter { db in
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 0)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM account_session"), 0)
        }
        XCTAssertEqual(remote.events, [.send, .verify, .membership, .signOut, .signOut])
        remote.state.withLock { $0.owner = "other" }
        try await final.login()
        let inherited = try await final.hasSetting()
        XCTAssertFalse(inherited)
        try await trace("cleanup retry and account change", remote, store, rows: 0, pending: 0)
    }

    func testSessionVaultFailureAndPendingMarkerRollbackNeverDispatchEarly() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let first = try await remote.open(store)
        remote.vault.state.withLock { $0.failSave = true }
        await fails(SessionError.storage) { try await first.login() }
        let initial = try await store.shownSpace()
        XCTAssertEqual(initial, .local)
        remote.vault.state.withLock { $0.failSave = false }
        try await first.login()
        try await store.withWriter {
            try $0.execute("""
                CREATE TEMP TRIGGER fail_lock BEFORE UPDATE OF phase ON account_session
                WHEN NEW.phase = 'signOut' BEGIN SELECT RAISE(ABORT, 'test'); END
                """)
        }
        await sqliteFailure { try await first.signOut() }
        XCTAssertFalse(remote.events.contains(.signOut))
        try await store.withWriter { try $0.execute("DROP TRIGGER fail_lock") }
        remote.vault.state.withLock { $0.failRemove = true }
        await fails(SessionError.storage) { try await first.signOut() }
        let retry = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.locked) { try await retry.writeSetting() }
        remote.vault.state.withLock { $0.failRemove = false }
        try await retry.retrySignOut()
        XCTAssertNil(remote.vault.load())
        XCTAssertEqual(remote.events.filter { $0 == .signOut }.count, 1)
    }

    func testSessionAuthorizationLossDeniesCurrentGrantButStaleFailureCannotRevokeSuccessor() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let first = try await remote.open(store)
        try await first.login()
        try await first.writeSetting()
        remote.state.withLock { $0.fault = (.records, .unauthorized) }
        let pause = remote.pause(.records)
        let task = Task { try await first.sync { stamp() } }
        await pause.wait()
        let replacement = try await remote.open(WorkoutStore(url: url))
        try await replacement.resume(online: true)
        let saved = remote.vault.load()
        pause.resume()
        await fails(ReplicationError.invalidated) { try await task.value }
        XCTAssertTrue(remote.vault.load() == saved)
        let visible = try await replacement.hasSetting()
        XCTAssertTrue(visible)
        remote.state.withLock { $0.fault = (.membership, .unauthorized) }
        remote.vault.state.withLock { $0.failRemove = true }
        await fails(SessionError.storage) { try await replacement.sync { stamp() } }
        await fails(SessionError.locked) { try await replacement.writeSetting() }
        let denied = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.locked) { try await denied.resume(online: true) }
        remote.state.withLock { $0.owner = "other" }
        await fails(ReplicationError.invalidated) { try await denied.login() }
        remote.state.withLock { $0.owner = "sam" }
        try await denied.login()
        let preserved = try await denied.hasSetting()
        XCTAssertTrue(preserved)
    }

    func testSessionMembershipLossAndRestoredGoalGates() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let first = try await remote.open(store)
        try await first.login()
        let personal = try await first.switchTo("personal")
        await fails(ReplicationError.invalidated) { try await first.writeSetting() }
        let next = try await remote.open(WorkoutStore(url: url))
        try await next.resume(online: true)
        try await next.sync { stamp() }
        try await next.writeSetting()
        _ = try await next.command { tx in
            try tx.put(.programs, payload: #"{"id":"p","name":"A","weeks":1,"isTemplate":false,"updatedAt":1}"#)
        }
        remote.state.withLock { $0.spaces = [] }
        let check = try await remote.open(WorkoutStore(url: url))
        let pause = remote.pause(.membership)
        let validation = Task { try await check.resume(online: true) }
        await pause.wait()
        remote.time.withLock { $0 = 200 }
        pause.resume()
        await fails(LifecycleError.denied) { try await validation.value }
        let changed = try await store.shownSpace()
        XCTAssertEqual(changed.id, ShownSpace.local.id)
        XCTAssertGreaterThan(changed.generation, personal.generation)
        try await store.withWriter { db in
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE record_set = 'space'"), 0)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE record_set = 'account'"), 1)
        }

        let legacy = try WorkoutStore(url: temporaryStoreURL(), initialSpace: home)
        try await legacy.withWriter { db in
            try db.execute("INSERT INTO restored_programs VALUES (?, ?)", home.bindings)
        }
        let gated = SyntheticAuth()
        let blocked = try await gated.open(legacy)
        await fails(LifecycleError.incompatibleRestore) { try await blocked.login() }
        XCTAssertFalse(gated.events.contains(.membership))
        await fails(SessionError.locked) { _ = try await blocked.hasSetting() }
    }

    func testSessionCancelledGoogleDuringMembershipRequiresFreshLogin() async throws {
        let url = try temporaryStoreURL()
        let remote = SyntheticAuth()
        let client = try await remote.open(WorkoutStore(url: url))
        let login = try await client.beginGoogle()
        remote.state.withLock { $0.pkce = login.challenge }
        let pause = remote.pause(.membership)
        let result = Task { try await client.finishGoogle(state: login.state, code: UUID().uuidString) }
        await pause.wait()
        await client.cancel(login.state)
        pause.resume()
        await fails(SessionError.staleAttempt) { try await result.value }
        XCTAssertNil(remote.vault.load())
        let reopened = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.locked) { try await reopened.resume(online: true) }
        try await reopened.login()
        try await reopened.writeSetting()
    }

    func testSessionMismatchedCredentialsAndChangedOwnerCannotRecoverPreviousData() async throws {
        let url = try temporaryStoreURL()
        let remote = SyntheticAuth()
        let first = try await remote.open(WorkoutStore(url: url))
        try await first.login()
        try await first.writeSetting()
        let saved = try XCTUnwrap(remote.vault.load())
        let other = SyntheticAuth()
        try await other.open(WorkoutStore(url: temporaryStoreURL())).login()
        let different = try XCTUnwrap(other.vault.load())
        let next = try await remote.open(WorkoutStore(url: url))
        for replacement in [nil, Data(), different] {
            remote.vault.state.withLock { $0.data = replacement }
            await fails(SessionError.storage) { try await next.resume(online: true) }
            await fails(SessionError.locked) { _ = try await next.hasSetting() }
        }
        XCTAssertFalse(remote.events.contains(.resume))
        remote.vault.state.withLock { $0.data = saved }
        remote.state.withLock { $0.owner = "someone-else" }
        await fails(SessionError.unauthorized) { try await next.resume(online: true) }
        XCTAssertNil(remote.vault.load())
        await fails(SessionError.locked) { _ = try await next.hasSetting() }
        XCTAssertEqual(remote.events.last, .resume)
    }

    func testSessionCrashBeforeSignOutReplyAndLateDenialCannotClearSuccessor() async throws {
        let url = try temporaryStoreURL()
        let remote = SyntheticAuth()
        let old = try await remote.open(WorkoutStore(url: url))
        try await old.login()
        let loss = try await old.authorizationLossHandler()
        let pause = remote.pause(.signOut)
        let pending = Task { try await old.signOut() }
        await pause.wait()
        let retry = try await remote.open(WorkoutStore(url: url))
        try await retry.retrySignOut()
        remote.state.withLock { $0.owner = "other" }
        try await retry.login()
        try await retry.writeSetting()
        let saved = remote.vault.load()
        pause.resume()
        await fails(ReplicationError.invalidated) { try await pending.value }
        await fails(ReplicationError.invalidated) { try await loss() }
        XCTAssertTrue(remote.vault.load() == saved)
        let retained = try await retry.hasSetting()
        XCTAssertTrue(retained)
    }

    func testSessionLossRemovesCredentialsEvenIfSQLiteDenialFails() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let old = try await remote.open(store)
        try await old.login()
        let loss = try await old.authorizationLossHandler()
        try await store.withWriter {
            try $0.execute("""
                CREATE TEMP TRIGGER deny_write BEFORE UPDATE OF phase ON account_session
                WHEN NEW.phase = 'denied' BEGIN SELECT RAISE(ABORT, 'test'); END
                """)
        }
        await sqliteFailure { try await loss() }
        await fails(SessionError.locked) { _ = try await old.hasSetting() }
        XCTAssertNil(remote.vault.load())
        let next = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.storage) { try await next.resume(online: true) }
        try await next.login()
        let currentLoss = try await next.authorizationLossHandler()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await currentLoss()
        }
        try await task.value
        let again = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.locked) { try await again.resume(online: true) }
    }

    func testSessionUpgradeFromTenRetainsRowsAndRequiresFreshOwner() async throws {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        for (index, migrate) in Database.migrations.prefix(10).enumerated() {
            try migrate(db, home)
            try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
        }
        try db.execute("""
            INSERT INTO records(owner, record_set, kind, id, payload, updated_at, pending)
            VALUES ('account:sam', 'account', 'accountSettings', 'settings', ?, 1, 1)
            """, [.text(settings)])
        try db.execute("CREATE TABLE account_session (sentinel TEXT)")
        XCTAssertThrowsError(try WorkoutStore(url: url))
        XCTAssertEqual(try db.integer("SELECT max(version) FROM migrations"), 10)
        XCTAssertEqual(try db.integer("SELECT count(*) FROM records WHERE pending = 1"), 1)
        try db.execute("DROP TABLE account_session")
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let coordinator = try await remote.open(store)
        await fails(SessionError.locked) { try await coordinator.resume(online: true) }
        try await coordinator.login()
        let preserved = try await coordinator.hasSetting()
        XCTAssertTrue(preserved)
    }
}
