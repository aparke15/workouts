import AuthenticationServices
import SwiftUI
import WorkoutSync

/// Apple's own button, so its logo, wording and translation stay Apple's.
struct AppleSignInButton: UIViewRepresentable {
    /// White on dark pages, black on light ones, as Apple's guidelines ask.
    let light: Bool
    let action: () -> Void

    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(authorizationButtonType: .continue,
                                                  authorizationButtonStyle: light ? .black : .white)
        button.cornerRadius = 12
        button.accessibilityIdentifier = "signIn.apple"
        button.addTarget(context.coordinator, action: #selector(Target.press), for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
        context.coordinator.action = action
        button.isEnabled = context.environment.isEnabled
    }

    func makeCoordinator() -> Target { Target(action) }

    @MainActor final class Target: NSObject {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func press() { action() }
    }
}

/// What Apple's sheet returned. The token signs in, the code ends access.
struct AppleAuthorization {
    let token: String?
    let code: String?
}

/// Apple's sheet and its credential check. Only WorkoutSync reads the results.
@MainActor
enum AppleSheet {
    /// Nil when the person closed the sheet.
    static func authorize(_ controller: AuthorizationController, nonce: String? = nil) async throws -> AppleAuthorization? {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        // The address only. The app never shows a name, so it doesn't ask for one.
        request.requestedScopes = nonce == nil ? [] : [.email]
        request.nonce = nonce
        do {
            guard case .appleID(let credential) = try await controller.performRequest(request) else {
                throw AccountError.unavailable
            }
            func text(_ data: Data?) -> String? { data.flatMap { String(data: $0, encoding: .utf8) } }
            return AppleAuthorization(token: text(credential.identityToken), code: text(credential.authorizationCode))
        } catch let error as ASAuthorizationError {
            switch error.code {
            case .canceled: return nil
            // iOS reports a phone without an Apple Account this way.
            case .unknown, .notInteractive: throw AccountError.appleAccountMissing
            default: throw AccountError.unavailable
            }
        }
    }

    /// Only a clear "revoked" counts. "Not found" also means a different
    /// Apple Account on this phone, and an error means nothing.
    static func accessRemoved(user: String) async -> Bool {
        (try? await ASAuthorizationAppleIDProvider().credentialState(forUserID: user)) == .revoked
    }
}
