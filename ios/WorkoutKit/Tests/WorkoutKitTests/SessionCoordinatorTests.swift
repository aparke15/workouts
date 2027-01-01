import CryptoKit
import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

private final class SyntheticVault: SessionVault {
    struct State: Sendable {
        var data: Data?
        var afterSave: (@Sendable () -> Void)?
        var failSave = false
        var failRemove = false
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    func load() -> Data? { state.withLock { $0.data } }
    func save(_ bytes: Data) throws {
        let hook = try state.withLock {
            if $0.failSave { throw Interrupted.offline }
            $0.data = bytes
            return $0.afterSave
        }
        hook?()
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
    enum Event: String, Sendable { case send, verify, google, resume, signOut, membership, records, departure }
    struct State: Sendable {
        var events = [Event]()
        var fault: (Event, SessionError)?
        var pause: (Event, SuspendedReply)?
        var owner = "sam"
        var expires: Int64 = 200
        var spaces = [Membership("personal", .personal)]
        var captcha = false
        var pkce: String?
        var departures = [PendingDeparture]()
        var accepted = true
        var signOutIDs = [UUID]()
        var access: String?
        /// Refuse any refresh token but the last one issued.
        var singleUse = false
        var refresh: String?
        var signedOut: String?
        /// Holds a renewal's reply after the server has used the old token.
        var delivery: SuspendedReply?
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

    func pauseDelivery() -> SuspendedReply {
        let reply = SuspendedReply()
        state.withLock { $0.delivery = reply }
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
        let access = UUID().uuidString, refresh = UUID().uuidString
        return state.withLock {
            $0.access = access
            $0.refresh = refresh
            return SessionCredentials(account: $0.owner, access: access, refresh: refresh, expiresAt: $0.expires)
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

    func signIn(email: String, password: String, captcha: String?) async throws -> SessionCredentials {
        XCTAssertTrue(email == "sample@example.invalid" && password == "password")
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
        guard state.withLock({ !$0.singleUse || $0.refresh == saved.refresh }) else { throw SessionError.unauthorized }
        let fresh = issue()
        let delivery = state.withLock { current in
            defer { current.delivery = nil }
            return current.delivery
        }
        await delivery?.hold()
        return fresh
    }

    func signOut(_ saved: SessionCredentials, instance: UUID) async throws {
        XCTAssertTrue(saved.account == "sam")
        state.withLock {
            $0.signOutIDs.append(instance)
            $0.signedOut = saved.refresh
        }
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
            case .depart(let decision):
                let accepted = state.withLock {
                    $0.departures.append(decision)
                    return $0.accepted
                }
                return { [self] in
                    try await reply(.departure)
                    return .decision(decision, accepted: accepted)
                }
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
            _ = try tx.put(.programs, payload: #"{"id":"local","name":"A","weeks":1,"isTemplate":false,"updatedAt":1}"#)
            try tx.setActiveSession(Data("{}".utf8))
        }
        let another = SyntheticAuth()
        let denied = try await another.open(anonymous)
        await fails(LifecycleError.activeWorkout) { try await denied.login() }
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
        let prior = remote.vault.load()
        remote.state.withLock { $0.fault = (.membership, .offline) }
        await fails(SessionError.offline) { try await next.resume(online: true) }
        XCTAssertTrue(remote.vault.load() != nil && remote.vault.load() != prior)
        await fails(SessionError.locked) { try await next.writeSetting() }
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
        await fails(SessionError.expired) { try await round.value }
        // Only requests stop. This app was validated, so its rows stay open.
        let afterExpiry = try await next.hasSetting()
        XCTAssertTrue(afterExpiry)
        remote.time.withLock { $0 = 199 }
        remote.state.withLock { $0.fault = (.resume, .offline) }
        await fails(SessionError.offline) { try await next.sync { stamp() } }
        let whileOffline = try await next.hasSetting()
        XCTAssertTrue(whileOffline)
        remote.state.withLock { $0.expires = 300 }
        let used = remote.vault.load()
        try await next.resume(online: true)
        XCTAssertTrue(remote.vault.load() != nil && remote.vault.load() != used)
        try await trace("expired reply", remote, store, rows: 1, pending: 1)
        let pending = try await next.command { try $0.record(.accountSettings, id: "settings")?.pending != nil }
        XCTAssertTrue(pending)
        try await next.sync { stamp() }
        let settled = try await next.command { try $0.record(.accountSettings, id: "settings")?.pending == nil }
        XCTAssertTrue(settled)
        try await trace("refresh and retry", remote, store, rows: 1, pending: 0)
    }

    /// A signed-in coordinator with one local edit and an expired access token.
    /// Refresh tokens are single use, as on the server.
    private func expired(_ store: WorkoutStore, _ remote: SyntheticAuth) async throws -> SessionCoordinator {
        remote.state.withLock { $0.singleUse = true }
        let client = try await remote.open(store)
        try await client.login()
        try await client.writeSetting()
        remote.time.withLock { $0 = 200 }
        remote.state.withLock { $0.expires = 300 }
        return client
    }

    private func renewals(_ remote: SyntheticAuth) -> Int { remote.events.filter { $0 == .resume }.count }

    func testSessionRenewalIsSharedAndOutlivesACancelledCaller() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let remote = SyntheticAuth()
        let client = try await expired(store, remote)
        let reply = remote.pause(.resume)
        let cancelled = Task { try await client.renew() }
        await reply.wait()
        let round = Task { try await client.sync { stamp() } }
        cancelled.cancel()
        // Local work carries on while the request is out.
        try await client.writeSetting()
        reply.resume()
        try await round.value
        XCTAssertEqual(renewals(remote), 1)
        let settled = try await client.command { try $0.record(.accountSettings, id: "settings")?.pending == nil }
        XCTAssertTrue(settled)
    }

    /// A space opened from the phone trusts the first renewal to say whose
    /// session it is.
    func testSessionRenewedAsAnotherAccountClosesASavedSpaceUnsent() async throws {
        let url = try temporaryStoreURL()
        let remote = SyntheticAuth()
        let first = try await remote.open(WorkoutStore(url: url))
        try await first.login()
        _ = try await first.switchTo("personal")
        let loaded = try await remote.open(WorkoutStore(url: url))
        try await loaded.resume(online: true)
        try await loaded.sync { stamp() }
        let store = try WorkoutStore(url: url)
        let saved = try await remote.open(store)
        let opened = try await saved.openSaved()
        XCTAssertTrue(opened)
        try await saved.writeSetting()
        remote.state.withLock { $0.owner = "lee" }
        let before = remote.events.count
        await fails(SessionError.unauthorized) { try await saved.sync { stamp() } }
        XCTAssertEqual(Array(remote.events[before...]), [.resume], "nothing is read or sent for the other account")
        XCTAssertNil(remote.vault.load())
        await fails(SessionError.locked) { _ = try await saved.hasSetting() }
        let kept = try await store.withWriter { db in
            (try db.integer("SELECT count(*) FROM account_session WHERE phase = 'denied'"),
             try db.integer("SELECT count(*) FROM records WHERE owner = 'account:sam' AND pending IS NOT NULL"))
        }
        XCTAssertEqual(kept.0, 1)
        XCTAssertEqual(kept.1, 1, "the edit waits for its owner")
        let next = try await remote.open(WorkoutStore(url: url))
        let reopened = try await next.openSaved()
        XCTAssertFalse(reopened)
    }

    func testSessionSignOutUsesTheTokenARunningRenewalLeaves() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let remote = SyntheticAuth()
        let client = try await expired(store, remote)
        let reply = remote.pauseDelivery()
        let renewal = Task { try await client.renew() }
        await reply.wait()
        let signOut = Task { try await client.signOut(discardUnsent: true) }
        reply.resume()
        try await signOut.value
        _ = try? await renewal.value
        XCTAssertTrue(remote.state.withLock { $0.signedOut != nil && $0.signedOut == $0.refresh })
        XCTAssertNil(remote.vault.load())
        let shown = try await store.shownSpace()
        XCTAssertEqual(shown.owner, .anonymous)
    }

    /// The switch began before expiry. The renewal began before the switch
    /// committed, so its token belongs to the session, not to the old grant.
    func testSessionSwitchDuringARenewalKeepsTheNewToken() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let remote = SyntheticAuth()
        remote.state.withLock { $0.singleUse = true }
        let client = try await remote.open(store)
        try await client.login()
        let membership = remote.pause(.membership)
        let move = Task { try await client.switchTo("personal") }
        await membership.wait()
        remote.time.withLock { $0 = 200 }
        remote.state.withLock { $0.expires = 300 }
        let reply = remote.pauseDelivery()
        let renewal = Task { try await client.renew() }
        await reply.wait()
        membership.resume()
        _ = try await move.value
        reply.resume()
        await fails(ReplicationError.invalidated) { try await renewal.value }
        let next = try await remote.open(store)
        try await next.resume(online: true)
        let shown = try await next.command { try $0.syncBacklog().shown }
        XCTAssertEqual(shown.id, "personal")
    }

    /// The same race through the service, which opens the next coordinator itself.
    func testSessionServiceSwitchWaitsForARunningRenewal() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let remote = SyntheticAuth()
        remote.state.withLock { $0.singleUse = true }
        let service = AccountService(store: store, environment: AccountEnvironment(
            remote: remote, vault: remote.vault, captchaRequired: false, google: nil,
            now: { [time = remote.time] in time.withLock { $0 } }), stamp: { stamp() })
        _ = await service.start(online: true)
        let sent = try await service.sendCode(to: email, captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        let ready = try await service.verify(attempt.id, code: "000000", captcha: nil)
        let scope = try XCTUnwrap(ready.context?.scope)
        let membership = remote.pause(.membership)
        let move = Task { try await service.request(.switchSpace("personal"), from: scope, online: true) }
        await membership.wait()
        remote.time.withLock { $0 = 200 }
        remote.state.withLock { $0.expires = 300 }
        let reply = remote.pauseDelivery()
        let feature = Task { try await service.scoped(ScopedRequest(operation: "test", body: Data()), in: scope) }
        await reply.wait()
        membership.resume()
        while try await store.shownSpace().id != "personal" { await Task.yield() }
        reply.resume()
        let moved = try await move.value
        XCTAssertEqual(moved.phase, .ready)
        XCTAssertEqual(moved.trainingScope?.shown.id, "personal")
        do { _ = try await feature.value; XCTFail("unexpected success") } catch {}
    }

    func testSessionLateRenewalCannotHarmASuccessor() async throws {
        // The successor renewed first, whether or not the server allows reuse.
        for singleUse in [true, false] {
            let store = try WorkoutStore(url: temporaryStoreURL())
            let remote = SyntheticAuth()
            let first = try await expired(store, remote)
            remote.state.withLock { $0.singleUse = singleUse }
            let reply = singleUse ? remote.pause(.resume) : remote.pauseDelivery()
            let renewal = Task { try await first.renew() }
            await reply.wait()
            let next = try await remote.open(store)
            try await next.resume(online: true)
            let saved = remote.vault.load()
            reply.resume()
            await fails(ReplicationError.invalidated) { try await renewal.value }
            XCTAssertTrue(remote.vault.load() == saved)
            let visible = try await next.hasSetting()
            XCTAssertTrue(visible)
        }
        // The successor has not renewed yet and needs the token that arrived.
        let store = try WorkoutStore(url: temporaryStoreURL())
        let remote = SyntheticAuth()
        let first = try await expired(store, remote)
        let reply = remote.pauseDelivery()
        let renewal = Task { try await first.renew() }
        await reply.wait()
        let next = try await remote.open(store)
        reply.resume()
        await fails(ReplicationError.invalidated) { try await renewal.value }
        await fails(ReplicationError.invalidated) { _ = try await first.hasSetting() }
        try await next.resume(online: true)
        let visible = try await next.hasSetting()
        XCTAssertTrue(visible)
    }

    func testSessionRevokedDuringARenewalStaysClosed() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let remote = SyntheticAuth()
        let client = try await expired(store, remote)
        let lost = try await client.authorizationLossHandler()
        let reply = remote.pauseDelivery()
        let renewal = Task { try await client.renew() }
        await reply.wait()
        try await lost()
        reply.resume()
        await fails(ReplicationError.invalidated) { try await renewal.value }
        XCTAssertNil(remote.vault.load())
        await fails(SessionError.locked) { _ = try await client.hasSetting() }
        // The same owner signs in again and finds the edit.
        try await client.login()
        let kept = try await client.hasSetting()
        XCTAssertTrue(kept)
    }

    /// The Keychain can refuse a write, for example while the phone is
    /// locked. The server has retired the old token by then.
    func testSessionFailedSaveKeepsTheRenewedToken() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let remote = SyntheticAuth()
        let client = try await expired(store, remote)
        remote.vault.state.withLock { $0.failSave = true }
        await fails(SessionError.storage) { try await client.sync { stamp() } }
        let open = try await client.hasSetting()
        XCTAssertTrue(open)
        remote.vault.state.withLock { $0.failSave = false }
        try await client.sync { stamp() }
        XCTAssertEqual(renewals(remote), 1)
        let next = try await remote.open(store)
        try await next.resume(online: true)
        // Unsaved again, then too old to use: it still renews and signs out.
        remote.time.withLock { $0 = 300 }
        remote.state.withLock { $0.expires = 400 }
        remote.vault.state.withLock { $0.failSave = true }
        await fails(SessionError.storage) { try await next.renew() }
        remote.time.withLock { $0 = 400 }
        remote.state.withLock { $0.expires = 500 }
        await fails(SessionError.storage) { try await next.renew() }
        try await next.signOut(discardUnsent: true)
        XCTAssertTrue(remote.state.withLock { $0.signedOut != nil && $0.signedOut == $0.refresh })
    }

    func testSessionLateRefusalOfAReplacedTokenKeepsTheGrant() async throws {
        for refusal in [SessionError.unauthorized, .expired] {
            let store = try WorkoutStore(url: temporaryStoreURL())
            let remote = SyntheticAuth()
            remote.state.withLock { $0.singleUse = true }
            let client = try await remote.open(store)
            try await client.login()
            try await client.writeSetting()
            remote.state.withLock { $0.fault = (.records, refusal) }
            let reply = remote.pause(.records)
            let round = Task { try await client.sync { stamp() } }
            await reply.wait()
            try await client.renew()
            reply.resume()
            await fails(SessionError.expired) { try await round.value }
            let visible = try await client.hasSetting()
            XCTAssertTrue(visible)
            try await client.sync { stamp() }
            XCTAssertEqual(renewals(remote), 1)
        }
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

    private func assertRemoved(_ store: WorkoutStore, _ remote: SyntheticAuth, line: UInt = #line) async throws {
        let shown = try await store.shownSpace()
        XCTAssertEqual(shown.owner, .anonymous, line: line)
        XCTAssertNil(remote.vault.load(), line: line)
        try await store.withWriter { db in
            XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 0, line: line)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM account_session"), 0, line: line)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM lifecycle_pending"), 0, line: line)
        }
    }

    /// The server account was deleted and made again: same email, new owner.
    func testSessionAbandonLetsAReplacedOwnerSignIn() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let remote = SyntheticAuth()
        let client = try await remote.open(store)
        try await client.login()
        try await client.writeSetting()
        await fails(SessionError.locked) { try await client.abandon(online: true) }
        let open = try await client.hasSetting()
        XCTAssertTrue(open, "an open session is never abandoned")
        remote.state.withLock { $0.fault = (.membership, .unauthorized) }
        await fails(SessionError.unauthorized) { try await client.sync { stamp() } }
        remote.state.withLock { $0.owner = "other" }
        await fails(ReplicationError.invalidated) { try await client.login() }
        let losses = try await client.losses()
        XCTAssertEqual(losses.changes, 1)
        XCTAssertFalse(losses.activeWorkout)
        try await client.abandon(online: false)
        try await assertRemoved(store, remote)
        XCTAssertFalse(remote.events.contains(.signOut))
        try await client.login()
        let inherited = try await client.hasSetting()
        XCTAssertFalse(inherited)
    }

    /// A device restore can lose the Keychain item a pending sign-out needs.
    func testSessionAbandonFinishesASignOutWithoutItsCredentials() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let first = try await remote.open(store)
        try await first.login()
        remote.state.withLock { $0.fault = (.signOut, .offline) }
        await fails(SessionError.offline) { try await first.signOut() }
        try remote.vault.remove()
        let reopened = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.storage) { try await reopened.resume(online: true) }
        await fails(SessionError.pendingSignOut) { _ = try await reopened.beginGoogle() }
        try await reopened.abandon(online: false)
        try await assertRemoved(store, remote)
        XCTAssertEqual(remote.events.filter { $0 == .signOut }.count, 1)
    }

    /// Ending the server session is best effort: its failure keeps nothing here.
    func testSessionAbandonTriesTheServerWhenItStillHasCredentials() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let remote = SyntheticAuth()
        let client = try await remote.open(store)
        try await client.login()
        remote.state.withLock { $0.fault = (.signOut, .offline) }
        await fails(SessionError.offline) { try await client.signOut() }
        remote.state.withLock { $0.fault = (.signOut, .unavailable) }
        try await client.abandon(online: true)
        try await assertRemoved(store, remote)
        XCTAssertEqual(remote.events.filter { $0 == .signOut }.count, 2)
    }

    func testSessionAbandonRetriesInterruptedUpgradeCopyCleanupOffline() async throws {
        let url = try temporaryStoreURL()
        let files = FileManager.default
        // A real v11 upgrade with an unsent account record and an active workout.
        do {
            let db = try Database(url: url)
            for (index, migrate) in Database.migrations.prefix(11).enumerated() {
                try migrate(db, home)
                try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
            }
            try db.execute("""
                INSERT INTO records(owner, record_set, kind, id, payload, updated_at, pending)
                VALUES ('account:sam', 'account', 'accountSettings', 'settings', ?, 1, 1)
                """, [.text(settings)])
            try db.execute("INSERT INTO active_session VALUES ('account:sam', 'personal', X'01')")
        }
        let store = try WorkoutStore(url: url)
        let copy = url.appendingPathExtension("v11.recovery")
        do {
            let db = try Database(url: copy, readOnly: true)
            XCTAssertEqual(try db.integer("SELECT count(pending) FROM records"), 1)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM active_session"), 1)
        }
        let partial = copy.appendingPathExtension("partial")
        try files.copyItem(at: copy, to: partial)
        let obstacle = URL(fileURLWithPath: partial.path + "-wal")
        try files.createDirectory(at: obstacle, withIntermediateDirectories: false)
        let marker = obstacle.appending(path: "keep")
        try Data([1]).write(to: marker)
        let remote = SyntheticAuth()
        let first = try await remote.open(store)
        do { try await first.abandon(online: false); XCTFail("incomplete cleanup") }
        catch is POSIXError {}
        XCTAssertEqual(try Data(contentsOf: marker), Data([1]), "never remove a directory recursively")
        XCTAssertFalse(files.fileExists(atPath: copy.path))
        XCTAssertFalse(files.fileExists(atPath: partial.path))
        try await store.withWriter { db in
            XCTAssertEqual(try db.integer("SELECT count(*) FROM account_session WHERE phase = 'clearing'"), 1)
            XCTAssertEqual(try db.integer("SELECT count(pending) FROM records"), 1)
            XCTAssertEqual(try db.integer("SELECT count(*) FROM active_session"), 1)
        }
        try files.removeItem(at: marker)
        try files.removeItem(at: obstacle)
        try Data([2]).write(to: obstacle)
        let retry = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.pendingSignOut) { try await retry.login() }
        try await retry.resume(online: false)
        try await assertRemoved(store, remote)
        XCTAssertFalse(files.fileExists(atPath: obstacle.path))
        try await store.withWriter {
            XCTAssertEqual(try $0.integer("SELECT count(*) FROM active_session"), 0)
        }
        XCTAssertTrue(remote.events.isEmpty)
    }

    func testSessionSignOutDiscardsOnlyThisStoresUpgradeFiles() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let session = try await remote.open(store)
        try await session.login()
        try await store.withWriter { db in
            try db.execute("INSERT INTO active_session VALUES ('anonymous', 'local', X'01')")
        }
        let files = FileManager.default
        let neighbor = url.deletingLastPathComponent().appending(path: "other.sqlite.v2.recovery")
        let keep = [neighbor, url.appendingPathExtension("v1.recovery"), url.appendingPathExtension("v2.recovery.json")]
        for file in keep { try Data([1]).write(to: file) }
        let link = url.appendingPathExtension("v2.recovery")
        try files.createSymbolicLink(at: link, withDestinationURL: neighbor)
        let current = url.appendingPathExtension("v\(Database.migrations.count).recovery")
        let artifacts = [current, current.appendingPathExtension("partial")].flatMap { file in
            ["", "-journal", "-wal", "-shm"].map { URL(fileURLWithPath: file.path + $0) }
        }
        for file in artifacts { try Data([2]).write(to: file) }
        try await session.signOut()
        for file in keep { XCTAssertEqual(try Data(contentsOf: file), Data([1])) }
        for file in artifacts + [link] { XCTAssertFalse(files.fileExists(atPath: file.path)) }
        try await store.withWriter {
            XCTAssertEqual(try $0.integer("SELECT count(*) FROM active_session WHERE owner = 'anonymous'"), 1)
        }
    }

    func testSessionAbandonInterruptedCleanupFinishesOfflineAfterRelaunch() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let remote = SyntheticAuth()
        let first = try await remote.open(store)
        try await first.login()
        try await first.writeSetting()
        remote.state.withLock { $0.fault = (.membership, .unauthorized) }
        await fails(SessionError.unauthorized) { try await first.sync { stamp() } }
        try await store.withWriter {
            try $0.execute("""
                CREATE TEMP TRIGGER fail_wipe BEFORE DELETE ON records BEGIN SELECT RAISE(ABORT, 'test'); END
                """)
        }
        await sqliteFailure { try await first.abandon(online: false) }
        let phase = try await first.status()
        XCTAssertEqual(phase, .pendingSignOut)
        await fails(SessionError.pendingSignOut) { try await first.login() }
        let relaunched = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.locked) { _ = try await relaunched.hasSetting() }
        try await relaunched.resume(online: false)
        try await assertRemoved(store, remote)
    }

    func testSessionAbandonClearsAWaitingDecision() async throws {
        for action in ["leave", "forget", "removed"] {
            let url = try pendingStore(action, request: action == "leave" ? UUID().uuidString : "")
            let store = try WorkoutStore(url: url)
            let remote = SyntheticAuth()
            let client = try await remote.open(store)
            try await client.abandon(online: true)
            try await assertRemoved(store, remote)
            XCTAssertTrue(remote.events.isEmpty, "never sends an undecided departure")
            remote.state.withLock { $0.owner = "lee" }
            try await client.login()
        }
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
        try await reopened.resume(online: true)
        let status = try await reopened.status()
        XCTAssertEqual(status, .signedOut)
        await fails(SessionError.locked) { try await reopened.writeSetting() }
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

extension WorkoutStoreTests {
    func testSessionUnconfirmedLoginCannotResumeBeforeMembershipReply() async throws {
        for cancelled in [false, true] {
            let url = try temporaryStoreURL()
            let remote = SyntheticAuth()
            let first = try await remote.open(WorkoutStore(url: url))
            let challenge = try await first.beginGoogle()
            remote.state.withLock { $0.pkce = challenge.challenge }
            let suspended = remote.pause(.membership)
            let login = Task { try await first.finishGoogle(state: challenge.state, code: UUID().uuidString) }
            await suspended.wait()
            if cancelled { await first.cancel(challenge.state) }
            let next = try await remote.open(WorkoutStore(url: url))
            try await next.resume(online: true)
            let status = try await next.status()
            XCTAssertEqual(status, .signedOut)
            XCTAssertFalse(remote.events.contains(.resume))
            XCTAssertNil(remote.vault.load())
            await fails(SessionError.locked) { try await next.writeSetting() }
            if status == .signedOut {
                remote.state.withLock { $0.owner = "lee" }
                try await next.login()
                try await next.writeSetting()
            }
            let current = remote.vault.load()
            suspended.resume()
            do { try await login.value; XCTFail("old callback accepted") }
            catch ReplicationError.invalidated {} catch SessionError.staleAttempt {}
            XCTAssertTrue(remote.vault.load() == current)
            let visible = try await next.hasSetting()
            XCTAssertTrue(visible)
        }
    }

    func testSessionAbandonedFirstLoginDoesNotPinOwnerButEstablishedAccountDoes() async throws {
        for established in [false, true] {
            let url = try temporaryStoreURL()
            let remote = SyntheticAuth()
            let store = try WorkoutStore(url: url)
            if established {
                let first = try await remote.open(store)
                try await first.login()
                try await first.writeSetting()
            }
            let client = try await remote.open(store)
            let id = try await client.sendCode(to: email)
            let suspended = remote.pause(.membership)
            let attempt = Task { try await client.verify(id, code: "000000") }
            await suspended.wait()
            await client.cancel(id)
            suspended.resume()
            await fails(SessionError.staleAttempt) { try await attempt.value }
            let shown = try await store.shownSpace()
            XCTAssertEqual(shown.owner, established ? .account("sam") : .anonymous)
            let next = try await remote.open(WorkoutStore(url: url))
            remote.state.withLock { $0.owner = "lee" }
            if established {
                await fails(ReplicationError.invalidated) { try await next.login() }
                remote.state.withLock { $0.owner = "sam" }
            }
            try await next.login()
            let visible = try await next.hasSetting()
            XCTAssertEqual(visible, established)
        }
    }

    private func pendingStore(_ action: String, request: String) throws -> URL {
        let url = try temporaryStoreURL()
        let db = try Database(url: url)
        for (index, migrate) in Database.migrations.prefix(10).enumerated() {
            try migrate(db, home)
            try db.execute("INSERT INTO migrations VALUES (?)", [.integer(Int64(index + 1))])
        }
        try db.execute("UPDATE shown_space SET generation = 7")
        try db.execute("""
            INSERT INTO records(owner, record_set, kind, id, payload, updated_at, pending)
            VALUES ('account:sam', 'account', 'accountSettings', 'settings', ?, 1, 1)
            """, [.text(settings)])
        try db.execute("""
            INSERT INTO records(owner, record_set, space, kind, id, payload, updated_at, refused)
            VALUES ('account:sam', 'space', 'personal', 'programs', 'p',
                    '{"id":"p","name":"A","weeks":1,"isTemplate":false,"updatedAt":1}', 1, 'denied')
            """)
        try db.execute("INSERT INTO lifecycle_pending VALUES (1, 'account:sam', 'personal', 7, ?, ?)",
                       [.text(action), .text(request)])
        return url
    }

    func testSessionMigratedDecisionsRetryExactRequestBeforeAnyAccess() async throws {
        for action in ["leave", "deleteSpace", "deleteAccount", "forget", "removed"] {
            let departure = Departure(rawValue: action).map { PendingDeparture(action: $0, request: UUID()) }
            let url = try pendingStore(action, request: departure?.request.uuidString ?? "")
            let store = try WorkoutStore(url: url)
            let remote = SyntheticAuth()
            let first = try await remote.open(store)
            let original = try await store.shownSpace()
            await fails(ReplicationError.invalidated) { _ = try await store.bindSync(account: "sam", in: original) }
            remote.state.withLock { $0.owner = "lee" }
            await fails(ReplicationError.invalidated) { try await first.login() }
            remote.state.withLock { $0.owner = "sam" }
            XCTAssertTrue(remote.state.withLock { $0.departures.isEmpty })
            try await store.withWriter { db in
                try db.execute("""
                    CREATE TEMP TRIGGER protect BEFORE UPDATE OF generation ON shown_space
                    BEGIN SELECT RAISE(ABORT, 'interrupted'); END
                    """)
            }
            await sqliteFailure { try await first.login() }
            await fails(SessionError.locked) { _ = try await first.hasSetting() }
            try await store.withWriter { db in
                XCTAssertEqual(try db.integer("SELECT count(*) FROM lifecycle_pending WHERE generation = 7"), 1)
                XCTAssertEqual(try db.integer("SELECT count(pending) FROM records"), 1)
                XCTAssertEqual(try db.integer("SELECT count(refused) FROM records"), 1)
            }
            let next = try await remote.open(WorkoutStore(url: url))
            // The answer to a deletion was recorded before the wipe failed.
            // It finishes offline and never asks the server again.
            let answered = action == "deleteAccount"
            if answered {
                await fails(SessionError.pendingSignOut) { try await next.login() }
                try await next.resume(online: false)
            } else {
                do { try await next.login(); XCTFail("scope change must require reopen") }
                catch LifecycleError.denied { XCTAssertEqual(action, "removed") }
                catch SessionError.scopeChanged { XCTAssertNotEqual(action, "removed") }
            }
            await fails(SessionError.locked) { try await next.writeSetting() }
            XCTAssertEqual(remote.state.withLock { $0.departures }, departure.map { answered ? [$0] : [$0, $0] } ?? [])
            XCTAssertFalse(remote.events.contains(.membership) || remote.events.contains(.records))
            let changed = try await store.shownSpace()
            let forgotten = action == "forget" || action == "deleteAccount"
            XCTAssertEqual(FileManager.default.fileExists(atPath: url.appendingPathExtension("v10.recovery").path),
                           !forgotten, "Only account removal discards the upgrade snapshot")
            XCTAssertEqual(changed.owner, forgotten ? .anonymous : home.owner)
            XCTAssertEqual(changed.id, "local")
            XCTAssertEqual(changed.generation, 8)
            try await store.withWriter { db in
                XCTAssertEqual(try db.integer("SELECT count(*) FROM lifecycle_pending"), 0)
                XCTAssertEqual(try db.integer("SELECT count(pending) FROM records"), forgotten ? 0 : 1)
                XCTAssertEqual(try db.integer("SELECT count(refused) FROM records"), 0)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM account_session"), forgotten ? 0 : 1)
            }
            let final = try await remote.open(WorkoutStore(url: url))
            await fails(SessionError.locked) { try await final.writeSetting() }
            if forgotten { remote.state.withLock { $0.owner = "lee" } }
            try await final.login()
            let retained = try await final.hasSetting()
            XCTAssertEqual(retained, !forgotten)
        }
    }
}

extension WorkoutStoreTests {
    func testSessionCancelDuringFinalSaveCannotPublishOrResume() async throws {
        for explicit in [true, false] {
            let url = try temporaryStoreURL()
            let store = try WorkoutStore(url: url)
            let remote = SyntheticAuth()
            let client = try await remote.open(store)
            let id = try await client.sendCode(to: email)
            // Only the test vault blocks. The caller can cancel the actor's
            // attempt while the synchronous writer is about to promote it.
            let saving = AsyncStream<Void>.makeStream()
            let release = DispatchSemaphore(value: 0)
            remote.vault.state.withLock { state in
                state.afterSave = {
                    saving.continuation.yield()
                    XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
                }
                state.failRemove = !explicit
            }
            let login = Task { try await client.verify(id, code: "000000") }
            for await _ in saving.stream { break }
            if explicit { await client.cancel(id) } else { login.cancel() }
            release.signal()
            do { try await login.value; XCTFail("cancel did not roll back") }
            catch SessionError.staleAttempt { XCTAssertTrue(explicit) }
            catch is CancellationError { XCTAssertFalse(explicit) }
            let shown = try await store.shownSpace()
            XCTAssertEqual(shown, .local)
            XCTAssertEqual(remote.vault.load() == nil, explicit)
            remote.vault.state.withLock { $0.afterSave = nil; $0.failRemove = false }
            let next = try await remote.open(WorkoutStore(url: url))
            try await next.resume(online: true)
            XCTAssertFalse(remote.events.contains(.resume))
            await fails(SessionError.locked) { try await next.writeSetting() }
            remote.state.withLock { $0.owner = "lee" }
            try await next.login()
            await client.cancel(id)
            try await next.writeSetting()
        }
    }

    func testSessionInitialMembershipRechecksConcurrentAnonymousWork() async throws {
        let url = try temporaryStoreURL()
        let remote = SyntheticAuth()
        let client = try await remote.open(WorkoutStore(url: url))
        let pause = remote.pause(.membership)
        let login = Task { try await client.login() }
        await pause.wait()
        let other = try WorkoutStore(url: url)
        try await other.command(in: .local) { tx in
            _ = try tx.put(.accountSettings, payload: settings)
            try tx.setActiveSession(Data("{}".utf8))
        }
        pause.resume()
        await fails(LifecycleError.activeWorkout) { try await login.value }
        XCTAssertNil(remote.vault.load())
        let kept = try await other.command(in: .local) { try $0.record(.accountSettings, id: "settings")?.pending }
        XCTAssertNotNil(kept)
    }

    func testSessionInterruptedReauthenticationKeepsEstablishedOwnerAndRejectsOldResume() async throws {
        for edited in [true, false] {
            let url = try temporaryStoreURL()
            let remote = SyntheticAuth()
            let first = try await remote.open(WorkoutStore(url: url))
            try await first.login()
            if edited { try await first.writeSetting() }
            let client = try await remote.open(WorkoutStore(url: url))
            let pause = remote.pause(.membership)
            let login = Task { try await client.login() }
            await pause.wait()
            let next = try await remote.open(WorkoutStore(url: url))
            await fails(SessionError.locked) { try await next.resume(online: true) }
            await fails(SessionError.locked) { try await next.writeSetting() }
            XCTAssertFalse(remote.events.contains(.resume))
            remote.state.withLock { $0.owner = "lee" }
            await fails(ReplicationError.invalidated) { try await next.login() }
            remote.state.withLock { $0.owner = "sam" }
            try await next.login()
            let saved = remote.vault.load()
            pause.resume()
            await fails(ReplicationError.invalidated) { try await login.value }
            XCTAssertTrue(remote.vault.load() == saved)
            let retained = try await next.hasSetting()
            XCTAssertEqual(retained, edited)
        }
    }

    func testSessionMigratedRefusalPreservesEditsAndStaleAcceptanceCannotWipeThem() async throws {
        let decision = PendingDeparture(action: .deleteAccount, request: UUID())
        let url = try pendingStore("deleteAccount", request: decision.request.uuidString)
        let remote = SyntheticAuth()
        let first = try await remote.open(WorkoutStore(url: url))
        let pause = remote.pause(.departure)
        let login = Task { try await first.login() }
        await pause.wait()
        await fails(SessionError.locked) { _ = try await first.hasSetting() }
        let other = try WorkoutStore(url: url)
        let next = try await remote.open(other)
        remote.state.withLock { $0.accepted = false }
        await fails(LifecycleError.denied) { try await next.login() }
        XCTAssertEqual(remote.state.withLock { $0.departures }, [decision, decision])
        XCTAssertFalse(remote.events.contains(.membership))
        let final = try await remote.open(WorkoutStore(url: url))
        await fails(SessionError.locked) { try await final.resume(online: true) }
        let verify = remote.pause(.membership)
        let retry = Task { try await final.login() }
        await verify.wait()
        await fails(SessionError.locked) { try await final.writeSetting() }
        verify.resume()
        try await retry.value
        pause.resume()
        await fails(ReplicationError.invalidated) { try await login.value }
        let kept = try await final.hasSetting()
        XCTAssertTrue(kept)
        try await other.withWriter { db in
            XCTAssertEqual(try db.integer("SELECT count(*) FROM lifecycle_pending"), 0)
            XCTAssertEqual(try db.integer("SELECT count(pending) FROM records"), 1)
            XCTAssertEqual(try db.integer("SELECT count(refused) FROM records"), 1)
        }
    }

    func testSessionMigratedDecisionRejectsMismatchedGeneration() async throws {
        for action in ["forget", "removed", "leave"] {
            let url = try pendingStore(action, request: action == "leave" ? UUID().uuidString : "")
            let store = try WorkoutStore(url: url)
            try await store.withWriter { try $0.execute("UPDATE lifecycle_pending SET generation = 6") }
            let remote = SyntheticAuth()
            let client = try await remote.open(store)
            await fails(StoreError.unusable) { try await client.login() }
            await fails(SessionError.locked) { try await client.writeSetting() }
            XCTAssertEqual(remote.events, [.send, .verify])
            try await store.withWriter { db in
                XCTAssertEqual(try db.integer("SELECT count(*) FROM lifecycle_pending"), 1)
                XCTAssertEqual(try db.integer("SELECT count(*) FROM records"), 2)
            }
        }
    }
}
