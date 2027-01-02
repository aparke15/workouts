import os
import XCTest
import WorkoutDomain
@testable import WorkoutStore
@testable import WorkoutSync

/// Sign in with Apple over the synthetic account server and a scripted HTTP
/// exchange. Nothing here reaches Apple or Supabase.
final class AppleSignInTests: XCTestCase {
    private struct IDs: IDSource {
        let counter = OSAllocatedUnfairLock(initialState: 0)
        func nextID() -> String { counter.withLock { $0 += 1; return "generated-\($0)" } }
    }

    private struct Reply: HTTPExchange {
        let status: Int, body: String
        let sent = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            sent.withLock { $0.append(request) }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private let ids = IDs()

    private func folder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func server(apple: Bool = true) -> SyntheticAccountServer {
        var options = SyntheticAccountServer.Options()
        options.apple = apple
        return SyntheticAccountServer(options: options, now: { 1_000 })
    }

    private func open(_ remote: SyntheticAccountServer, _ dir: URL) async throws -> (AccountService, WorkoutStore) {
        let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
        let account = AccountService(store: store, environment: .synthetic(remote, folder: dir),
                                     stamp: { [ids] in TrainingWrite(at: 1_000, ids: ids) })
        _ = await account.start(online: true)
        return (account, store)
    }

    private func signIn(_ account: AccountService) async throws -> AccountSnapshot {
        let request = try await account.beginApple()
        _ = try await account.finishApple(request.attempt, token: SyntheticAccountServer.appleToken(nonce: request.nonce))
        return await account.sync(online: true)
    }

    private func fails(_ expected: AccountError, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("unexpected success", line: line) }
        catch { XCTAssertEqual(error as? AccountError, expected, "\(error)", line: line) }
    }

    private func localProgram(_ store: WorkoutStore) async throws {
        _ = try await store.command(in: .local) {
            try $0.put(.programs, payload: #"{"id":"mine","name":"Mine","weeks":1,"isTemplate":false,"updatedAt":1}"#)
        }
    }

    func testAppleGetsTheHashAndEachAttemptWorksOnce() async throws {
        let remote = server(), (account, _) = try await open(remote, folder())
        let first = try await account.beginApple()
        XCTAssertEqual(first.nonce.count, 64)
        XCTAssertTrue(first.nonce.allSatisfy(\.isHexDigit))
        await fails(.cancelled) { _ = try await account.finishApple(first.attempt, token: nil) }
        await fails(.staleAttempt) {
            _ = try await account.finishApple(first.attempt, token: SyntheticAccountServer.appleToken(nonce: first.nonce))
        }
        let second = try await account.beginApple()
        XCTAssertNotEqual(first.nonce, second.nonce)
        // A token made for an older request carries the wrong hash.
        await fails(.unavailable) {
            _ = try await account.finishApple(second.attempt, token: SyntheticAccountServer.appleToken(nonce: first.nonce))
        }
        let after = await account.snapshot()
        XCTAssertEqual(after.phase, .signedOut)
        XCTAssertNil(after.attempt)
        let ready = try await signIn(account)
        XCTAssertEqual(ready.phase, .ready)
        XCTAssertEqual(ready.identity, SignInIdentity(appleOnly: true, appleUser: SyntheticAccountServer.appleUser))
    }

    func testAppleIsRefusedWhereTheBuildCannotUseIt() async throws {
        let (account, _) = try await open(server(apple: false), folder())
        let start = await account.snapshot()
        XCTAssertFalse(start.appleAvailable)
        await fails(.notConfigured) { _ = try await account.beginApple() }
    }

    /// Hiding the address makes a second account for someone who has one.
    /// Nothing may move into it until they say it's the one they want.
    func testNewAppleAccountTakesNothingUntilChosen() async throws {
        let remote = server(), (account, store) = try await open(remote, folder())
        try await localProgram(store)
        let asked = try await signIn(account)
        XCTAssertTrue(asked.newAppleAccount)
        XCTAssertNil(asked.trainingScope)
        XCTAssertFalse(remote.events.contains("push"))

        let back = try await account.signOut(discardUnsent: false, online: true)
        XCTAssertEqual(back.phase, .signedOut)
        XCTAssertEqual(back.localTraining, .moves)
        let kept = try await store.withWriter { try $0.integer("SELECT count(*) FROM records WHERE owner = 'anonymous'") }
        XCTAssertEqual(kept, 1)

        // The way they signed in before takes the program along.
        let sent = try await account.sendCode(to: "a@example.invalid", captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        _ = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
        let old = await account.sync(online: true)
        XCTAssertFalse(old.newAppleAccount)
        let scope = try XCTUnwrap(old.trainingScope)
        XCTAssertEqual(scope.shown.id, "space-a")
        let moved = try await account.perform(in: scope) { try $0.record(.programs, id: "mine") != nil }
        XCTAssertTrue(moved)
    }

    func testChoosingTheAccountTypeKeepsTheAppleAccountAndMovesTheProgram() async throws {
        for type in [AccountType.individual, .trainer] {
            let remote = server(), (account, store) = try await open(remote, folder())
            try await localProgram(store)
            let asked = try await signIn(account)
            let chosen = try await account.chooseAccountType(type, from: XCTUnwrap(asked.context?.scope))
            XCTAssertFalse(chosen.newAppleAccount)
            let ready = await account.sync(online: true)
            let scope = try XCTUnwrap(ready.trainingScope)
            let moved = try await account.perform(in: scope) { try $0.record(.programs, id: "mine") != nil }
            XCTAssertTrue(moved)
        }
    }

    func testRemovedAppleAccessClosesOnlyThatPersonsAccountAndKeepsEdits() async throws {
        let remote = server(), dir = try folder(), (account, _) = try await open(remote, dir)
        let asked = try await signIn(account)
        _ = try await account.chooseAccountType(.individual, from: XCTUnwrap(asked.context?.scope))
        let opened = try await account.openPersonalSpace(from: XCTUnwrap(asked.context?.scope), online: true)
        let scope = try XCTUnwrap(opened.trainingScope)
        remote.setOnline(false)
        try await account.perform(in: scope) {
            _ = try $0.write(.programs, ["id": "late", "name": "Late", "weeks": 1, "isTemplate": false, "updatedAt": 20])
        }
        remote.setOnline(true)

        let other = await account.appleAccessRemoved(user: "someone-else")
        XCTAssertEqual(other.phase, .ready)
        let closed = await account.appleAccessRemoved(user: SyntheticAccountServer.appleUser)
        XCTAssertEqual(closed.phase, .locked(.signInAgain))
        XCTAssertNil(closed.trainingScope)
        XCTAssertNil(closed.identity)
        XCTAssertEqual(remote.events.last, "signOut", "the server session ends too")

        // Another person can't take the edits over. The same one gets them back.
        let sent = try await account.sendCode(to: "b@example.invalid", captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        await fails(.otherAccount) { _ = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil) }
        let again = try await signIn(account)
        let back = try XCTUnwrap(again.trainingScope)
        let kept = try await account.perform(in: back) { try $0.record(.programs, id: "late") != nil }
        XCTAssertTrue(kept)
        XCTAssertEqual(again.pending, 0)
    }

    func testRemovedAppleAccessLeavesAnAccountWithAnotherWayInOpen() async throws {
        let remote = server(), (account, _) = try await open(remote, folder())
        let sent = try await account.sendCode(to: "a@example.invalid", captcha: nil)
        let attempt = try XCTUnwrap(sent.attempt)
        _ = try await account.verify(attempt.id, code: SyntheticAccountServer.code, captcha: nil)
        let result = await account.appleAccessRemoved(user: SyntheticAccountServer.appleUser)
        XCTAssertEqual(result.phase, .ready)
        XCTAssertFalse(remote.events.contains("signOut"))
    }

    /// Whatever Apple or the server says, the deletion must be able to go on.
    private func appleSpace(_ remote: SyntheticAccountServer, _ dir: URL) async throws -> AccountService {
        let (account, _) = try await open(remote, dir)
        let new = try await signIn(account)
        _ = try await account.chooseAccountType(.individual, from: XCTUnwrap(new.context?.scope))
        _ = try await account.openPersonalSpace(from: XCTUnwrap(new.context?.scope), online: true)
        return account
    }

    /// Offline opening shows the saved space before any request. How the
    /// person signs in has to come with it, or removed access goes unnoticed.
    func testARelaunchKnowsTheAppleIdentityOnlineAndOffline() async throws {
        let remote = server(), dir = try folder()
        _ = try await appleSpace(remote, dir)
        let expected = SignInIdentity(appleOnly: true, appleUser: SyntheticAccountServer.appleUser)
        for online in [true, false] {
            remote.setOnline(online)
            let store = try WorkoutStore(url: dir.appending(path: "w.sqlite"))
            let again = AccountService(store: store, environment: .synthetic(remote, folder: dir),
                                       stamp: { [ids] in TrainingWrite(at: 1_000, ids: ids) })
            let opened = await again.start(online: online)
            XCTAssertNotNil(opened.trainingScope, "online: \(online)")
            XCTAssertEqual(opened.identity, expected, "online: \(online)")
            let synced = await again.sync(online: online)
            XCTAssertEqual(synced.identity, expected, "online: \(online)")
            guard !online else { continue }
            let closed = await again.appleAccessRemoved(user: SyntheticAccountServer.appleUser)
            XCTAssertEqual(closed.phase, .locked(.signInAgain))
            XCTAssertNil(closed.context)
        }
    }

    /// A session saved before the app kept identities learns it by renewing.
    func testARenewalTellsTheAccountHowThePersonSignsIn() async throws {
        let remote = server(), dir = try folder()
        _ = try await appleSpace(remote, dir)
        let vault = try XCTUnwrap(AccountEnvironment.synthetic(remote, folder: dir).vault)
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(vault.load())) as? [String: Any])
        var credentials = try XCTUnwrap(saved["credentials"] as? [String: Any])
        XCTAssertNotNil(credentials.removeValue(forKey: "identity"))
        saved["credentials"] = credentials
        try vault.save(JSONSerialization.data(withJSONObject: saved))

        let (again, _) = try await open(remote, dir)
        let opened = await again.snapshot()
        XCTAssertNotNil(opened.trainingScope)
        XCTAssertNil(opened.identity)
        let synced = await again.sync(online: true)
        XCTAssertEqual(synced.identity?.appleUser, SyntheticAccountServer.appleUser)
    }

    /// The session ended while a leave waited for its answer. One Apple
    /// sign-in gets the answer and opens what is left.
    func testAnUnansweredLeaveIsAnsweredByTheNextAppleSignIn() async throws {
        for accepted in [true, false] {
            let remote = server(), dir = try folder()
            let account = try await appleSpace(remote, dir)
            remote.mutate {
                $0.memberships[SyntheticAccountServer.appleAccount]?.append(.init(id: "space-coach", role: "client"))
                $0.places = ["space-coach": .init(name: "Casey", trainer: "coach@example.invalid", members: 2)]
            }
            let listed = await account.sync(online: true)
            let client = try XCTUnwrap(listed.context?.spaces.first { $0.id == "space-coach" })
            let shown = try await account.request(.switchSpace(client.id), from: XCTUnwrap(listed.context?.scope), online: true)
            remote.disruptNextDeparture(.request)
            _ = try? await account.depart(.leave, membership: XCTUnwrap(client.membership),
                                          from: XCTUnwrap(shown.context?.scope), online: true)
            remote.setOnline(true)
            remote.revokeSessions()
            let ended = await account.sync(online: true)
            XCTAssertEqual(ended.phase, .locked(.signInAgain))
            XCTAssertEqual(ended.departure?.answer, .waiting)
            if !accepted { remote.disruptNextDeparture(.refusal) }

            let request = try await account.beginApple()
            let opened = try await account.finishApple(request.attempt, token: SyntheticAccountServer.appleToken(nonce: request.nonce))
            XCTAssertEqual(opened.phase, .ready)
            XCTAssertEqual(opened.departure?.answer, accepted ? .accepted : .refused)
            XCTAssertEqual(opened.identity?.appleUser, SyntheticAccountServer.appleUser)
        }
    }

    /// The same for a deletion that never arrived: signing in finishes it.
    func testAnUnansweredDeletionIsFinishedByTheNextAppleSignIn() async throws {
        let remote = server(), dir = try folder()
        let account = try await appleSpace(remote, dir)
        let open = await account.sync(online: true)
        remote.failNextDeletion(.loseRequest)
        remote.goOfflineAfterDeletion()
        _ = try await account.deleteAccount(from: XCTUnwrap(open.context?.scope), online: true)
        remote.revokeSessions()
        remote.setOnline(true)
        let ended = await account.sync(online: true)
        XCTAssertEqual(ended.phase, .deleting(.signIn))

        let request = try await account.beginApple()
        let gone = try await account.finishApple(request.attempt, token: SyntheticAccountServer.appleToken(nonce: request.nonce))
        XCTAssertEqual(gone.phase, .signedOut)
        XCTAssertTrue(gone.accountDeleted)
        XCTAssertNil(gone.identity)
    }

    func testRevokingBeforeADeletionNeverEndsTheSession() async throws {
        let remote = server(), (account, _) = try await open(remote, folder())
        let asked = try await signIn(account)
        let scope = try XCTUnwrap(asked.context?.scope)
        let closed = await account.revokeApple(code: nil, from: scope)
        XCTAssertEqual(closed, .byHand)
        XCTAssertFalse(remote.events.contains("revokeApple"))
        let other = await account.revokeApple(code: "another-apple-account", from: scope)
        XCTAssertEqual(other, .byHand)
        remote.setOnline(false)
        let offline = await account.revokeApple(code: SyntheticAccountServer.appleCode, from: scope)
        XCTAssertEqual(offline, .byHand)
        remote.setOnline(true)
        let done = await account.revokeApple(code: SyntheticAccountServer.appleCode, from: scope)
        XCTAssertEqual(done, .revoked)
        let still = await account.sync(online: true)
        XCTAssertEqual(still.phase, .ready)
        _ = try await account.signOut(discardUnsent: false, online: true)
        let late = await account.revokeApple(code: SyntheticAccountServer.appleCode, from: scope)
        XCTAssertEqual(late, .byHand)
    }

    // MARK: the live adapter

    private func adapter(_ http: Reply) -> SupabaseSessionTransport {
        SupabaseSessionTransport(base: URL(string: "https://synthetic.invalid")!, key: "public", http: http, now: { 1_000 })
    }

    func testLiveAppleExchangeSendsTheRawNonceAndReadsTheIdentity() async throws {
        let http = Reply(status: 200, body: #"{"access_token":"a","refresh_token":"r","expires_in":3600,"user":{"id":"u","email":"x@privaterelay.appleid.com","app_metadata":{"provider":"apple","providers":["apple"]},"identities":[{"identity_id":"row","id":"apple-1","provider":"apple","identity_data":{"sub":"apple-1"}}]}}"#)
        let session = try await adapter(http).exchangeApple(token: "id-token", nonce: "raw")
        XCTAssertEqual(session.identity, SignInIdentity(appleOnly: true, appleUser: "apple-1"))
        let sent = try XCTUnwrap(http.sent.withLock { $0.first })
        XCTAssertEqual(sent.url?.absoluteString, "https://synthetic.invalid/auth/v1/token?grant_type=id_token")
        XCTAssertEqual(try RecordValue(json: XCTUnwrap(sent.httpBody)),
                       ["provider": "apple", "id_token": "id-token", "nonce": "raw"])
        // The hash Apple puts in its token, as Supabase works it out from "raw".
        XCTAssertEqual(AppleChallenge.hash("raw"), "d7439bee24773bcbfa2d0a97947ee36227b10d1022b1a55847e928965bb6bfde")
    }

    func testLiveIdentityNeedsEveryProviderToBeApple() throws {
        func identity(_ json: String) throws -> SignInIdentity? {
            SupabaseSessionTransport.identity(try RecordValue(json: Data(json.utf8)))
        }
        let linked = #"{"app_metadata":{"providers":["email","apple"]},"identities":[{"provider":"apple","id":"apple-1"}]}"#
        XCTAssertEqual(try identity(linked), SignInIdentity(appleOnly: false, appleUser: "apple-1"))
        XCTAssertNil(try identity(#"{"id":"u"}"#))
        let known = SessionCredentials(account: "u", access: "a", refresh: "r", expiresAt: 1,
                                       identity: SignInIdentity(appleOnly: true, appleUser: "apple-1"))
        let renewed = SessionCredentials(account: "u", access: "b", refresh: "s", expiresAt: 2)
        XCTAssertEqual(renewed.keeping(known).identity, known.identity)
        XCTAssertEqual(renewed.keeping(known).access, "b")
        XCTAssertNil(SessionCredentials(account: "v", access: "b", refresh: "s", expiresAt: 2).keeping(known).identity)
        // A session saved before this field existed still opens.
        let saved = try JSONDecoder().decode(SessionCredentials.self,
                                             from: Data(#"{"account":"u","access":"a","refresh":"r","expiresAt":1}"#.utf8))
        XCTAssertNil(saved.identity)
    }

    func testLiveRevocationAsksTheFunctionAndReadsOnlyItsVerdict() async throws {
        for (status, body, expected) in [(200, #"{"revoked":true}"#, true), (200, #"{"revoked":false}"#, false)] {
            let http = Reply(status: status, body: body)
            let result = try await adapter(http).revokeApple(code: "code-1", access: "session")
            XCTAssertEqual(result, expected)
            let sent = try XCTUnwrap(http.sent.withLock { $0.first })
            XCTAssertEqual(sent.url?.absoluteString, "https://synthetic.invalid/functions/v1/apple-revoke")
            XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer session")
            XCTAssertEqual(try RecordValue(json: XCTUnwrap(sent.httpBody)), ["code": "code-1"])
        }
        do {
            _ = try await adapter(Reply(status: 404, body: "")).revokeApple(code: "c", access: "s")
            XCTFail("not deployed")
        } catch { XCTAssertEqual(error as? SessionError, .unavailable) }
    }

    func testAppleShowsOnlyInABuildWithItsSetting() throws {
        var info: [String: Any] = ["WorkoutSyncURL": "https://synthetic.invalid", "WorkoutSyncAnonKey": "k",
                                   "WorkoutSyncCallbackScheme": "s", "WorkoutSyncCaptcha": false]
        for (value, expected) in [(nil, false), ("NO", false), ("", false), ("YES", true)] as [(String?, Bool)] {
            info["WorkoutSyncApple"] = value
            XCTAssertEqual(try XCTUnwrap(LiveSyncConfiguration(info: info)).apple, expected)
        }
    }

    func testHiddenAddressIsNeverATrainersName() {
        let hidden = "Abc123@PrivateRelay.appleid.com"
        XCTAssertEqual(AccountSpace(id: "s", role: .client, trainerEmail: hidden).title, "Training with your trainer")
        XCTAssertEqual(AccountSpace(id: "s", role: .client, trainerEmail: "coach@example.invalid").title,
                       "Training with coach@example.invalid")
        let space = CoachingSpace(id: "s", name: "", role: .client, personal: false, trainerEmail: hidden, members: 2)
        XCTAssertEqual(space.label, "training with your trainer")
        XCTAssertEqual(space.counterpart, "your trainer")
        XCTAssertEqual(HiddenEmail.detail(hidden), "Hidden email Abc123")
        XCTAssertNil(HiddenEmail.detail("coach@example.invalid"))
        XCTAssertFalse(HiddenEmail.matches("a@privaterelay.appleid.com.example.invalid"))
    }
}
