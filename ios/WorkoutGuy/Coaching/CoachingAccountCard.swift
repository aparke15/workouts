import SwiftUI
import WorkoutSync

/// The Account tab's way into coaching (#122).
struct CoachingAccountCard: View {
    @Environment(\.workoutTheme) private var theme
    @Environment(CoachingModel.self) private var coaching

    private var detail: String {
        switch coaching.access {
        case .ready: "Share workouts with a trainer, or coach your clients."
        case .signedOut: "Sign in to share workouts with a trainer, or coach your clients."
        case .unsupported: "Needs an account. This test build has no sign-in."
        }
    }

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Trainers and clients", systemImage: "person.2").font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open", systemImage: "person.2") { coaching.presented = true }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .accessibilityLabel("Open trainers and clients")
                    .accessibilityIdentifier("account.coaching")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("coaching.card")
    }
}

/// Coaching at the app root. The root pushes the screen, because a switch of
/// space rebuilds the Account tab underneath it.
struct AccountCoaching: ViewModifier {
    @Environment(CoachingModel.self) private var coaching

    func body(content: Content) -> some View {
        @Bindable var coaching = coaching
        content
            .navigationDestination(isPresented: $coaching.presented) {
                CoachingEntryView()
                    .navigationTitle("Trainers and clients")
                    .navigationBarTitleDisplayMode(.inline)
            }
    }
}

/// The coaching model follows the account's session, so nothing read under one
/// scope shows under the next. This goes around the NavigationStack: a task
/// inside it stops while the coaching screen covers the root, and a session
/// that ends then would leave that screen open.
struct CoachingSession: ViewModifier {
    @Environment(AccountModel.self) private var account
    @Environment(CoachingModel.self) private var coaching

    private struct Session: Equatable {
        let provider: Bool
        let scope: ScopeToken?
    }

    func body(content: Content) -> some View {
        content
            .task(id: Session(provider: account.snapshot.phase != .unavailable, scope: account.snapshot.trainingScope)) {
                coaching.onSpacesChanged = { [weak account = account] in account?.sync() }
                coaching.onOpened = { [weak account = account] in account?.opened($0.label) }
                coaching.onDeparting = { [weak account = account] in account?.departing($0) }
                await coaching.follow(account.coaching(), ready: account.snapshot.trainingScope != nil)
            }
    }
}
