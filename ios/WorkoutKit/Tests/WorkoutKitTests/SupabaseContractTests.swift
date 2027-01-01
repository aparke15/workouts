import Foundation
import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// Replays AccountCases/supabase-contract.json, recorded by
/// ios/scripts/account-sync.test.ts against supabase/schema.sql in PGlite as
/// synthetic identities. Each exchange checks the exact request the native
/// adapter builds and what it makes of PostgREST's reply. No network: the
/// adapter talks to a scripted HTTPExchange. Nothing here
/// reads a real service's settings.
final class SupabaseContractTests: XCTestCase {
    private static let base = URL(string: "https://synthetic.invalid/")!
    private static let key = "synthetic-anon-key"

    private final class Script: HTTPExchange {
        struct Step: Sendable { let check: @Sendable (URLRequest) throws -> Void; let status: Int; let body: Data }
        private let steps = OSAllocatedUnfairLock<[Step]>(initialState: [])
        private let sent = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
        func expect(_ status: Int, _ body: Data, check: @escaping @Sendable (URLRequest) throws -> Void = { _ in }) {
            steps.withLock { $0.append(Step(check: check, status: status, body: body)) }
        }
        var requests: [URLRequest] { sent.withLock { $0 } }
        var remaining: Int { steps.withLock { $0.count } }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            sent.withLock { $0.append(request) }
            let step = steps.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            guard let step else { throw URLError(.badServerResponse) }
            try step.check(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: step.status, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (step.body, response)
        }
    }

    private final class Failing: HTTPExchange {
        let error: URLError
        init(_ code: URLError.Code) { error = URLError(code) }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw error }
    }

    /// Never answers. Ends only when the request itself is cancelled.
    private final class Silent: HTTPExchange {
        let arrived = SyntheticGate()
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            arrived.open()
            do { try await Task.sleep(for: .seconds(60)) } catch { throw URLError(.cancelled) }
            throw URLError(.timedOut)
        }
    }

    private func transport(_ http: any HTTPExchange, now: Int64 = 1_000_000) -> SupabaseSessionTransport {
        SupabaseSessionTransport(base: Self.base, key: Self.key, http: http, now: { now })
    }

    private func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
    }

    private func value(_ any: Any) throws -> RecordValue { try RecordValue(json: json(any)) }

    private func fails<T>(_ expected: SessionError, _ body: () async throws -> T,
                          file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? SessionError, expected, "\(error)", file: file, line: line)
        }
    }

    /// Switching away from a space that is still loading must not wait for it.
    func testContractACancelledDownloadStopsItsRequest() async throws {
        let http = Silent()
        let space = ShownSpace(owner: .account("synthetic-a"), id: "space-a")
        let prepared = try await transport(http).prepare(SyncBinding(space), access: "synthetic-access")
        let pull = try json(["table": "records", "after": 0, "limit": 10, "kinds": ["programs"]])
        let started = ContinuousClock.now
        let round = Task { try await prepared.start(.records(.space, pull))() }
        await http.arrived.wait()
        round.cancel()
        do { _ = try await round.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(started.duration(to: .now), .seconds(30))
    }

    // MARK: replay

    func testContractReplaysEveryRecordedExchange() async throws {
        let url = try XCTUnwrap(Bundle.module.resourceURL).appending(path: "AccountCases/supabase-contract.json")
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let exchanges = try XCTUnwrap(document["exchanges"] as? [[String: Any]])
        XCTAssertGreaterThan(exchanges.count, 15)

        var departures = 0
        func stay(_ row: [String: Any]?, _ step: String) throws -> UUID {
            try XCTUnwrap((row?["membership"] as? String).flatMap(UUID.init), step)
        }

        for exchange in exchanges {
            let step = try XCTUnwrap(exchange["step"] as? String)
            let user = try XCTUnwrap(exchange["user"] as? String)
            let request = try XCTUnwrap(exchange["request"] as? [String: Any])
            let method = try XCTUnwrap(request["method"] as? String)
            let path = try XCTUnwrap(request["path"] as? String)
            let status = try XCTUnwrap(exchange["status"] as? Int)
            // PostgREST sends no body with 204.
            let response = status == 204 ? Data() : try json(exchange["response"] ?? NSNull())
            let access = "synthetic-access-\(user)"
            let query = (request["query"] as? [[String]]) ?? []
            let body: RecordValue? = try request["body"].map { try value($0) }

            let script = Script()
            script.expect(status, response) { sent in
                XCTAssertEqual(sent.httpMethod, method, step)
                XCTAssertEqual(sent.url?.host(), "synthetic.invalid", step)
                XCTAssertEqual(sent.url?.path(), "/" + path, step)
                let items = URLComponents(url: sent.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(items.map { [$0.name, $0.value ?? ""] }, query, step)
                XCTAssertEqual(sent.value(forHTTPHeaderField: "apikey"), Self.key, step)
                XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer \(access)", step)
                XCTAssertFalse(sent.httpShouldHandleCookies, step)
                if let body {
                    XCTAssertEqual(try RecordValue(json: XCTUnwrap(sent.httpBody, step)), body, step)
                } else {
                    XCTAssertNil(sent.httpBody, step)
                }
            }
            let adapter = transport(script)
            let space = (body?["p_space"].text) ?? query.first { $0[0] == "space_id" }.map { String($0[1].dropFirst(3)) }
            let shown = ShownSpace(owner: .account("synthetic-\(user)"), id: space ?? "account-scope")

            if let scoped = exchange["scoped"] as? [String: Any] {
                // Coaching names its own space, so the binding stays on the shown one.
                let pinned = SyncBinding(ShownSpace(owner: .account("synthetic-\(user)"), id: "shown-space"))
                let call = ScopedRequest(operation: try XCTUnwrap(scoped["operation"] as? String, step),
                                         body: try json(XCTUnwrap(scoped["body"], step)))
                if let refusal = exchange["refusal"] as? String {
                    let reply = try await adapter.scoped(call, for: pinned, access: access)
                    XCTAssertEqual(try RecordValue(json: reply), ["refusal": .string(refusal)], step)
                } else if status >= 400 {
                    await fails(.denied) { try await adapter.scoped(call, for: pinned, access: access) }
                } else {
                    let reply = try RecordValue(json: await adapter.scoped(call, for: pinned, access: access))
                    XCTAssertEqual(reply, try value(exchange["normalized"] ?? exchange["response"] ?? NSNull()), step)
                }
                XCTAssertEqual(script.remaining, 0, step)
                XCTAssertEqual(script.requests.count, 1, step)
                continue
            }

            switch path {
            case "rest/v1/rpc/my_account_type", "rest/v1/rpc/set_account_type", "rest/v1/rpc/create_space":
                var account = AccountRequest.createPersonalSpace
                if path.hasSuffix("my_account_type") { account = .accountType }
                if path.hasSuffix("set_account_type") {
                    account = .chooseAccountType(try XCTUnwrap(AccountType(rawValue: body?["p_type"].text ?? ""), step))
                }
                let reply = try await adapter.account(account, for: SyncBinding(shown), access: access)
                switch (reply, exchange["response"]) {
                case (.accountType(let type), let expected):
                    XCTAssertEqual(type?.rawValue, expected as? String, step)
                case (.space(let membership), let rows as [[String: Any]]):
                    XCTAssertEqual(membership, Membership(try XCTUnwrap(rows.first?["id"] as? String), .personal,
                                                          membership: try stay(rows.first, step)), step)
                default: XCTFail("unexpected reply for \(step)")
                }
            case "rest/v1/rpc/my_spaces":
                let reply = try await adapter.lifecycle(.membership, space: shown, access: access)
                let rows = try XCTUnwrap(exchange["response"] as? [[String: Any]])
                let expected = try rows.map { row -> Membership in
                    let id = try XCTUnwrap(row["id"] as? String)
                    let role: SpaceRole = row["personal"] as? Bool == true ? .personal
                        : row["role"] as? String == "client" ? .client : .trainer
                    return Membership(id, role, name: try XCTUnwrap(row["name"] as? String),
                                      trainerEmail: row["trainer_email"] as? String,
                                      members: try XCTUnwrap(row["members"] as? Int), membership: try stay(row, step))
                }
                guard case .membership(let got) = reply else { return XCTFail(step) }
                XCTAssertEqual(got, expected, step)
            case "rest/v1/rpc/depart_space":
                func id(_ key: String) throws -> UUID { try XCTUnwrap(UUID(uuidString: body?[key].text ?? ""), step) }
                let departure = PendingDeparture(action: try XCTUnwrap(Departure(rawValue: body?["p_action"].text ?? ""), step),
                                                 request: try id("p_operation"), membership: try id("p_membership"))
                guard case .decision(let answered, let accepted) = try await adapter.lifecycle(.depart(departure), space: shown,
                                                                                               access: access)
                else { return XCTFail(step) }
                XCTAssertEqual(answered, departure, step)
                let rows = try XCTUnwrap(exchange["response"] as? [[String: Any]])
                XCTAssertEqual(accepted, rows.first?["accepted"] as? Bool, step)
                departures += 1
            default:
                let logical = try json(XCTUnwrap(exchange["logical"], step))
                let set: RecordSet = path.contains("account") ? .account : .space
                if status == 200 {
                    let reply = try await adapter.lifecycle(.records(set, logical), space: shown, access: access)
                    guard case .records(let data) = reply else { return XCTFail(step) }
                    XCTAssertEqual(try RecordValue(json: data), try value(XCTUnwrap(exchange["normalized"], step)), step)
                } else {
                    // A non-member's push: PostgREST answers 42501 with 403.
                    await fails(.denied) { try await adapter.lifecycle(.records(set, logical), space: shown, access: access) }
                }
            }
            XCTAssertEqual(script.remaining, 0, step)
            XCTAssertEqual(script.requests.count, 1, step)
        }
        XCTAssertEqual(departures, 6)
    }

    /// An answer counts only if it names the operation that was sent.
    func testContractDepartureNeedsItsOwnAnswerAndTheMembership() async throws {
        let script = Script()
        let adapter = transport(script)
        let space = ShownSpace(owner: .account("synthetic-a"), id: "space-a")
        let departure = PendingDeparture(action: .leave, request: UUID(), membership: UUID())
        let own = departure.request.uuidString.lowercased()
        for reply in ["[]", "null", "[{\"operation\":\"\(UUID().uuidString)\",\"accepted\":true}]", "[{\"operation\":\"\(own)\"}]",
                      "[{\"operation\":\"\(own)\",\"accepted\":\"true\"}]"] {
            script.expect(200, Data(reply.utf8))
            await fails(.unavailable) { try await adapter.lifecycle(.depart(departure), space: space, access: "t") }
        }
        let sent = script.requests.count
        let unnamed = PendingDeparture(action: .leave, request: UUID())
        await fails(.unavailable) { try await adapter.lifecycle(.depart(unnamed), space: space, access: "t") }
        XCTAssertEqual(script.requests.count, sent)

        // Deleting the account never goes through a space's departure.
        script.expect(204, Data())
        let account = PendingDeparture(action: .deleteAccount, request: UUID())
        guard case .decision(account, accepted: true) = try await adapter.lifecycle(.depart(account), space: space, access: "t")
        else { return XCTFail("the account's own answer") }
        XCTAssertEqual(script.requests.last?.url?.lastPathComponent, "delete_account")

        // Today's production answers my_spaces without the column.
        let row = #"[{"id":"s","name":"n","personal":false,"role":"client","members":2,"trainer_email":null}]"#
        let old = try SupabaseSessionTransport.memberships(RecordValue(json: Data(row.utf8)))
        XCTAssertEqual(old.map(\.membership), [nil])
        let bad = row.replacingOccurrences(of: "\"members\":2", with: "\"members\":2,\"membership\":\"x\"")
        XCTAssertThrowsError(try SupabaseSessionTransport.memberships(RecordValue(json: Data(bad.utf8))))
    }

    /// The typed transport over the adapter, with the recorded replies.
    func testContractCoachingReadsRecordedReplies() async throws {
        let url = try XCTUnwrap(Bundle.module.resourceURL).appending(path: "AccountCases/supabase-contract.json")
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let exchanges = try XCTUnwrap(document["exchanges"] as? [[String: Any]])
        let script = Script()
        let adapter = transport(script)
        let binding = SyncBinding(ShownSpace(owner: .account("synthetic-a"), id: "shown-space"))
        let coaching = SessionCoachingTransport(send: { try await adapter.scoped($0, for: binding, access: "t") },
                                                choose: { $0 })
        func next(_ step: String) throws {
            let exchange = try XCTUnwrap(exchanges.first { $0["step"] as? String == "coaching: " + step }, step)
            script.expect(try XCTUnwrap(exchange["status"] as? Int), try json(exchange["response"] ?? NSNull()))
        }
        func refuses(_ expected: CoachingError, line: UInt = #line, _ body: () async throws -> Void) async {
            do { try await body(); XCTFail("expected \(expected)", line: line) }
            catch { XCTAssertEqual(CoachingError.from(error) as? CoachingError, expected, "\(error)", line: line) }
        }

        try next("add a client")
        let made = try await coaching.createClientSpace(name: "Sam")
        XCTAssertTrue(made.awaitingClient)
        XCTAssertEqual(made.name, "Sam")
        XCTAssertEqual(made.inviteCode, "INVITE")
        XCTAssertEqual(made.inviteExpiresAt, 946_684_800_000)
        try next("join")
        let joined = try await coaching.joinSpace(code: "x")
        XCTAssertTrue(joined.isTrainerSpace)
        XCTAssertNil(joined.inviteCode)
        XCTAssertNil(joined.inviteExpiresAt)
        for (step, error) in [("wrong code", CoachingError.invalidCode), ("expired code", .expiredCode),
                              ("used code", .usedCode), ("too many wrong codes", .tooManyCodes)] {
            try next(step)
            await refuses(error) { _ = try await coaching.joinSpace(code: "x") }
        }
        try next("body shares")
        try next("check-in shares")
        let shares = try await coaching.shares()
        XCTAssertEqual(shares, CoachingShares(body: [made.id], checkIns: [made.id]))
        try next("shared check-ins")
        let checkIns = try await coaching.sharedCheckIns(since: "2026-12-06")
        XCTAssertEqual(checkIns.map(\.space), [made.id])
        XCTAssertEqual(checkIns.first?.row?["sleep"], 4)
        try next("shared body weight")
        let body = try await coaching.sharedBodyEntries(space: made.id)
        XCTAssertEqual(body.map { $0.data["weight"] }, [80])
        try next("a client's records")
        let records = try await coaching.spaceRecords(space: made.id, kinds: [.programs, .programStates], since: nil)
        XCTAssertEqual(Set(records.map { $0.data.id }), ["copy", "copy-2"])
        try next("assign, one refused")
        let verdicts = try await coaching.push(space: made.id, rows: [
            AssignmentRow(.programs, ["id": "bad", "updatedAt": 3000]), AssignmentRow(.programs, ["id": "copy-2", "updatedAt": 3000]),
        ])
        XCTAssertEqual(verdicts, [.refused(.programs), .accepted])
        try next("a stranger cannot assign")
        await refuses(.denied) { _ = try await coaching.push(space: made.id, rows: [AssignmentRow(.programs, ["id": "x", "updatedAt": 1])]) }
        XCTAssertEqual(script.remaining, 0)
    }

    func testContractCoachingPagesAndValidatesBeforeSending() async throws {
        let script = Script()
        let adapter = transport(script)
        let binding = SyncBinding(ShownSpace(owner: .account("synthetic-a"), id: "shown-space"))
        let coaching = SessionCoachingTransport(send: { try await adapter.scoped($0, for: binding, access: "t") },
                                                choose: { $0 })
        func page(_ revisions: ClosedRange<Int>, _ id: (Int) -> String) throws -> Data {
            try json(revisions.map { rev -> [String: Any] in
                ["kind": "programs", "id": id(rev), "data": ["id": id(rev), "name": "\(rev)"], "updated_at": 1, "rev": rev]
            })
        }
        // The first row changed between the pages and comes again.
        script.expect(200, try page(1...1000) { "p\($0)" })
        script.expect(200, try page(1001...1001) { _ in "p1" }) { sent in
            let items = URLComponents(url: sent.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first { $0.name == "rev" }?.value, "gt.1000")
        }
        let rows = try await coaching.spaceRecords(space: "s", kinds: [.programs], since: nil)
        XCTAssertEqual(rows.count, 1000)
        XCTAssertEqual(rows.first?.data["name"].text, "1001")

        let sent = script.requests.count
        for (operation, body) in [("coaching.leave", "{}"), ("coaching.push", #"{"space":"s","rows":[{"kind":"checkIns"}]}"#),
                                  ("coaching.push", #"{"space":"s","rows":[]}"#), ("coaching.removeClient", "{}"),
                                  ("coaching.records", #"{"space":"s","after":0,"kinds":["bodyEntries"]}"#),
                                  ("coaching.setBodyShare", #"{"space":"s","on":"yes"}"#)] {
            await fails(.unavailable) {
                try await adapter.scoped(ScopedRequest(operation: operation, body: Data(body.utf8)), for: binding, access: "t")
            }
        }
        XCTAssertEqual(script.requests.count, sent, "nothing else reaches the network")
        // A reworded refusal is still a refusal, and its text goes nowhere.
        script.expect(403, try json(["code": "42501", "message": "something new"]))
        await fails(.denied) {
            try await adapter.scoped(ScopedRequest(operation: "coaching.join", body: Data(#"{"code":"x"}"#.utf8)), for: binding, access: "t")
        }
        XCTAssertEqual(SessionCoachingTransport.milliseconds("2026-12-30T12:00:00.123456+00:00"), 1_798_632_000_123)
        XCTAssertEqual(SessionCoachingTransport.milliseconds("2026-12-30T12:00:00+00:00"), 1_798_632_000_000)
        XCTAssertEqual(SessionCoachingTransport.milliseconds("2026-12-30T12:00:00.5Z"), 1_798_632_000_500)
        XCTAssertNil(SessionCoachingTransport.milliseconds("soon"))
    }

    // MARK: deleting the account

    func testContractDeletesTheAccountAndKnowsWhichAnswersAreDefinite() async throws {
        let space = ShownSpace(owner: .account("synthetic-a"), id: "space-a")
        let decision = PendingDeparture(action: .deleteAccount, request: UUID())
        func answer(_ status: Int, _ body: Data) async throws -> Bool {
            let script = Script()
            script.expect(status, body) { sent in
                XCTAssertEqual(sent.httpMethod, "POST")
                XCTAssertEqual(sent.url?.path, "/rest/v1/rpc/delete_account")
                XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer t")
                XCTAssertEqual(sent.httpBody, Data("{}".utf8))
            }
            let reply = try await transport(script).lifecycle(.depart(decision), space: space, access: "t")
            guard case .decision(let same, let accepted) = reply else { XCTFail("wrong reply"); return false }
            XCTAssertEqual(same, decision)
            return accepted
        }
        for body in [Data(), Data("null".utf8)] {
            let accepted = try await answer(body.isEmpty ? 204 : 200, body)
            XCTAssertTrue(accepted)
        }
        // PostgREST rolled these back: nothing was deleted.
        for (status, code) in [(403, "42501"), (404, "PGRST202"), (409, "23503"), (500, "57014"), (500, "40P01"), (504, "PGRST003")] {
            let accepted = try await answer(status, json(["code": code, "message": "private"]))
            XCTAssertFalse(accepted, code)
        }
        // These don't say whether it happened, so the phone keeps asking.
        let unknown: [(Int, Data, SessionError)] = try [
            (401, json(["code": "PGRST303"]), .expired), (401, json(["code": "PGRST301"]), .expired),
            (500, json(["code": "57P01"]), .unavailable), (503, json(["code": "08006"]), .unavailable),
            (502, Data("<html>".utf8), .unavailable), (504, json(["message": "timed out"]), .unavailable),
            (401, json(["message": "no key"]), .unauthorized),
        ]
        for (status, body, expected) in unknown { await fails(expected) { try await answer(status, body) } }
        await fails(.offline) {
            try await self.transport(Failing(.networkConnectionLost)).lifecycle(.depart(decision), space: space, access: "t")
        }
    }

    func testContractAsksWhetherAnAccountIsGoneWithoutASession() async throws {
        let script = Script()
        for (body, expected) in [("true", true), ("false", false)] {
            script.expect(200, Data(body.utf8)) { sent in
                XCTAssertEqual(sent.url?.path, "/rest/v1/rpc/account_deleted")
                XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer " + Self.key)
                XCTAssertEqual(try RecordValue(json: XCTUnwrap(sent.httpBody)), ["p_account": "synthetic-a"])
            }
            let gone = try await transport(script).accountDeleted("synthetic-a")
            XCTAssertEqual(gone, expected)
        }
        // Never read as gone: a database without the function, or an odd reply.
        script.expect(404, try json(["code": "PGRST202"]))
        await fails(.unavailable) { try await self.transport(script).accountDeleted("synthetic-a") }
        for body in ["null", "[]", "1", "\"true\""] {
            script.expect(200, Data(body.utf8))
            await fails(.unavailable) { try await self.transport(script).accountDeleted("synthetic-a") }
        }
    }

    // MARK: binding

    func testContractSpaceCallsUseThePinnedSpaceAndValidateTheLogicalRequest() async throws {
        let script = Script()
        let adapter = transport(script)
        let local = ShownSpace(owner: .account("synthetic-a"), id: ShownSpace.local.id)
        let push = try json(["rpc": "push_records", "rows": []])
        await fails(.unavailable) { try await adapter.lifecycle(.records(.space, push), space: local, access: "t") }
        // An account kind cannot be pulled from a space, nor space rows through the account RPC.
        let wrongKind = try json(["table": "records", "after": 0, "limit": 10, "kinds": ["accountSettings"]])
        let space = ShownSpace(owner: .account("synthetic-a"), id: "space-a")
        await fails(.unavailable) { try await adapter.lifecycle(.records(.space, wrongKind), space: space, access: "t") }
        let crossed = try json(["rpc": "push_account_records", "rows": []])
        await fails(.unavailable) { try await adapter.lifecycle(.records(.space, crossed), space: space, access: "t") }
        let tooMany = try json(["table": "records", "after": 0, "limit": 1001, "kinds": ["programs"]])
        await fails(.unavailable) { try await adapter.lifecycle(.records(.space, tooMany), space: space, access: "t") }
        await fails(.unavailable) { try await adapter.lifecycle(.depart(PendingDeparture(action: .leave, request: UUID())), space: space, access: "t") }
        XCTAssertTrue(script.requests.isEmpty, "nothing reaches the network")

        // The destination comes from the binding, never the payload.
        script.expect(200, Data("[]".utf8)) { sent in
            let body = try RecordValue(json: XCTUnwrap(sent.httpBody))
            XCTAssertEqual(body["p_space"].text, "space-a")
        }
        let smuggled = try json(["rpc": "push_records", "p_space": "space-b", "space": "space-b", "rows": []])
        _ = try await adapter.lifecycle(.records(.space, smuggled), space: space, access: "t")
        await fails(.unauthorized) {
            try await self.transport(script).prepare(SyncBinding(ShownSpace.local), access: "t")
        }
    }

    /// A backup reads other spaces with the GET that sync sends. It never writes.
    func testContractBackupPagesReadOnlyTheNamedTable() async throws {
        let script = Script(), adapter = transport(script)
        let binding = SyncBinding(ShownSpace(owner: .account("synthetic-a"), id: "space-a"))
        for (space, table) in [("space-b", "records"), (nil, "account_records")] as [(String?, String)] {
            script.expect(200, Data("[]".utf8)) { sent in
                let parts = try XCTUnwrap(URLComponents(url: XCTUnwrap(sent.url), resolvingAgainstBaseURL: false))
                let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value) })
                XCTAssertEqual(sent.httpMethod ?? "GET", "GET")
                XCTAssertNil(sent.httpBody)
                XCTAssertTrue(parts.path.hasSuffix("/" + table), parts.path)
                XCTAssertEqual(query["space_id"] ?? nil, space.map { "eq." + $0 })
                XCTAssertEqual(query["rev"], "gt.7")
                XCTAssertEqual(query["limit"], "1000")
            }
            let reply = try await adapter.backupPage(BackupPage(space: space, after: 7), for: binding, access: "t")
            XCTAssertEqual(reply, Data("[]".utf8))
        }
        XCTAssertEqual(script.remaining, 0)
        await fails(.unauthorized) {
            try await adapter.backupPage(BackupPage(space: "space-b", after: 0), for: SyncBinding(ShownSpace.local), access: "t")
        }
    }

    // MARK: replies

    func testContractRevisionsMustBeExactIntegers() throws {
        func rows(_ rev: String, refused: String = "null") -> Data {
            Data(#"[{"kind":"programs","id":"p1","data":{"id":"p1","rev":1.5},"updated_at":1000,"rev":\#(rev),"refused":\#(refused)}]"#.utf8)
        }
        for good in ["7", "\"7\"", "9223372036854775807"] {
            XCTAssertTrue(SupabaseSessionTransport.plainRevisions(rows(good)), good)
            let normalized = try RecordValue(json: SupabaseSessionTransport.normalize(RecordValue(json: rows(good))))
            XCTAssertEqual(normalized.elements?.first?["rev"], .integer(good == "9223372036854775807" ? Int64.max : 7))
        }
        for bad in ["1.0000000000000001", "1.0", "1e0", "-1", "\"1.0\"", "\"-1\"", "\"\"", "true"] {
            let tokens = SupabaseSessionTransport.plainRevisions(rows(bad))
            let parsed = try? SupabaseSessionTransport.normalize(RecordValue(json: rows(bad)))
            XCTAssertFalse(tokens && parsed != nil, bad)
        }
        // A NULL revision is only acceptable on a refused row, which becomes 0 as on web.
        XCTAssertThrowsError(try SupabaseSessionTransport.normalize(RecordValue(json: rows("null"))))
        let refused = try RecordValue(json: SupabaseSessionTransport.normalize(RecordValue(json: rows("null", refused: "\"invalid\""))))
        XCTAssertEqual(refused.elements?.first?["rev"], .integer(0))
        XCTAssertEqual(refused.elements?.first?["refused"].text, "invalid")
        // An empty refusal reason is malformed rather than accepted.
        XCTAssertThrowsError(try SupabaseSessionTransport.normalize(RecordValue(json: rows("3", refused: "\"\""))))
        // A rev key inside a record's data is not a row revision.
        XCTAssertTrue(SupabaseSessionTransport.plainRevisions(rows("3")))
    }

    func testContractMapsProviderErrorsWithoutForwardingMessages() {
        typealias T = SupabaseSessionTransport
        let auth: [(Int, String, SessionError)] = [
            (400, "captcha_failed", .captchaRequired), (403, "otp_expired", .invalidCode),
            (400, "email_address_invalid", .invalidEmail), (400, "flow_state_expired", .staleAttempt),
            (400, "bad_code_verifier", .staleAttempt), (400, "invalid_credentials", .invalidPassword),
            (400, "email_not_confirmed", .invalidPassword), (400, "refresh_token_already_used", .unauthorized),
            (429, "anything", .refused), (400, "over_email_send_rate_limit", .refused),
            (403, "user_banned", .blocked), (400, "user_banned", .blocked),
            (401, "unknown", .unauthorized), (422, "unknown", .refused), (503, "unknown", .unavailable),
        ]
        for (status, code, expected) in auth {
            XCTAssertEqual(T.failure(status: status, body: ["error_code": .string(code), "msg": "provider text"], true), expected, code)
        }
        XCTAssertEqual(T.failure(status: 401, body: ["code": "PGRST301"], false), .expired)
        XCTAssertEqual(T.failure(status: 401, body: ["code": "PGRST303"], false), .expired)
        XCTAssertEqual(T.failure(status: 403, body: ["code": "42501"], false), .denied)
        XCTAssertEqual(T.failure(status: 401, body: ["code": "42501"], false), .unauthorized)
        XCTAssertEqual(T.failure(status: 400, body: ["code": "22023"], false), .unavailable)
        XCTAssertEqual(T.failure(status: 400, body: ["code": "54000"], false), .unavailable)
    }

    /// A person signing in hears that the account is blocked. A saved session
    /// ends like any other, so the phone locks and keeps unsent changes.
    func testContractBlockIsSaidWhenSigningInAndEndsASavedSession() async throws {
        let script = Script(), adapter = transport(script)
        func refused(_ status: Int, _ expected: SessionError, _ call: () async throws -> Void) async {
            script.expect(status, Data(#"{"error_code":"user_banned","msg":"User is banned"}"#.utf8))
            do { try await call(); XCTFail("accepted") } catch { XCTAssertEqual(error as? SessionError, expected) }
        }
        let saved = SessionCredentials(account: "u", access: "a", refresh: "r", expiresAt: 0)
        await refused(403, .blocked) { _ = try await adapter.verify(email: "a@example.invalid", code: "123456", captcha: nil) }
        await refused(400, .blocked) { _ = try await adapter.signIn(email: "a@example.invalid", password: "p", captcha: nil) }
        await refused(400, .blocked) { _ = try await adapter.exchangeGoogle(code: "code-1", verifier: "verifier-1") }
        await refused(400, .unauthorized) { _ = try await adapter.resume(saved) }
        // Signing out finishes: the server already refuses the session.
        script.expect(403, Data(#"{"error_code":"user_banned"}"#.utf8))
        script.expect(400, Data(#"{"error_code":"user_banned"}"#.utf8))
        try await adapter.signOut(saved, instance: UUID())
        XCTAssertEqual(script.remaining, 0)
        XCTAssertEqual(AccountError.from(SessionError.blocked) as? AccountError, .blocked)
        XCTAssertEqual(AccountError.blockedMessage,
                       "This account is blocked. Write to support@integratedsoftware.dev if you think that’s a mistake.")
    }

    func testContractSessionsRefreshAMinuteEarlyAndNeedEveryField() throws {
        let adapter = transport(Script(), now: 1_000_000)
        let base: RecordValue = ["access_token": "a", "refresh_token": "r", "user": ["id": "u"]]
        func with(_ field: String, _ v: RecordValue) -> RecordValue {
            guard case .object(var fields) = base else { return base }
            fields[RecordKey(field)] = v
            return .object(fields)
        }
        XCTAssertEqual(try adapter.credentials(with("expires_in", 3600)).expiresAt, 1_000_000 + 3_540_000)
        XCTAssertEqual(try adapter.credentials(with("expires_at", 5000)).expiresAt, 5_000_000 - 60_000)
        // Already inside the last minute: never pushed into the past.
        XCTAssertEqual(try adapter.credentials(with("expires_in", 30)).expiresAt, 1_030_000)
        XCTAssertThrowsError(try adapter.credentials(base))
        XCTAssertThrowsError(try adapter.credentials(with("expires_in", 0)))
        XCTAssertThrowsError(try adapter.credentials(with("expires_in", .fraction(1.5))))
        XCTAssertThrowsError(try adapter.credentials(with("expires_in", 60).replacing("user", .null)))
    }

    func testContractAuthRequestsMatchTheWebClient() async throws {
        let script = Script()
        let adapter = transport(script)
        let session = try json(["access_token": "a", "refresh_token": "r2", "expires_in": 3600, "user": ["id": "u"]])
        script.expect(200, Data("{}".utf8)) { sent in
            XCTAssertEqual(sent.url?.path(), "/auth/v1/otp")
            let body = try RecordValue(json: XCTUnwrap(sent.httpBody))
            XCTAssertEqual(body["email"].text, "a@example.invalid")
            XCTAssertEqual(body["create_user"], true)
            XCTAssertEqual(body["gotrue_meta_security"]["captcha_token"].text, "synthetic-captcha-1")
            XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.key)")
        }
        try await adapter.sendCode(email: "a@example.invalid", captcha: "synthetic-captcha-1")
        script.expect(200, session) { sent in
            XCTAssertEqual(sent.url?.path(), "/auth/v1/verify")
            let body = try RecordValue(json: XCTUnwrap(sent.httpBody))
            XCTAssertEqual(body["type"].text, "email")
            XCTAssertEqual(body["token"].text, "000000")
            XCTAssertFalse(body.has("gotrue_meta_security"))
        }
        _ = try await adapter.verify(email: "a@example.invalid", code: "000000", captcha: nil)
        script.expect(200, session) { sent in
            XCTAssertEqual(sent.url?.query(), "grant_type=pkce")
            let body = try RecordValue(json: XCTUnwrap(sent.httpBody))
            XCTAssertEqual(body["auth_code"].text, "code-1")
            XCTAssertEqual(body["code_verifier"].text, "verifier-1")
        }
        _ = try await adapter.exchangeGoogle(code: "code-1", verifier: "verifier-1")
        // Only iPhone signs in with a password.
        script.expect(200, session) { sent in
            XCTAssertEqual(sent.httpMethod, "POST")
            XCTAssertEqual(sent.url?.path(), "/auth/v1/token")
            XCTAssertEqual(sent.url?.query(), "grant_type=password")
            let body = try RecordValue(json: XCTUnwrap(sent.httpBody))
            XCTAssertEqual(body, ["email": "a@example.invalid", "password": " p ", "gotrue_meta_security": ["captcha_token": "t3"]])
        }
        _ = try await adapter.signIn(email: "a@example.invalid", password: " p ", captcha: "t3")
        let authorize = try XCTUnwrap(adapter.authorizeURL(challenge: "challenge-1", scheme: "workoutguy-synthetic"))
        let items = URLComponents(url: authorize, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(authorize.path(), "/auth/v1/authorize")
        XCTAssertEqual(items.map(\.name), ["provider", "redirect_to", "code_challenge", "code_challenge_method"])
        XCTAssertEqual(items.map { $0.value ?? "" }, ["google", "workoutguy-synthetic://auth-callback", "challenge-1", "s256"])

        // Global sign-out; a refused access token is refreshed once and retried.
        let saved = SessionCredentials(account: "u", access: "old", refresh: "r1", expiresAt: 0)
        script.expect(401, Data(#"{"error_code":"session_not_found"}"#.utf8)) { sent in
            XCTAssertEqual(sent.url?.query(), "scope=global")
        }
        script.expect(200, session) { sent in XCTAssertEqual(sent.url?.query(), "grant_type=refresh_token") }
        script.expect(204, Data()) { sent in XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer a") }
        try await adapter.signOut(saved, instance: UUID())
        // A refresh token the server no longer knows has nothing left to revoke.
        script.expect(401, Data(#"{"error_code":"session_not_found"}"#.utf8))
        script.expect(400, Data(#"{"error_code":"refresh_token_not_found"}"#.utf8))
        try await adapter.signOut(saved, instance: UUID())
        XCTAssertEqual(script.remaining, 0)
    }

    /// Use the real email and PostgREST adapters over an offline HTTP script.
    /// The first page is on disk when the next GET fails.
    func testContractFirstLoadHTTP500KeepsTrainingClosedUntilRetry() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let store = try WorkoutStore(url: folder.appending(path: "workout.sqlite"))
        let script = Script()
        let environment = AccountEnvironment(remote: transport(script), vault: SyntheticMemoryVault(),
                                             captchaRequired: false, google: nil, now: { 1_000_000 })
        let account = AccountService(store: store, environment: environment, stamp: { stamp() })
        let credentials = try json(["access_token": "a", "refresh_token": "r", "expires_in": 3600, "user": ["id": "sam"]])
        let spaces = Data(#"[{"id":"personal","personal":true}]"#.utf8)
        let empty = Data("[]".utf8)
        func expect(_ path: String, _ body: Data, status: Int = 200, after: Int? = nil) {
            script.expect(status, body) { request in
                XCTAssertEqual(request.url?.path(), path)
                if let after {
                    XCTAssertEqual(request.httpMethod, "GET")
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query?.first { $0.name == "space_id" }?.value, "eq.personal")
                    XCTAssertEqual(query?.first { $0.name == "rev" }?.value, "gt.\(after)")
                }
            }
        }
        func beginSync() {
            expect("/rest/v1/rpc/my_spaces", spaces)
            expect("/rest/v1/account_records", empty)
        }
        _ = await account.start(online: true)
        expect("/auth/v1/otp", Data("{}".utf8))
        expect("/auth/v1/verify", credentials)
        expect("/rest/v1/rpc/my_spaces", spaces)
        let sent = try await account.sendCode(to: "sam@example.invalid", captcha: nil)
        let signedIn = try await account.verify(XCTUnwrap(sent.attempt).id, code: "000000", captcha: nil)
        let namespace = try XCTUnwrap(signedIn.context?.scope)

        expect("/rest/v1/rpc/my_spaces", spaces) // select the space
        expect("/auth/v1/token", credentials) // reopen with a fresh grant
        expect("/rest/v1/rpc/my_spaces", spaces)
        beginSync()
        expect("/rest/v1/records", try RecordValue.array([arrival(1, .programs, block("p"))]).jsonData(), after: 0)
        expect("/rest/v1/records", Data(), status: 500, after: 1)
        let interrupted = try await account.request(.switchSpace("personal"), from: namespace, online: true)
        XCTAssertEqual(script.remaining, 0)
        XCTAssertEqual(interrupted.phase, .ready)
        XCTAssertEqual(interrupted.context?.role, .personal)
        XCTAssertEqual(interrupted.activity, .failed(.unavailable), "say that the load stopped")
        XCTAssertTrue(interrupted.spaceLocked)
        XCTAssertNil(interrupted.trainingScope)
        XCTAssertNil(interrupted.ownerJournalScope)
        let grant = try XCTUnwrap(interrupted.context?.scope)
        let availability = try await account.perform(in: grant) { $0.spaceAvailability }
        XCTAssertEqual(availability, .locked)
        let offline = await account.sync(online: false)
        XCTAssertEqual(offline.activity, .offline)
        XCTAssertTrue(offline.spaceLocked)
        XCTAssertNil(offline.trainingScope)
        XCTAssertNil(offline.ownerJournalScope)

        beginSync()
        expect("/rest/v1/records", empty, after: 1) // resume after the saved page
        expect("/rest/v1/records", empty, after: 1) // ordinary sync round
        let settled = await account.sync(online: true)
        XCTAssertEqual(settled.activity, .idle)
        XCTAssertFalse(settled.spaceLocked)
        XCTAssertEqual(settled.trainingScope, grant)
        XCTAssertEqual(settled.ownerJournalScope, grant)
        let kept = try await account.perform(in: grant) { try $0.record(.programs, id: "p") != nil }
        XCTAssertTrue(kept)

        beginSync()
        expect("/rest/v1/records", Data(), status: 500, after: 1)
        let later = await account.sync(online: true)
        XCTAssertEqual(later.activity, .failed(.unavailable))
        XCTAssertFalse(later.spaceLocked)
        XCTAssertEqual(later.trainingScope, grant, "an already loaded space stays usable")
        XCTAssertEqual(later.ownerJournalScope, grant)
        XCTAssertEqual(script.remaining, 0)
    }

    func testContractNetworkFailuresAreOfflineOrUnavailable() async {
        await fails(.offline) { try await self.transport(Failing(.notConnectedToInternet)).sendCode(email: "a@example.invalid", captcha: nil) }
        await fails(.offline) { try await self.transport(Failing(.timedOut)).sendCode(email: "a@example.invalid", captcha: nil) }
        await fails(.unavailable) { try await self.transport(Failing(.badServerResponse)).sendCode(email: "a@example.invalid", captcha: nil) }
        do {
            try await transport(Failing(.cancelled)).sendCode(email: "a@example.invalid", captcha: nil)
            XCTFail("cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        // Wi-Fi with a login page can't show the server's certificate.
        await fails(.offline) { try await self.transport(Failing(.serverCertificateUntrusted)).sendCode(email: "a@example.invalid", captcha: nil) }
        // Its page, or a proxy's, never ends the session, whatever the status.
        let saved = SessionCredentials(account: "u", access: "t", refresh: "r", expiresAt: 1)
        for status in [200, 401, 403, 511] {
            let portal = Script()
            portal.expect(status, Data("<html>".utf8))
            await fails(.unavailable) { try await self.transport(portal).resume(saved) }
        }
        // Success that is not JSON is unavailable, never an empty success.
        let script = Script()
        script.expect(200, Data("<html>".utf8))
        await fails(.unavailable) {
            try await self.transport(script).lifecycle(.membership, space: ShownSpace(owner: .account("u"), id: "s"), access: "t")
        }
    }

    func testLiveSyncIsOnButNeedsTheBuildsSettings() throws {
        XCTAssertTrue(LiveSync.isEnabled)
        XCTAssertNil(LiveSyncConfiguration(info: [:]))
        // The app's plist in a build without ios/Accounts.xcconfig, such as every Debug build.
        XCTAssertNil(LiveSyncConfiguration(info: [
            "WorkoutSyncURL": "https://", "WorkoutSyncAnonKey": "", "WorkoutSyncCaptcha": "", "WorkoutSyncGoogle": "",
            "WorkoutSyncApple": "NO", "WorkoutSyncCallbackScheme": "s",
        ]))
        var info: [String: Any] = ["WorkoutSyncURL": "https://synthetic.invalid", "WorkoutSyncAnonKey": "k",
                                   "WorkoutSyncCallbackScheme": "s", "WorkoutSyncCaptcha": false]
        let configured = try XCTUnwrap(LiveSyncConfiguration(info: info))
        XCTAssertTrue(try AccountEnvironment.live(configured, namespace: UUID(), now: { 0 }).isConfigured)
        info["WorkoutSyncURL"] = "http://synthetic.invalid"
        XCTAssertNil(LiveSyncConfiguration(info: info), "https only")
    }

    func testGoogleUsesTheRegisteredIPhoneCallback() throws {
        let scheme = "dev.integratedsoftware.workoutguy"
        var info: [String: Any] = ["WorkoutSyncURL": "https://synthetic.invalid", "WorkoutSyncAnonKey": "k",
                                   "WorkoutSyncCallbackScheme": scheme, "WorkoutSyncGoogle": "YES",
                                   "WorkoutSyncCaptcha": true]
        XCTAssertNil(LiveSyncConfiguration(info: info), "Google needs a registered scheme")
        info["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["unrelated"]]]
        XCTAssertNil(LiveSyncConfiguration(info: info))
        info["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["unrelated"]], ["CFBundleURLSchemes": [scheme]]]
        let config = try XCTUnwrap(LiveSyncConfiguration(info: info))
        XCTAssertTrue(config.google)
        let url = try XCTUnwrap(transport(Script()).authorizeURL(challenge: "fixture", scheme: config.callbackScheme))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let redirects = items.filter { $0.name == "redirect_to" }.compactMap(\.value)
        XCTAssertEqual(redirects, ["dev.integratedsoftware.workoutguy://auth-callback"])
        let redirect = try XCTUnwrap(redirects.first)
        let callback = try XCTUnwrap(URL(string: redirect + "?code=fixture-code"))
        XCTAssertEqual(GoogleCallback.parse(callback, scheme: config.callbackScheme), .code("fixture-code"))
        let live = try AccountEnvironment.live(config, namespace: UUID(), now: { 0 })
        XCTAssertEqual(live.google?.callbackScheme, scheme)
        for reserved in ["http", "https"] {
            info["WorkoutSyncCallbackScheme"] = reserved
            info["CFBundleURLTypes"] = [["CFBundleURLSchemes": [reserved]]]
            XCTAssertNil(LiveSyncConfiguration(info: info))
        }
    }

    func testLiveSyncRequiresAnExplicitCaptchaAnswer() throws {
        var info: [String: Any] = ["WorkoutSyncURL": "https://synthetic.invalid", "WorkoutSyncAnonKey": "k",
                                   "WorkoutSyncCallbackScheme": "s"]
        XCTAssertNil(LiveSyncConfiguration(info: info), "missing CAPTCHA policy")
        for invalid: Any in ["", "false", "yes", "$(WORKOUT_SYNC_CAPTCHA)", 0, 1, NSNull()] as [Any] {
            info["WorkoutSyncCaptcha"] = invalid
            XCTAssertNil(LiveSyncConfiguration(info: info))
        }
        for (value, required) in [(true, true), (false, false), ("YES", true), ("NO", false)] as [(Any, Bool)] {
            info["WorkoutSyncCaptcha"] = value
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            let decoded = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            let plist = try XCTUnwrap(decoded as? [String: Any])
            XCTAssertEqual(try XCTUnwrap(LiveSyncConfiguration(info: plist)).captchaRequired, required)
        }
    }
}

private extension RecordValue {
    func replacing(_ field: String, _ value: RecordValue) -> RecordValue {
        guard case .object(var fields) = self else { return self }
        fields[RecordKey(field)] = value
        return .object(fields)
    }
}
