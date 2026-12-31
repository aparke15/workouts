#if os(macOS) && WORKOUT_SIGN_IN_REHEARSAL
import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore
@testable import WorkoutSync

/// Run only from scripts/ios-library/sign-in.test.ts. The web runner owns
/// the disposable database and verifies the exact rows after Swift exits.
final class MixedClientSignInTests: XCTestCase {
    private func transport() throws -> SupabaseSessionTransport {
        XCTAssertFalse(LiveSync.isEnabled)
        let port = try XCTUnwrap(ProcessInfo.processInfo.environment["WORKOUT_LOOPBACK_PORT"].flatMap { UInt16($0) })
        guard port > 0 else { throw URLError(.badURL) }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))
        return SupabaseSessionTransport(base: url, key: "fake-anon-key", http: URLSessionExchange(),
                                        now: { 1_000_000 })
    }

    private func databaseURL() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder.appending(path: "phone.sqlite")
    }

    func testSignedInWebPeer() async throws {
        let environment = AccountEnvironment(remote: try transport(), vault: SyntheticMemoryVault(),
                                             captchaRequired: true, google: nil, now: { 1_000_000 })
        let url = try databaseURL()
        func open() throws -> AccountService {
            let store = try WorkoutStore(url: url)
            return AccountService(store: store, environment: environment, stamp: { stamp() })
        }

        let phone = try open()
        let start = await phone.start(online: true)
        XCTAssertEqual(start.phase, .signedOut)
        let sent = try await phone.sendCode(to: "web-peer@example.invalid", captcha: "synthetic-captcha-phone-send")
        let attempt = try XCTUnwrap(sent.attempt)
        // Only the server has seen this answer, during the browser sign-in.
        // A rejection must leave the email attempt available for a fresh check.
        do {
            _ = try await phone.verify(attempt.id, code: "123456", captcha: "synthetic-captcha-web-send")
            XCTFail("the server accepted the browser's spent answer")
        } catch AccountError.captchaRequired {}
        do {
            _ = try await phone.verify(attempt.id, code: "000000", captcha: "synthetic-captcha-phone-wrong")
            XCTFail("the server accepted an invalid code")
        } catch AccountError.invalidCode {}
        _ = try await phone.verify(attempt.id, code: "123456", captcha: "synthetic-captcha-phone-verify")
        let loaded = await phone.sync(online: true)
        let scope = try XCTUnwrap(loaded.trainingScope)
        XCTAssertEqual(loaded.context?.role, .personal)
        XCTAssertEqual(loaded.activity, .idle)
        XCTAssertEqual(loaded.pending, 0)

        // Both edits use the app's commands and stay local until a new
        // coordinator resumes the stored session and renews its grant.
        let offline = await phone.sync(online: false)
        XCTAssertEqual(offline.trainingScope, scope)
        try await phone.perform(in: scope) { tx in
            var edit = try tx.programEdit("web-p", reviewing: tx.programLineup())
            XCTAssertEqual(edit.name, "Web plan")
            edit.name = "Phone plan"
            try tx.saveProgramEdit(edit, stamp("program", 30))
            let preferences = try tx.accountPreferences()
            XCTAssertEqual(preferences.unit, "kg")
            XCTAssertEqual(preferences.countdown, 5)
            try tx.changePreference(.countdown(10), reviewing: preferences, stamp("setting", 30))
            XCTAssertEqual(try tx.syncBacklog().pending, 2)
        }

        let reopened = try open()
        let offlineLaunch = await reopened.start(online: false)
        XCTAssertEqual(offlineLaunch.activity, .offline)
        XCTAssertEqual(offlineLaunch.trainingScope?.shown, scope.shown)
        XCTAssertEqual(offlineLaunch.pending, 2)
        let synced = await reopened.sync(online: true)
        let restored = try XCTUnwrap(synced.trainingScope)
        XCTAssertEqual(restored.shown, scope.shown)
        XCTAssertEqual(synced.activity, .idle)
        XCTAssertEqual(synced.pending, 0)
        XCTAssertEqual(synced.refused, 0)
        try await reopened.perform(in: restored) { tx in
            XCTAssertEqual(try tx.programEdit("web-p", reviewing: tx.programLineup()).name, "Phone plan")
            XCTAssertEqual(try tx.accountPreferences().countdown, 10)
        }
    }

    /// Receive the fake provider's redirect without opening a browser or
    /// asking macOS to handle the app's custom URL scheme.
    private final class StopRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    func testGoogleCallbackCreatesSeparatePersonalSpaceAndSignsOut() async throws {
        let remote = try transport()
        let scheme = "workout-rehearsal"
        let vault = SyntheticMemoryVault()
        let environment = AccountEnvironment(
            remote: remote, vault: vault, captchaRequired: false,
            google: (scheme, { remote.authorizeURL(challenge: $0, scheme: scheme) }), now: { 1_000_000 })
        let phone = AccountService(store: try WorkoutStore(url: databaseURL()), environment: environment,
                                   stamp: { stamp() })
        let start = await phone.start(online: true)
        XCTAssertEqual(start.phase, .signedOut)
        let request = try await phone.beginGoogle()
        guard request.url.scheme == "http", request.url.host == "127.0.0.1", request.url.port == remote.base.port
        else { return XCTFail("authorization must stay on the local test server") }
        let browser = URLSession(configuration: .ephemeral)
        defer { browser.invalidateAndCancel() }
        let (_, response) = try await browser.data(for: URLRequest(url: request.url), delegate: StopRedirects())
        let redirect = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(redirect.statusCode, 302)
        let location = try XCTUnwrap(redirect.value(forHTTPHeaderField: "Location"))
        let callback = try XCTUnwrap(URL(string: location))
        XCTAssertEqual(callback.scheme, request.callbackScheme)
        let signedIn = try await phone.finishGoogle(request.attempt, callback: callback)
        XCTAssertEqual(signedIn.phase, .ready)
        do {
            _ = try await phone.finishGoogle(request.attempt, callback: callback)
            XCTFail("callback was accepted twice")
        } catch AccountError.staleAttempt {}

        let first = await phone.sync(online: true)
        let account = try XCTUnwrap(first.context)
        XCTAssertTrue(account.accountTypeKnown)
        XCTAssertNil(account.accountType)
        XCTAssertNil(first.trainingScope)
        let chosen = try await phone.chooseAccountType(.individual, from: account.scope)
        XCTAssertEqual(chosen.context?.accountType, .individual)
        let personal = try await phone.openPersonalSpace(from: account.scope, online: true)
        let grant = try XCTUnwrap(personal.trainingScope)
        XCTAssertEqual(personal.context?.role, .personal)
        try await phone.perform(in: grant) { tx in
            XCTAssertNil(try tx.record(.programs, id: "web-p"))
            XCTAssertNil(try tx.accountPreferences().explicitUnit)
        }
        let ended = try await phone.signOut(discardUnsent: false, online: true)
        XCTAssertEqual(ended.phase, .signedOut)
        XCTAssertNil(ended.trainingScope)
        XCTAssertNil(try vault.load())
    }
}
#endif
