import Network
import SwiftUI

/// The policy, help, contact and the exercise data's credit. Our pages are built from src/legal on the web.
enum AppLink: String, Identifiable {
    case privacy, support, email, credit

    static let address = "support@integratedsoftware.dev"
    var id: Self { self }

    var title: String {
        switch self {
        case .privacy: "Privacy policy"
        case .support: "Support"
        case .email: "Email support"
        // RepDB's license asks for this link, in these words (web Sync.tsx).
        case .credit: "Exercise data by RepDB (repdb.co)"
        }
    }

    var symbol: String {
        switch self {
        case .privacy: "hand.raised"
        case .support: "questionmark.circle"
        case .email: "envelope"
        case .credit: "link"
        }
    }

    /// What to read or copy when the link can't open.
    var text: String {
        switch self {
        case .privacy: "workout-guy.pages.dev/privacy.html"
        case .support: "workout-guy.pages.dev/support.html"
        case .email: Self.address
        case .credit: "repdb.co"
        }
    }

    /// The email starts with the versions we need to help. The person sees
    /// them and can remove them.
    @MainActor var url: URL? {
        guard self == .email else { return URL(string: "https://" + text) }
        var mail = URLComponents()
        mail.scheme = "mailto"
        mail.path = Self.address
        mail.queryItems = [
            URLQueryItem(name: "subject", value: "workout guy for iPhone"),
            URLQueryItem(name: "body", value: "\n\nworkout guy \(AppVersion.text), iOS \(UIDevice.current.systemVersion)"),
        ]
        return mail.url
    }
}

enum AppVersion {
    /// "1.0.0 (1)", from ios/Version.xcconfig.
    static var text: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// Opens the browser or the mail app. If it can't, says why and offers the
/// address to copy.
struct AppLinkButton: View {
    let link: AppLink
    let style: WorkoutButtonStyle
    var showsIcon = true
    @Environment(\.openURL) private var openURL
    @State private var problem: Problem?

    private struct Problem {
        let title, message: String
    }

    var body: some View {
        Button { Task { await open() } } label: {
            if showsIcon { Label(link.title, systemImage: link.symbol) } else { Text(link.title) }
        }
        .buttonStyle(style)
        .accessibilityHint(link == .email ? "Opens your mail app" : "Opens in your browser")
        .accessibilityIdentifier("link.\(link.rawValue)")
        .alert(problem?.title ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
               presenting: problem) { _ in
            Button(link == .email ? "Copy address" : "Copy link") {
                UIPasteboard.general.string = link == .email ? link.text : link.url?.absoluteString
            }
            Button("OK", role: .cancel) {}
        } message: { Text($0.message) }
    }

    private func open() async {
        guard let url = link.url else { return }
        #if DEBUG
        // UI tests check the address without leaving the app or using the network.
        if TrainingDebug.testing, ProcessInfo.processInfo.arguments.contains("-showLinks") {
            problem = Problem(title: "Opens", message: url.absoluteString)
            return
        }
        #endif
        // A draft can be written offline. A web page can't be read.
        if link != .email, await Self.offline() {
            problem = Problem(title: "You’re offline",
                              message: "Connect to the internet and try again. The page is at \(link.text).")
            return
        }
        openURL(url) { accepted in
            guard !accepted else { return }
            problem = link == .email
                ? Problem(title: "Couldn’t open a mail app", message: "Email us at \(link.text).")
                : Problem(title: "Couldn’t open the page", message: "Open \(link.text) in a browser.")
        }
    }

    private static func offline() async -> Bool {
        #if DEBUG
        if TrainingDebug.testing, ProcessInfo.processInfo.arguments.contains("-linksOffline") { return true }
        #endif
        for await path in NWPathMonitor() { return path.status == .unsatisfied }
        return false
    }
}

/// The Account tab's last card. It shows with or without an account.
struct SupportCard: View {
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                Label("Help and privacy", systemImage: "questionmark.circle").font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Questions or problems? Write to \(AppLink.address).")
                    .foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach([AppLink.privacy, .support, .email]) { link in
                    AppLinkButton(link: link, style: WorkoutButtonStyle(variant: .secondary))
                }
                Text("Version \(AppVersion.text)")
                    .font(.footnote).foregroundStyle(theme.dim)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("account.version")
                AppLinkButton(link: .credit, style: WorkoutButtonStyle(variant: .ghost, size: .small), showsIcon: false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("account.support")
    }
}

/// For the screens in front of the Account tab: sign-in and the account gate.
struct SupportLinks: View {
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            ForEach([AppLink.privacy, .support]) { link in
                AppLinkButton(link: link, style: WorkoutButtonStyle(variant: .ghost, size: .small), showsIcon: false)
            }
        }
    }
}
