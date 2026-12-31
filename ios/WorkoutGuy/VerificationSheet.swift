import SwiftUI
import WebKit
import WorkoutSync

/// One sheet per email action. Forward the result directly to the pending
/// action, without putting the answer in a URL, view state or storage.
struct VerificationSheet: View {
    let page: SignInVerification
    let complete: (String?) -> Void
    @Environment(\.workoutTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var attempt = UUID()
    @State private var status: Status = .loading

    private enum Status { case loading, ready, failed, finished }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Complete this check to continue with email.")
                        .foregroundStyle(theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    if status == .failed {
                        Text("Verification didn’t finish. Check your connection and try again.")
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("verification.failed")
                        Button("Try again") {
                            attempt = UUID()
                            status = .loading
                        }
                        .buttonStyle(WorkoutButtonStyle(variant: .primary, size: .large))
                        .accessibilityIdentifier("verification.retry")
                    } else if status != .finished {
                        widget(attempt)
                    }
                    Button("Cancel") {
                        status = .finished
                        complete(nil)
                    }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("verification.cancel")
                }
                .padding()
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Verify it’s you")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func widget(_ id: UUID) -> some View {
        VerificationWebView(page: page, theme: scheme == .dark ? "dark" : "light") { event in
            guard attempt == id, status == .loading || status == .ready else { return }
            switch event {
            case .ready: status = .ready
            case .failed: status = .failed
            case .verified(let token):
                status = .finished
                complete(token)
            }
        }
        .id(id)
        .frame(height: 168)
        .overlay {
            if status == .loading {
                ProgressView("Loading verification")
            }
        }
        .task(id: id) {
            // Time out a failed page or script, never a person solving a challenge.
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if attempt == id, status == .loading { status = .failed }
        }
    }
}

private struct VerificationWebView: UIViewRepresentable {
    enum Event { case ready, failed, verified(String) }
    let page: SignInVerification
    let theme: String
    let receive: (Event) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: Coordinator.channel)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.navigationDelegate = context.coordinator
        #if DEBUG
        if VerificationFixture.loadIfRequested(in: view, for: page) { return view }
        #endif
        view.load(URLRequest(url: page.page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.closed = true
        view.navigationDelegate = nil
        view.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.channel)
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let channel = "workoutVerification"
        private let widget: VerificationWebView
        var closed = false

        init(_ widget: VerificationWebView) { self.widget = widget }

        private func end(_ event: Event = .failed) {
            guard !closed else { return }
            closed = true
            widget.receive(event)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard !closed, let frame = action.targetFrame, let url = action.request.url else { return .cancel }
            if frame.isMainFrame { return url == widget.page.page ? .allow : .cancel }
            if url.absoluteString == "about:blank" || url.absoluteString == "about:srcdoc" { return .allow }
            return url.scheme == "https" && url.host == "challenges.cloudflare.com" &&
                (url.port == nil || url.port == 443) ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !closed, webView.url == widget.page.page else { return end() }
            webView.callAsyncJavaScript(
                "window.startWorkoutVerification(siteKey, theme); return true;",
                arguments: ["siteKey": widget.page.siteKey, "theme": widget.theme],
                in: nil, in: .page
            ) { [weak self] result in
                if case .failure = result { self?.end() }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard !closed, message.name == Self.channel,
                  widget.page.acceptsMessage(mainFrame: message.frameInfo.isMainFrame, pageURL: message.webView?.url,
                                             scheme: origin.protocol, host: origin.host, port: origin.port)
            else { return }
            guard let body = message.body as? [String: String] else { return end() }
            switch body["state"] {
            case "ready": widget.receive(.ready)
            case "verified":
                guard let token = body["token"], (1...2048).contains(token.utf8.count),
                      token.utf8.allSatisfy({ (33...126).contains($0) }) else { return end() }
                end(.verified(token))
            default: end()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { end() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) { end() }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { end() }
    }
}
