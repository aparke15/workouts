#if DEBUG
import Foundation
import WebKit
import WorkoutSync

/// A self-contained WebKit page for the offline UI tests. Its two buttons
/// exercise the same page callback, cancellation and retry as the widget.
@MainActor enum VerificationFixture {
    static let page = SignInVerification(info: [
        "WorkoutSyncVerificationHost": "verification.example.invalid",
        "WorkoutSyncTurnstileSiteKey": "synthetic",
    ])

    static func loadIfRequested(in view: WKWebView, for configuration: SignInVerification) -> Bool {
        guard configuration == page, TrainingDebug.testing,
              ["-checkOfflineLaunch", "-syntheticAccount", "-syntheticVerificationPage"].allSatisfy(
                  ProcessInfo.processInfo.arguments.contains
              ) else { return false }
        view.loadHTMLString("""
            <!doctype html>
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
            <style>
            body { color-scheme: light dark; margin: 4px; }
            button { width: 100%; min-height: 50px; margin-bottom: 8px; font: 17px system-ui; }
            </style>
            <button id="approve">Complete check</button><button id="expire">Expire check</button>
            <script>
              function startWorkoutVerification(siteKey, theme) {
                const bridge = window.webkit.messageHandlers.workoutVerification;
                if (siteKey !== 'synthetic') return;
                document.getElementById('approve').onclick = () => bridge.postMessage(
                  {state: 'verified', token: 'synthetic-captcha-\(UUID().uuidString)'});
                document.getElementById('expire').onclick = () => bridge.postMessage({state: 'failed'});
                bridge.postMessage({state: 'ready'});
              }
            </script>
            """, baseURL: configuration.page)
        return true
    }
}
#endif
