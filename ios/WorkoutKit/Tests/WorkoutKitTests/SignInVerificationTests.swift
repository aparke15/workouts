import Foundation
import WorkoutSync
import XCTest

final class SignInVerificationTests: XCTestCase {
    private let host = "verification.example.invalid"
    private func settings(host: String, key: String = "synthetic_K-1") -> SignInVerification? {
        SignInVerification(info: ["WorkoutSyncVerificationHost": host, "WorkoutSyncTurnstileSiteKey": key])
    }

    func testLiveSyncVerificationNeedsAnExplicitHostAndPublicKey() throws {
        XCTAssertFalse(LiveSync.isEnabled)
        XCTAssertNil(SignInVerification(info: [:]))
        XCTAssertNil(SignInVerification(info: ["WorkoutSyncVerificationHost": host]))
        for bad in ["", "localhost", ".invalid", "a..invalid", "-a.invalid", "host.invalid.",
                    "host.invalid/auth", "host.invalid?", "host.invalid#fragment", "host.invalid:8000",
                    "https://host.invalid", "host.invalid@other.invalid", "a%2fb.invalid", "host.invalid\n"] {
            XCTAssertNil(settings(host: bad))
        }
        for key in ["", "$(UNSET)", "a b", "a\nb", String(repeating: "x", count: 257)] {
            XCTAssertNil(settings(host: host, key: key))
        }
        let page = try XCTUnwrap(settings(host: host))
        XCTAssertEqual(page.page.absoluteString, "https://verification.example.invalid/iphone-verification/")
        XCTAssertEqual(page.siteKey, "synthetic_K-1")
    }

    func testLiveSyncVerificationRequiresTheExpectedTopLevelDocument() throws {
        let page = try XCTUnwrap(settings(host: host))
        func accepts(_ url: URL?, main: Bool = true, scheme: String = "https",
                     from: String? = nil, port: Int = 443) -> Bool {
            page.acceptsMessage(mainFrame: main, pageURL: url, scheme: scheme, host: from ?? host, port: port)
        }
        XCTAssertTrue(accepts(page.page))
        XCTAssertTrue(accepts(page.page, port: 0))
        XCTAssertFalse(accepts(nil))
        XCTAssertFalse(accepts(page.page.appending(path: "other")))
        XCTAssertFalse(accepts(page.page, main: false))
        XCTAssertFalse(accepts(page.page, from: "challenges.cloudflare.com"))
        XCTAssertFalse(accepts(page.page, from: host + ".other.invalid"))
        XCTAssertFalse(accepts(page.page, scheme: "http"))
        XCTAssertFalse(accepts(page.page, port: 8443))
    }
}
