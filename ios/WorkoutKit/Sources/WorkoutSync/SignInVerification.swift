import Foundation

/// Public settings for the dedicated Turnstile page. The service secret
/// stays at the identity provider. Never accept a host from a callback.
public struct SignInVerification: Equatable, Sendable {
    public let page: URL
    public let siteKey: String

    public init?(info: [String: Any]) {
        guard let host = info["WorkoutSyncVerificationHost"] as? String, host.utf8.count <= 253,
              host.contains("."), host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  (1...63).contains($0.utf8.count) && $0.first != "-" && $0.last != "-" &&
                  $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }),
              let url = URL(string: "https://\(host)/iphone-verification/"),
              let key = info["WorkoutSyncTurnstileSiteKey"] as? String,
              (1...256).contains(key.utf8.count),
              key.range(of: #"[^a-zA-Z0-9_-]"#, options: .regularExpression) == nil else { return nil }
        page = url
        siteKey = key
    }

    public func acceptsMessage(mainFrame: Bool, pageURL: URL?, scheme: String, host: String, port: Int) -> Bool {
        mainFrame && pageURL == page && scheme == "https" && host == page.host && (port == 0 || port == 443)
    }
}
