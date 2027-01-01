import SwiftUI

/// Starts an email to us (web ReportProblem). It carries nothing from the
/// app: no note, name or address.
struct ReportProblemLink: View {
    static let address: URL = {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = "support@integratedsoftware.dev"
        parts.queryItems = [URLQueryItem(name: "subject", value: "workout guy: report a problem"),
                            URLQueryItem(name: "body", value: "what happened:\n\n")]
        return parts.url!
    }()
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        Link(destination: Self.address) {
            Text("Report a problem").font(.footnote).underline().foregroundStyle(theme.dim)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .accessibilityHint("Starts an email")
        .accessibilityIdentifier("coaching.report")
    }
}
