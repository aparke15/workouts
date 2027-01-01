#if DEBUG && WORKOUT_ISOLATED_SUPABASE && (os(macOS) || targetEnvironment(simulator))
import Foundation
import os
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

/// What the server does to a session behind the phone's back. These run after
/// testBrowserAndSwiftOnFreshSupabase, by name, against the same database.
/// scripts/ios-supabase/edges.ts has the other half of every step.
extension IsolatedSupabaseTests {
    /// The iPhone's vault, which can be told to stop saving. A phone killed
    /// between the server's reply and the save has the same files as this.
    private final class MortalVault: SessionVault {
        let vault: any SessionVault
        let dead = OSAllocatedUnfairLock(initialState: false)
        init(_ vault: any SessionVault) { self.vault = vault }
        func load() throws -> Data? { try vault.load() }
        func save(_ bytes: Data) throws {
            if dead.withLock({ $0 }) { throw SessionError.storage }
            try vault.save(bytes)
        }
        func remove() throws { try vault.remove() }
    }

    /// Passes everything to the local server and notes what was sent.
    private actor CountingNetwork: HTTPExchange {
        let base: URL
        let network = URLSessionExchange()
        private(set) var emailCalls = 0
        private(set) var renewals: [Int] = []
        private var pushed: [String: Int] = [:]
        func pushes(of log: String) -> Int { pushed[log] ?? 0 }
        init(base: URL) { self.base = base }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard let url = request.url, url.scheme == base.scheme, url.host == base.host, url.port == base.port
            else { throw URLError(.badURL) }
            if url.path == "/rest/v1/rpc/push_records", let body = request.httpBody {
                for row in try RecordValue(json: body)["p_rows"].elements ?? [] where row["kind"] == "setLogs" {
                    if let id = row["id"].text { pushed[id, default: 0] += 1 }
                }
            }
            if ["/auth/v1/otp", "/auth/v1/verify"].contains(url.path) { emailCalls += 1 }
            let result = try await network.send(request)
            if url.path == "/auth/v1/token" { renewals.append(result.1.statusCode) }
            return result
        }
    }

    /// One phone: its files, its vault and its connection. `open` is a launch.
    private struct Phone {
        let vault: MortalVault
        let http: CountingNetwork
        let file: URL
        let environment: AccountEnvironment
        func open() throws -> AccountService {
            AccountService(store: try WorkoutStore(url: file), environment: environment, stamp: { write("stamp") })
        }
    }

    private static func write(_ id: String, _ at: Int64 = 100) -> TrainingWrite {
        struct FixedID: IDSource {
            let id: String
            func nextID() -> String { id }
        }
        return TrainingWrite(at: at, ids: FixedID(id: id))
    }

    private func makePhone(_ driver: Driver, captcha: Bool = false) throws -> Phone {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let now: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
        let http = CountingNetwork(base: driver.api)
        let vault = MortalVault(try isolatedVault())
        let remote = SupabaseSessionTransport(base: driver.api, key: driver.key, http: http, now: now)
        return Phone(vault: vault, http: http, file: folder.appending(path: "phone.sqlite"),
                     environment: AccountEnvironment(remote: remote, vault: vault, captchaRequired: captcha, google: nil, now: now))
    }

    private func fails(_ expected: AccountError, line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("unexpected success", line: line)
        } catch { XCTAssertTrue(error as? AccountError == expected, "unexpected error", line: line) }
    }

    // MARK: CAPTCHA

    /// Auth asks Cloudflare, with Cloudflare's test keys, before it sends a code.
    func testCaptchaStopsTheCodeAndNothingElse() async throws {
        let driver = try Driver()
        let phone = try makePhone(driver, captcha: true)
        let account = try phone.open()
        _ = await account.start(online: true)
        func answer() -> String { "XXXX.DUMMY.TOKEN.XXXX." + UUID().uuidString }
        // Nobody is signed in, and the typed email or code can be used again.
        func signedOut(_ attempt: UUID?, line: UInt = #line) async throws {
            let state = await account.snapshot()
            XCTAssertEqual(state.phase, .signedOut, line: line)
            XCTAssertNil(state.context, line: line)
            XCTAssertEqual(state.attempt?.id, attempt, line: line)
            XCTAssertTrue(try phone.vault.load() == nil, line: line)
        }

        for answered in ["refuse-send", "spend-send"] {
            try await driver.step(answered)
            await fails(.captchaRequired) { _ = try await account.sendCode(to: driver.owner, captcha: answer()) }
            try await signedOut(nil)
        }
        try await driver.step("allow-send")
        let used = answer()
        let sent = try await account.sendCode(to: driver.owner, captcha: used)
        let attempt = try XCTUnwrap(sent.attempt)
        let code = try await driver.step("captcha-code")

        // The answer for sending isn't good for checking. It never leaves the
        // phone, and the attempt stays, so the app keeps the email and the code.
        let calls = await phone.http.emailCalls
        XCTAssertEqual(calls, 3)
        for wrong in [used, nil] {
            await fails(.captchaRequired) { _ = try await account.verify(attempt.id, code: code, captcha: wrong) }
            try await signedOut(attempt.id)
        }
        let after = await phone.http.emailCalls
        XCTAssertEqual(after, calls)

        // Cloudflare refuses everything from here. Auth doesn't ask it about
        // a code, or when a launch renews the session.
        try await driver.step("unchecked-verify")
        let ready = try await account.verify(attempt.id, code: code, captcha: answer())
        XCTAssertEqual(ready.phase, .ready)
        let relaunched = try await phone.open().start(online: true)
        XCTAssertEqual(relaunched.phase, .ready)
        let renewals = await phone.http.renewals
        XCTAssertEqual(renewals, [200])
        try await driver.step("captcha-done")
    }

    // MARK: App Review's password

    /// The demo accounts were set up with the owner's steps (docs/app-store/review.md).
    func testPasswordOpensOnlyADemoAccount() async throws {
        struct Demo: Decodable { let email, password: String }
        let driver = try Driver()
        func demo(_ step: String, _ data: Data = Data()) async throws -> Demo {
            try await JSONDecoder().decode(Demo.self, from: Data(driver.step(step, data).utf8))
        }
        let given = try await demo("password-setup")
        let phone = try makePhone(driver, captcha: true)
        let account = try phone.open()
        _ = await account.start(online: true)
        func signIn(_ email: String, _ password: String) async throws -> AccountSnapshot {
            try await account.signIn(email: email, password: password, captcha: "XXXX.DUMMY.TOKEN.XXXX." + UUID().uuidString)
        }
        // An ordinary account, no account and a wrong password get the same answer.
        for (email, password) in [(driver.owner, given.password), (UUID().uuidString + "@example.invalid", given.password),
                                  (given.email, "wrong")] {
            await fails(.invalidPassword) { _ = try await signIn(email, password) }
        }
        try await driver.step("password-refuse")
        await fails(.captchaRequired) { _ = try await signIn(given.email, given.password) }
        XCTAssertTrue(try phone.vault.load() == nil)
        try await driver.step("password-allow")

        let ready = try await signIn(given.email, given.password)
        XCTAssertEqual(ready.phase, .ready)
        let landed = await account.sync(online: true)
        let scope = try XCTUnwrap(landed.context?.scope)
        _ = try await account.openPersonalSpace(from: scope, online: true)
        let synced = await settled(account)
        XCTAssertEqual(synced.context?.role, .personal)
        XCTAssertEqual(synced.context?.spaces.count, 5)
        let shown = try XCTUnwrap(synced.trainingScope)
        let filled = try await account.perform(in: shown) { try $0.record(.programs, id: "demo-own-upper-lower") != nil }
        XCTAssertTrue(filled)
        let left = try await account.signOut(discardUnsent: false, online: true)
        XCTAssertEqual(left.phase, .signedOut)

        let next = try await demo("password-rotate", Data(given.password.utf8))
        await fails(.invalidPassword) { _ = try await signIn(given.email, given.password) }
        let again = try await signIn(next.email, next.password)
        XCTAssertEqual(again.phase, .ready)
        _ = try await account.signOut(discardUnsent: false, online: true)
    }

    // MARK: sessions

    /// Matches accessSeconds and reuseSeconds of the driver.
    private static let access = Duration.seconds(8), reuse = Duration.seconds(10)

    private func signIn(_ account: AccountService, _ driver: Driver, _ step: String, as address: String? = nil) async throws {
        try await Task.sleep(for: .milliseconds(1_100)) // One email a second.
        let sent = try await account.sendCode(to: address ?? driver.owner, captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        let code = try await driver.step(step)
        _ = try await account.verify(attempt.id, code: code, captcha: nil)
    }

    /// A finished one-set workout, through the same commands as the app.
    private func log(_ id: String, _ at: Int64, on account: AccountService, line: UInt = #line) async throws {
        let before = await account.sync(online: false)
        let scope = try XCTUnwrap(before.trainingScope, "Training is closed", line: line)
        try await account.perform(in: scope) { tx in
            try tx.startOneOff(name: "Park", Self.write(id + "-day", at))
            let movement: RecordValue = [
                "name": "Push-up", "metric": "reps_only", "defaultSets": 1, "repRange": "8-15",
                "restSeconds": 90, "progression": ["type": "double_progression", "unit": "kg", "increment": 1],
            ]
            try tx.addWorkoutExercise(XCTUnwrap(tx.trainingSnapshot().target), input: movement, Self.write(id + "-push", at + 1))
            try tx.logSet(plan: RecordKey(id + "-push:w1:s1"), reps: 11, Self.write(id, at + 2))
            try tx.finishWorkout(Self.write(id + "-end", at + 3))
        }
    }

    @discardableResult
    private func settled(_ account: AccountService, line: UInt = #line) async -> AccountSnapshot {
        let state = await account.sync(online: true)
        XCTAssertEqual(state.phase, .ready, line: line)
        XCTAssertEqual(state.activity, .idle, line: line)
        XCTAssertEqual(state.pending, 0, line: line)
        XCTAssertEqual(state.refused, 0, line: line)
        return state
    }

    /// Closed until the owner signs in, with the unsent sets still there.
    private func closed(_ account: AccountService, _ state: AccountSnapshot, line: UInt = #line) async throws {
        XCTAssertEqual(state.phase, .locked(.signInAgain), line: line)
        XCTAssertNil(state.context, line: line)
        XCTAssertNil(state.trainingScope, line: line)
        XCTAssertNil(state.ownerJournalScope, line: line)
        let losses = try await account.accountLosses()
        XCTAssertGreaterThan(losses.changes, 0, line: line)
    }

    private func sentOnce(_ logs: [String], _ phone: Phone, line: UInt = #line) async {
        for log in logs {
            let count = await phone.http.pushes(of: log)
            XCTAssertEqual(count, 1, log, line: line)
        }
    }

    private func ids(_ logs: [String]) throws -> Data { try JSONEncoder().encode(logs) }

    func testSessionsTheServerEnds() async throws {
        let driver = try Driver()
        try await driver.step("short")
        let phone = try makePhone(driver), second = try makePhone(driver)
        let account = try phone.open(), tablet = try second.open()
        _ = await account.start(online: true)
        try await signIn(account, driver, "phone-code")
        await settled(account)
        _ = await tablet.start(online: true)
        try await signIn(tablet, driver, "second-code")
        await settled(tablet)

        let restored = try await checkReusedToken(driver, phone, account, tablet)
        let (returned, token, issued) = try await checkEndedSession(driver, phone, restored, tablet)
        try await checkBlockedAccount(driver, phone, returned, tablet)

        // PostgREST allows 30 seconds of clock difference. After that the
        // access token of the ended session is worth nothing.
        try await Task.sleep(until: issued + Self.access + .seconds(35))
        var request = URLRequest(url: driver.api.appending(path: "rest/v1/rpc/my_spaces"))
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(driver.key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (_, reply) = try await URLSessionExchange().send(request)
        XCTAssertEqual(reply.statusCode, 401)
    }

    /// The phone renews and is killed before it saves the new tokens.
    private func checkReusedToken(_ driver: Driver, _ phone: Phone, _ first: AccountService,
                                  _ tablet: AccountService) async throws -> AccountService {
        var account = first
        // One behind. Auth knows that its last answer was never used and gives
        // the same one again, also long after the reuse interval.
        for (log, at, wait) in [("reuse-soon", 200_000, Duration.zero), ("reuse-late", 210_000, Self.reuse + .seconds(1))] {
            try await Task.sleep(for: Self.access + .milliseconds(500))
            try await self.log(log, Int64(at), on: account)
            let saved = try phone.vault.load()
            phone.vault.dead.withLock { $0 = true }
            let unsaved = await account.sync(online: true)
            XCTAssertNotNil(unsaved.trainingScope)
            XCTAssertGreaterThan(unsaved.pending, 0)
            let replies = await phone.http.renewals
            XCTAssertEqual(replies.last, 200)
            XCTAssertTrue(try phone.vault.load() == saved, "The old session is still the stored one")
            try await Task.sleep(for: wait)
            phone.vault.dead.withLock { $0 = false }
            account = try phone.open()
            _ = await account.start(online: true)
            await settled(account)
        }
        await sentOnce(["reuse-soon", "reuse-late"], phone)
        try await driver.step("after-one", ids(["reuse-soon", "reuse-late"]))

        // Two behind, after the interval. The phone renews twice while its
        // vault refuses to save, then is killed.
        try await log("reuse-ended", 220_000, on: account)
        phone.vault.dead.withLock { $0 = true }
        let count = await phone.http.renewals.count
        for _ in 0..<2 {
            try await Task.sleep(for: Self.access + .milliseconds(500))
            _ = await account.sync(online: true)
        }
        let renewals = await phone.http.renewals
        XCTAssertEqual(renewals.dropFirst(count), [200, 200])
        try await Task.sleep(for: Self.reuse + .seconds(1))
        phone.vault.dead.withLock { $0 = false }
        account = try phone.open()
        // The launch opens what was saved. The first sync finds out.
        _ = await account.start(online: true)
        try await closed(account, account.sync(online: true))
        XCTAssertTrue(try phone.vault.load() == nil)

        // Neither the browser nor the second phone of this account notices.
        try await driver.step("reuse-peer")
        await settled(tablet)
        await fails(.otherAccount) { try await self.signIn(account, driver, "reuse-other", as: driver.other) }
        try await closed(account, account.sync(online: true))
        let early = await phone.http.pushes(of: "reuse-ended")
        XCTAssertEqual(early, 0)
        try await signIn(account, driver, "reuse-owner")
        await settled(account)
        try await driver.step("reuse-sent", ids(["reuse-ended"]))
        await settled(account)
        await sentOnce(["reuse-ended"], phone)
        try await driver.step("reuse-once")
        return account
    }

    /// Signed out everywhere from the browser while this phone is open.
    private func checkEndedSession(_ driver: Driver, _ phone: Phone, _ account: AccountService, _ tablet: AccountService)
        async throws -> (AccountService, token: String, issued: ContinuousClock.Instant) {
        // Start with a new access token, so the next steps fit in its life.
        try await Task.sleep(for: Self.access + .milliseconds(500))
        await settled(account)
        let issued = ContinuousClock.now
        struct Saved: Decodable { let credentials: SessionCredentials }
        let saved = try JSONDecoder().decode(Saved.self, from: XCTUnwrap(phone.vault.load()))
        try await driver.step("end")
        // The records server doesn't ask Auth. Until the access token runs
        // out, the phone reads and sends as before.
        try await log("ended-sent", 230_000, on: account)
        await settled(account)
        try await Task.sleep(for: Self.access + .milliseconds(500))
        // Offline, training stays open past that time.
        try await log("ended-kept", 240_000, on: account)
        let offline = await account.syncIfPending(online: false)
        XCTAssertNotNil(offline.trainingScope)
        XCTAssertGreaterThan(offline.pending, 0)
        try await closed(account, account.sync(online: true))
        let other = await tablet.sync(online: true)
        XCTAssertEqual(other.phase, .locked(.signInAgain))
        try await signIn(account, driver, "end-owner")
        await settled(account)
        try await driver.step("end-sent", ids(["ended-sent", "ended-kept"]))
        await settled(account)
        await sentOnce(["ended-sent", "ended-kept"], phone)
        try await driver.step("end-once")
        return (account, saved.credentials.access, issued)
    }

    private func checkBlockedAccount(_ driver: Driver, _ phone: Phone, _ account: AccountService,
                                     _ tablet: AccountService) async throws {
        try await signIn(tablet, driver, "block-second")
        try await Task.sleep(for: Self.access + .milliseconds(500))
        await settled(tablet)
        await settled(account)
        try await driver.step("block")
        // Open: works until the access token runs out.
        try await log("blocked-sent", 250_000, on: account)
        await settled(account)
        try await log("blocked-kept", 260_000, on: account)
        // Closed: training opens offline, where the phone can't know. The
        // first sync asks Auth, whatever is left of the access token.
        let relaunched = try phone.open()
        let offline = await relaunched.start(online: false)
        XCTAssertEqual(offline.activity, .offline)
        XCTAssertNotNil(offline.trainingScope)
        try await closed(relaunched, relaunched.sync(online: true))
        try await Task.sleep(for: Self.access + .milliseconds(500))
        let open = await tablet.sync(online: true)
        XCTAssertEqual(open.phase, .locked(.signInAgain))
        // A correct code doesn't open a blocked account.
        await fails(.blocked) { try await self.signIn(relaunched, driver, "blocked-code") }
        try await closed(relaunched, relaunched.sync(online: true))

        try await driver.step("unblock")
        try await signIn(relaunched, driver, "block-owner")
        await settled(relaunched)
        try await driver.step("block-sent", ids(["blocked-sent", "blocked-kept"]))
        let last = await settled(relaunched)
        await sentOnce(["blocked-sent", "blocked-kept"], phone)
        try await driver.step("block-once", snapshot(relaunched, last))
    }
}
#endif
