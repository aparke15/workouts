import SwiftUI

/// The Account tab's way into coaching (#122). It owns one CoachingModel.
/// Until #120 supplies a signed-in coordinator, that model is
/// `CoachingModel.production()`, so the pushed screen shows the gate and
/// nothing reaches a server. #120 replaces the model per signed-in
/// account and at sign-out (ios/docs/trainer-client.md, hookup step 2).
struct CoachingAccountCard: View {
    @Environment(\.workoutTheme) private var theme
    @State private var coaching = CoachingModel.production()

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Trainers and clients", systemImage: "person.2").font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(coaching.available
                     ? "Share workouts with a trainer, or coach your clients."
                     : "Needs sign-in, which isn’t on iPhone yet.")
                    .foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                NavigationLink {
                    CoachingEntryView()
                        .environment(coaching)
                        .navigationTitle("Trainers and clients")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Open", systemImage: "person.2")
                }
                .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                .accessibilityLabel("Open trainers and clients")
                .accessibilityIdentifier("account.coaching")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("coaching.card")
    }
}
