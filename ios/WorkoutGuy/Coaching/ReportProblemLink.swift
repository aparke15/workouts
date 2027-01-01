import SwiftUI
import WorkoutDomain

/// Starts an email to us (web ReportProblem). About a shared exercise, it names
/// it. Otherwise it carries nothing from the app: no note, name or address.
struct ReportProblemLink: View {
    var about: LibraryEntry?
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        if let url = ProblemReport.url(about: about) {
            Link(destination: url) {
                Text("Report a problem").font(.footnote).underline().foregroundStyle(theme.dim)
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .accessibilityHint("Starts an email")
            .accessibilityIdentifier(about == nil ? "coaching.report" : "library.report")
        }
    }
}
