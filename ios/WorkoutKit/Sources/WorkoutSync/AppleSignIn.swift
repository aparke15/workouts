import CryptoKit
import Foundation

/// How the signed-in person gets into this account, from the user object the
/// auth server returns with each session. It holds no token and no address.
public struct SignInIdentity: Codable, Sendable, Equatable {
    /// Apple is the only way in, so losing Apple access closes the account.
    public let appleOnly: Bool
    /// Apple's identifier for this person, for its credential state check.
    public let appleUser: String?

    public init(appleOnly: Bool, appleUser: String?) {
        self.appleOnly = appleOnly
        self.appleUser = appleUser
    }
}

/// One Sign in with Apple attempt for the app to present. Apple gets this
/// SHA-256. The raw value stays in WorkoutSync until the exchange.
public struct AppleRequest: Sendable, Equatable {
    public let attempt: UUID
    public let nonce: String
}

/// What the server did about Apple's access before an account is deleted.
public enum AppleRevocation: Sendable, Equatable {
    case revoked
    /// Nothing was revoked. Delete the account anyway and show the person
    /// `AppleAccess.help`, as Apple's TN3194 asks.
    case byHand
}

public enum AppleAccess {
    /// Apple's steps to stop using Sign in with Apple for an app.
    public static let help = URL(string: "https://support.apple.com/102571")!
}

package struct AppleChallenge: Sendable {
    package let state: UUID
    package let nonce: String

    static func hash(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
