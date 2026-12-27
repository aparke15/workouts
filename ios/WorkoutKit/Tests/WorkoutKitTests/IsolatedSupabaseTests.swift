#if os(macOS) && WORKOUT_ISOLATED_SUPABASE
import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

/// Only scripts/ios-supabase/run.ts runs this fixture. It starts an empty
/// database and two independent browser sessions. The transport below can
/// drop replies, but never supplies a row, an auth answer or a status code.
final class IsolatedSupabaseTests: XCTestCase {
    private struct Driver {
        let api: URL
        let key: String
        let owner: String
        let other: String
        let base: URL
        let token: String
        private let connection = URLSessionExchange()

        init() throws {
            let env = ProcessInfo.processInfo.environment
            func setting(_ name: String) throws -> String {
                try XCTUnwrap(env["WORKOUT_TEST_" + name])
            }
            func origin(_ name: String) throws -> URL {
                let port = try XCTUnwrap(UInt16(try setting(name)))
                guard port >= 1024 else { throw URLError(.badURL) }
                return try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
            }
            api = try origin("API_PORT")
            key = try setting("PUBLIC_KEY")
            owner = try setting("OWNER")
            other = try setting("OTHER")
            base = try origin("DRIVER_PORT")
            token = try setting("DRIVER_TOKEN")
            guard api != base, owner != other, owner.hasSuffix("@example.invalid"),
                  other.hasSuffix("@example.invalid"), !key.isEmpty, !token.isEmpty
            else { throw URLError(.badURL) }
        }

        @discardableResult
        func step(_ path: String, _ data: Data = Data()) async throws -> String {
            var request = URLRequest(url: base.appending(path: path))
            request.setValue(token, forHTTPHeaderField: "X-Workout-Test")
            request.httpMethod = "POST"
            request.httpBody = data
            let (reply, status) = try await connection.send(request)
            guard status.statusCode == 200 else { throw URLError(.badServerResponse) }
            return String(decoding: reply, as: UTF8.self)
        }
    }

    private actor InterruptedNetwork: HTTPExchange {
        let base: URL
        let network = URLSessionExchange()
        private(set) var cursors: [Int64] = []
        private(set) var signOutReplyDropped = false

        init(base: URL) { self.base = base }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard let url = request.url, url.scheme == base.scheme, url.host == base.host, url.port == base.port,
                  url.path.hasPrefix("/auth/v1/") || url.path.hasPrefix("/rest/v1/")
            else { throw URLError(.badURL) }
            var call = request
            var losePage = false
            if request.httpMethod == "GET", url.path == "/rest/v1/records" {
                // Let the real server do the paging with a one-row cap. Lose
                // page two after it was delivered, before the store sees it.
                var parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
                var query = try XCTUnwrap(parts.queryItems)
                let after = try XCTUnwrap(query.first { $0.name == "rev" }?.value)
                guard after.hasPrefix("gt."), let revision = Int64(after.dropFirst(3)),
                      let limit = query.firstIndex(where: { $0.name == "limit" }) else { throw URLError(.badURL) }
                query[limit].value = "1"
                parts.queryItems = query
                call.url = try XCTUnwrap(parts.url)
                cursors.append(revision)
                losePage = cursors.count == 2
            }
            let result = try await network.send(call)
            if (200..<300).contains(result.1.statusCode) {
                if losePage {
                    XCTAssertEqual(try RecordValue(json: result.0).elements?.count, 1)
                    throw URLError(.networkConnectionLost)
                }
                if url.path == "/auth/v1/logout", !signOutReplyDropped {
                    signOutReplyDropped = true
                    throw URLError(.networkConnectionLost)
                }
            }
            return result
        }
    }

    private func confirm(_ phone: AccountService, _ driver: Driver, at stage: String) async throws {
        let sent = try await phone.sendCode(to: stage == "other" ? driver.other : driver.owner, captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        let code = try await driver.step(stage)
        if stage == "code" {
            do {
                _ = try await phone.verify(attempt.id, code: code == "000000" ? "111111" : "000000", captcha: nil)
                XCTFail("An incorrect email code succeeded")
            } catch AccountError.invalidCode {}
        }
        _ = try await phone.verify(attempt.id, code: code, captcha: nil)
    }

    private func editOffline(_ phone: AccountService, _ scope: ScopeToken, recovery: Bool) async throws {
        let offline = await phone.sync(online: false)
        XCTAssertTrue(offline.trainingScope == scope)
        try await phone.perform(in: scope) { tx in
            for id in recovery ? ["first"] : ["first", "second"] {
                var edit = try tx.programEdit(RecordKey(id), reviewing: tx.programLineup())
                XCTAssertEqual(edit.name, recovery ? "Phone plan" : "Web plan")
                edit.name = recovery ? "Owner recovered" : "Phone plan"
                try tx.saveProgramEdit(edit, stamp("program", recovery ? 50 : 30))
            }
            let preferences = try tx.accountPreferences()
            XCTAssertEqual(preferences.countdown, recovery ? 10 : 5)
            try tx.changePreference(.countdown(recovery ? 3 : 10), reviewing: preferences,
                                    stamp("setting", recovery ? 50 : 30))
            XCTAssertEqual(try tx.syncBacklog().pending, recovery ? 2 : 3)
        }
    }

    /// Return the persisted payloads, not the values passed to the commands.
    private func snapshot(_ phone: AccountService, _ state: AccountSnapshot) async throws -> Data {
        let scope = try XCTUnwrap(state.trainingScope)
        XCTAssertEqual(state.context?.role, .personal)
        XCTAssertEqual(state.activity, .idle)
        XCTAssertEqual(state.pending, 0)
        XCTAssertEqual(state.refused, 0)
        return try await phone.perform(in: scope) { tx in
            var rows: [RecordValue] = []
            for id in ["first", "gone", "second"] {
                let row = try XCTUnwrap(tx.record(.programs, id: id))
                rows.append(try RecordValue(json: Data(row.payload.utf8)))
            }
            let preference = try XCTUnwrap(tx.record(.accountSettings, id: "settings"))
            let space = try XCTUnwrap(tx.cursor(.space))
            let account = try XCTUnwrap(tx.cursor(.account))
            XCTAssertNil(space.catchUp)
            XCTAssertNil(account.catchUp)
            let result: RecordValue = [
                "programs": .array(rows), "settings": .array([try RecordValue(json: Data(preference.payload.utf8))]),
                "spaceCursor": .integer(space.revision), "accountCursor": .integer(account.revision),
            ]
            return try result.jsonData()
        }
    }

    private func checkRevocation(_ phone: AccountService, _ driver: Driver) async throws {
        try await driver.step("join")
        let roster = await phone.sync(online: true)
        let client = try XCTUnwrap(roster.context?.spaces.first { $0.role == .client })
        let shown = try await phone.request(.switchSpace(client.id), from: XCTUnwrap(roster.trainingScope), online: true)
        let scope = try XCTUnwrap(shown.trainingScope)
        XCTAssertEqual(shown.context?.role, .client)
        try await phone.perform(in: scope) { tx in
            XCTAssertNotNil(try tx.record(.programs, id: "assigned"))
            XCTAssertNil(try tx.record(.programs, id: "first"))
        }
        _ = await phone.sync(online: false)
        try await driver.step("revoke")
        let after = await phone.sync(online: true)
        let stillValid = await phone.isCurrent(scope)
        XCTAssertFalse(stillValid)
        XCTAssertNotEqual(after.context?.role, .client)
        do {
            _ = try await phone.perform(in: scope) { try $0.record(.programs, id: "assigned") }
            XCTFail("The old client grant still allowed a read")
        } catch AccountError.scopeChanged {}
        let personal = await phone.sync(online: true)
        XCTAssertEqual(personal.context?.role, .personal)
        try await phone.perform(in: XCTUnwrap(personal.trainingScope)) { tx in
            XCTAssertNil(try tx.record(.programs, id: "assigned"))
            XCTAssertNotNil(try tx.record(.programs, id: "first"))
        }
    }

    func testBrowserAndSwiftOnFreshSupabase() async throws {
        let driver = try Driver()
        XCTAssertFalse(LiveSync.isEnabled)
        let vault = SyntheticMemoryVault()
        let http = InterruptedNetwork(base: driver.api)
        let now: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
        let remote = SupabaseSessionTransport(base: driver.api, key: driver.key, http: http, now: now)
        let environment = AccountEnvironment(remote: remote, vault: vault, captchaRequired: false, google: nil, now: now)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        func open() throws -> AccountService {
            let store = try WorkoutStore(url: folder.appending(path: "phone.sqlite"))
            return AccountService(store: store, environment: environment, stamp: { stamp() })
        }

        let first = try open()
        let start = await first.start(online: true)
        XCTAssertEqual(start.phase, .signedOut)
        try await confirm(first, driver, at: "code")
        let interrupted = await first.sync(online: true)
        XCTAssertEqual(interrupted.activity, .loading)
        XCTAssertNil(interrupted.trainingScope)
        XCTAssertNil(interrupted.ownerJournalScope)
        let phone = try open()
        _ = await phone.start(online: true)
        let loaded = await phone.sync(online: true)
        let scope = try XCTUnwrap(loaded.trainingScope)
        let cursors = await http.cursors
        guard cursors.count >= 3 else { return XCTFail("Missing first-load requests") }
        XCTAssertEqual(cursors[0], 0)
        XCTAssertGreaterThan(cursors[1], 0)
        XCTAssertEqual(cursors[2], cursors[1], "Resume from the last committed page")
        try await editOffline(phone, scope, recovery: false)
        try await driver.step("edit")

        let reopened = try open()
        let locked = await reopened.start(online: false)
        XCTAssertEqual(locked.phase, .locked(.offline))
        XCTAssertNil(locked.trainingScope)
        XCTAssertNil(locked.ownerJournalScope)
        let before = try XCTUnwrap(vault.load())
        let synced = await reopened.sync(online: true)
        struct Saved: Decodable { let credentials: SessionCredentials }
        let previous = try JSONDecoder().decode(Saved.self, from: before)
        let current = try JSONDecoder().decode(Saved.self, from: XCTUnwrap(vault.load()))
        XCTAssertTrue(previous.credentials.refresh != current.credentials.refresh, "Expected refresh rotation")
        try await driver.step("compare", snapshot(reopened, synced))

        try await editOffline(reopened, XCTUnwrap(synced.trainingScope), recovery: true)
        try await driver.step("logout")
        let recovery = try open()
        let offline = await recovery.start(online: false)
        XCTAssertNil(offline.trainingScope)
        let expired = await recovery.sync(online: true)
        XCTAssertEqual(expired.phase, .locked(.signInAgain))
        XCTAssertNil(expired.context)
        do {
            try await confirm(recovery, driver, at: "other")
            XCTFail("A second identity claimed the owner's unsent edits")
        } catch AccountError.otherAccount {}
        let hidden = await recovery.snapshot()
        XCTAssertNil(hidden.context)
        try await confirm(recovery, driver, at: "reclaim")
        let restored = await recovery.sync(online: true)
        try await driver.step("recovered", snapshot(recovery, restored))
        try await checkRevocation(recovery, driver)

        let pending = try await recovery.signOut(discardUnsent: false, online: true)
        let lost = await http.signOutReplyDropped
        XCTAssertTrue(lost)
        XCTAssertEqual(pending.phase, .signingOut)
        XCTAssertNil(pending.context)
        let clean = try await open().start(online: true)
        XCTAssertEqual(clean.phase, .signedOut)
        XCTAssertNil(clean.context)
        XCTAssertTrue(try vault.load() == nil)
        try await driver.step("complete")
    }
}
#endif
