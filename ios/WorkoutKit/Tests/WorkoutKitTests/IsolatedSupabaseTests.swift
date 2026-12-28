#if DEBUG && WORKOUT_ISOLATED_SUPABASE && (os(macOS) || targetEnvironment(simulator))
import Foundation
@testable import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

// This source is shared between the package and the simulator-only host.
private func fixtureWrite(_ id: String = "new", _ at: Int64 = 100) -> TrainingWrite {
    struct FixedID: IDSource {
        let id: String
        func nextID() -> String { id }
    }
    return TrainingWrite(at: at, ids: FixedID(id: id))
}

/// Only the local scripts/ios-supabase runners use this fixture. Each starts an empty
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
        private(set) var logPushes = 0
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
                if url.path == "/rest/v1/rpc/push_records", let body = request.httpBody,
                   try RecordValue(json: body)["p_rows"].elements?.first?["kind"] == "setLogs" {
                    logPushes += 1
                    if logPushes == 1 { throw URLError(.networkConnectionLost) }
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
        let address = ["other", "adopt"].contains(stage) ? driver.other : driver.owner
        let sent = try await phone.sendCode(to: address, captcha: nil)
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
                try tx.saveProgramEdit(edit, fixtureWrite("program", recovery ? 50 : 30))
            }
            let preferences = try tx.accountPreferences()
            XCTAssertEqual(preferences.countdown, recovery ? 10 : 5)
            try tx.changePreference(.countdown(recovery ? 3 : 10), reviewing: preferences,
                                    fixtureWrite("setting", recovery ? 50 : 30))
            XCTAssertEqual(try tx.syncBacklog().pending, recovery ? 2 : 3)
            guard recovery else { return }
            // Create a real workout through the same commands as the app.
            // These dependent records must survive losing the session as a group.
            try tx.startOneOff(name: "Park", fixtureWrite("local-day", 1_000))
            let movement: RecordValue = [
                "name": "Push-up", "metric": "reps_only", "defaultSets": 2, "repRange": "8-15",
                "restSeconds": 90, "progression": ["type": "double_progression", "unit": "kg", "increment": 1],
            ]
            try tx.addWorkoutExercise(XCTUnwrap(tx.trainingSnapshot().target), input: movement, fixtureWrite("push", 2_000))
            try tx.logSet(plan: "push:w1:s1", reps: 11, fixtureWrite("log-1", 5_000))
            try tx.logSet(plan: "push:w1:s2", reps: 9, fixtureWrite("log-2", 95_000))
            try tx.finishWorkout(fixtureWrite("finished", 100_000))
            XCTAssertEqual(try tx.liveRows(.setLogs, program: "one-offs").count, 2)
            XCTAssertEqual(try tx.liveRows(.workouts, program: "one-offs").count, 1)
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
            var tables = RecordValue.Fields()
            for kind in RecordKind.allCases where kind.set == .space {
                tables[RecordKey(kind.rawValue)] = .array(try tx.historyRows(kind))
            }
            let preference = try XCTUnwrap(tx.record(.accountSettings, id: "settings"))
            let space = try XCTUnwrap(tx.cursor(.space))
            let account = try XCTUnwrap(tx.cursor(.account))
            XCTAssertNil(space.catchUp)
            XCTAssertNil(account.catchUp)
            let result: RecordValue = [
                "tables": .object(tables), "settings": .array([try RecordValue(json: Data(preference.payload.utf8))]),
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

    // The same SQLite file is used after logout. Unlike the fresh-install
    // case, a partial first load must leave the local program editable.
    private func checkSecondAccount(_ driver: Driver, url: URL, vault: any SessionVault) async throws {
        let http = InterruptedNetwork(base: driver.api)
        let now: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
        let remote = SupabaseSessionTransport(base: driver.api, key: driver.key, http: http, now: now)
        let environment = AccountEnvironment(remote: remote, vault: vault, captchaRequired: false, google: nil, now: now)
        let store = try WorkoutStore(url: url)
        // Sign-out returns to the anonymous space at a new generation.
        let anonymous = try await store.shownSpace()
        XCTAssertEqual(anonymous.owner, .anonymous)
        XCTAssertEqual(anonymous.id, ShownSpace.local.id)
        XCTAssertGreaterThan(anonymous.generation, ShownSpace.local.generation)
        do {
            try await store.command(in: .local) { _ in }
            XCTFail("The old anonymous generation was still accepted")
        } catch StoreError.wrongSpace {}
        try await store.command(in: anonymous) { tx in
            XCTAssertNil(try tx.record(.programs, id: "first"))
            XCTAssertNil(try tx.record(.programs, id: "one-offs"))
            _ = try tx.createProgram(name: "Offline", weeks: 1, fixtureWrite("local-only", 200))
        }
        let phone = AccountService(store: store, environment: environment, stamp: { fixtureWrite() })
        let signedOut = await phone.start(online: true)
        XCTAssertEqual(signedOut.localTraining, .moves)
        try await confirm(phone, driver, at: "adopt")
        let partial = await phone.sync(online: true)
        let local = try XCTUnwrap(partial.trainingScope)
        XCTAssertGreaterThan(partial.pending, 0)
        try await phone.perform(in: local) { tx in
            XCTAssertEqual(tx.spaceAvailability, .localPrograms)
            XCTAssertNotNil(try tx.record(.programs, id: "local-only"))
            for id in ["first", "one-offs", "remote-a", "remote-b"] {
                XCTAssertNil(try tx.record(.programs, id: id))
            }
            try tx.addDay(program: "local-only", name: "Day", fixtureWrite("local-day-two", 300))
        }
        let reopened = AccountService(store: try WorkoutStore(url: url), environment: environment, stamp: { fixtureWrite() })
        _ = await reopened.start(online: true)
        let settled = await reopened.sync(online: true)
        XCTAssertEqual(settled.context?.role, .personal)
        XCTAssertEqual(settled.activity, .idle)
        XCTAssertEqual(settled.pending, 0)
        XCTAssertEqual(settled.refused, 0)
        try await reopened.perform(in: XCTUnwrap(settled.trainingScope)) { tx in
            XCTAssertEqual(try tx.historyRows(.programs).map(\.id), ["local-only", "remote-a", "remote-b"])
            XCTAssertNotNil(try tx.record(.days, id: "local-day-two"))
            XCTAssertNil(try tx.record(.accountSettings, id: "settings"))
            XCTAssertTrue(try tx.historyRows(.setLogs).isEmpty)
        }
        try await driver.step("adopted")
    }

    /// Only the interrupted acknowledgement is simulated. Auth, versions,
    /// review receipts, decisions and all record traffic use local PostgREST.
    private actor GoalNetwork: HTTPExchange {
        let base: URL
        private let network = URLSessionExchange()
        private(set) var decisionDropped = false
        private(set) var decisions = 0

        init(base: URL) { self.base = base }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard let url = request.url, url.scheme == base.scheme, url.host == base.host, url.port == base.port,
                  url.path.hasPrefix("/auth/v1/") || url.path.hasPrefix("/rest/v1/")
            else { throw URLError(.badURL) }
            let result = try await network.send(request)
            if url.path == "/rest/v1/rpc/push_records", let body = request.httpBody,
               try RecordValue(json: body).has("p_review") {
                decisions += 1
                if (200..<300).contains(result.1.statusCode), !decisionDropped {
                    decisionDropped = true
                    throw URLError(.networkConnectionLost)
                }
            }
            return result
        }
    }

    private func checkGoals(_ driver: Driver, url: URL, vault: any SessionVault) async throws {
        let network = GoalNetwork(base: driver.api)
        let now: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
        let transport = SupabaseSessionTransport(base: driver.api, key: driver.key, http: network, now: now)
        func open(version: Int = 2) throws -> AccountService {
            let environment = try AccountEnvironment(remote: transport.testingGoals(version: version), vault: vault,
                                                     captchaRequired: false, google: nil, now: now)
            return AccountService(store: try WorkoutStore(url: url), environment: environment, stamp: { fixtureWrite() })
        }

        let first = try open()
        let start = await first.start(online: true)
        XCTAssertEqual(start.phase, .signedOut)
        try await confirm(first, driver, at: "code")
        let initial = await first.sync(online: true)
        let slot = try await driver.step("loaded", snapshot(first, initial))
        let scope = try XCTUnwrap(initial.trainingScope)
        _ = await first.sync(online: false)
        let program = try await first.perform(in: scope) { tx in
            let stored = try XCTUnwrap(tx.record(.setPlans, id: slot))
            let row = try RecordValue(json: Data(stored.payload.utf8))
            XCTAssertEqual(row["override"]["weight"], 60)
            XCTAssertGreaterThan(try XCTUnwrap(row["overrideAt"].int), 0)
            // A pending manual value imported from a client without the
            // separate clock. Do not infer a date from the generated row.
            var fields = try XCTUnwrap(row.fields)
            fields["override"] = ["weight": 70, "reps": 5, "propagate": false]
            fields["overrideAt"] = nil
            let data = try RecordValue.object(fields).jsonData()
            XCTAssertTrue(try tx.put(.setPlans, payload: String(decoding: data, as: UTF8.self)))
            XCTAssertEqual(try tx.syncBacklog().pending, 1)
            return try XCTUnwrap(row["programId"].key)
        }
        try await driver.step("competing")

        let old = try open(version: 1)
        _ = await old.start(online: true)
        let stopped = await old.sync(online: true)
        XCTAssertEqual(stopped.activity, .failed(.updateRequired))
        XCTAssertEqual(stopped.pending, 1)
        XCTAssertNil(stopped.goalReview)
        try await old.perform(in: XCTUnwrap(stopped.trainingScope)) { tx in
            let stored = try XCTUnwrap(tx.record(.setPlans, id: slot))
            let row = try RecordValue(json: Data(stored.payload.utf8))
            XCTAssertEqual(row["override"]["weight"], 70)
            XCTAssertFalse(row.has("overrideAt"))
            XCTAssertNotNil(stored.pending)
        }
        try await driver.step("paused")

        func inspect(_ state: AccountSnapshot, incoming: Double) throws -> GoalResolution {
            XCTAssertEqual(state.activity, .failed(.goalReview))
            XCTAssertEqual(state.pending, 1)
            XCTAssertEqual(state.refused, 0)
            let conflict = try XCTUnwrap(state.goalReview)
            XCTAssertTrue(conflict.isOrdinary)
            XCTAssertNil(conflict.blocked)
            XCTAssertNil(conflict.keepBothCopies())
            XCTAssertNil(conflict.resolution([:]))
            XCTAssertEqual(conflict.groups.count, 1)
            let group = try XCTUnwrap(conflict.groups.first)
            XCTAssertTrue(group.manualOnly)
            XCTAssertEqual(group.week, 4)
            XCTAssertEqual(group.goals(for: .local).first?.manual?.weight, 70)
            XCTAssertEqual(group.goals(for: .incoming).first?.manual?.weight, incoming)
            return try XCTUnwrap(conflict.resolution([0: .local]))
        }
        let phone = try open()
        _ = await phone.start(online: true)
        let pending = await phone.sync(online: true)
        let ready = try XCTUnwrap(pending.trainingScope)
        let stale = try inspect(pending, incoming: 80)
        try await driver.step("stale")
        do {
            _ = try await phone.resolveGoals(stale, from: ready, online: true)
            XCTFail("Accepted an outdated goal")
        } catch GoalReviewError.changed {}
        let fresh = try inspect(await phone.snapshot(), incoming: 85)
        try await driver.step("rejected")

        do {
            let interrupted = try await phone.resolveGoals(fresh, from: ready, online: true)
            XCTAssertEqual(interrupted.activity, .offline)
        } catch AccountError.offline {}
        let dropped = await network.decisionDropped
        XCTAssertTrue(dropped)
        let interrupted = await phone.snapshot()
        XCTAssertEqual(interrupted.pending, 1)
        try await driver.step("delivered")
        let reopened = try open()
        _ = await reopened.start(online: true)
        let recovered = await reopened.sync(online: true)
        try await driver.step("recovered", snapshot(reopened, recovered))
        let decisions = await network.decisions
        XCTAssertEqual(decisions, 2, "One stale request and one confirmed decision, with no duplicate on recovery")

        let updated = try XCTUnwrap(recovered.trainingScope)
        let rules = try ManualGoals.rehearsal(web: 2, iphone: 2, server: 2)
        try await reopened.perform(in: updated) { tx in
            try tx.clearGoal(program: program, plan: RecordKey(slot), metric: .weighted,
                             fixtureWrite("clear", now()).rehearsing(rules))
        }
        let cleared = await reopened.sync(online: true)
        XCTAssertEqual(cleared.activity, .idle)
        XCTAssertEqual(cleared.pending, 0)
        try await driver.step("cleared")
        let final = await reopened.sync(online: true)
        try await driver.step("complete", snapshot(reopened, final))
        let copied = await reopened.sync(online: true)
        try await reopened.perform(in: XCTUnwrap(copied.trainingScope)) { tx in
            let programs = try tx.historyRows(.programs)
            XCTAssertEqual(programs.count, 2)
            let logs = try tx.historyRows(.setLogs)
            XCTAssertEqual(logs.count, 2)
            XCTAssertEqual(RepsHistory.completedLogs(logs, programs: Set(programs.map(\.id))).count, 1)
        }
        try await driver.step("copied", snapshot(reopened, copied))
    }

    func testBrowserAndSwiftOnFreshSupabase() async throws {
        let driver = try Driver()
        XCTAssertFalse(LiveSync.isEnabled)
        #if targetEnvironment(simulator)
        // Each simulator is newly created for this test. Require the real
        // iOS vault to work, including cleanup during the interrupted logout.
        guard Bundle.main.bundleIdentifier == "invalid.example.IsolatedSync" else {
            return XCTFail("Run the simulator test in the isolated app host")
        }
        let vault = KeychainSessionVault(namespace: UUID())
        guard try vault.load() == nil else { return XCTFail("The new namespace was not empty") }
        addTeardownBlock {
            try vault.remove()
            XCTAssertTrue(try vault.load() == nil)
        }
        #else
        let vault = SyntheticMemoryVault()
        #endif
        let http = InterruptedNetwork(base: driver.api)
        let now: @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
        let remote = SupabaseSessionTransport(base: driver.api, key: driver.key, http: http, now: now)
        let environment = AccountEnvironment(remote: remote, vault: vault, captchaRequired: false, google: nil, now: now)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        if ProcessInfo.processInfo.environment["WORKOUT_TEST_GOALS"] == "1" {
            try await checkGoals(driver, url: folder.appending(path: "goals.sqlite"), vault: vault)
            return
        }
        func open() throws -> AccountService {
            let store = try WorkoutStore(url: folder.appending(path: "phone.sqlite"))
            return AccountService(store: store, environment: environment, stamp: { fixtureWrite() })
        }

        let first = try open()
        let start = await first.start(online: true)
        XCTAssertEqual(start.phase, .signedOut)
        try await confirm(first, driver, at: "code")
        let interrupted = await first.sync(online: true)
        XCTAssertEqual(interrupted.activity, .loading)
        XCTAssertNil(interrupted.trainingScope)
        XCTAssertNil(interrupted.ownerJournalScope)
        let hiddenScope = try XCTUnwrap(interrupted.context?.scope)
        do {
            _ = try await first.perform(in: hiddenScope) { try $0.record(.programs, id: "first") }
            XCTFail("The partial download was readable")
        } catch AccountError.loading {}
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
        let delivered = await recovery.sync(online: true)
        XCTAssertEqual(delivered.activity, .offline)
        XCTAssertGreaterThanOrEqual(delivered.pending, 2)
        try await driver.step("delivered")
        let restored = await recovery.sync(online: true)
        let logPushes = await http.logPushes
        XCTAssertEqual(logPushes, 2)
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
        try await checkSecondAccount(driver, url: folder.appending(path: "phone.sqlite"), vault: vault)
    }
}
#endif
