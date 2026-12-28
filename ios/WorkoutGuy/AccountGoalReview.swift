import SwiftUI
import WorkoutStore

/// The decision a paused first sync waits for (#109, #111). Closing it
/// changes nothing. It closes itself once the goals are settled.
struct AccountGoalReview: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    /// Keeps the last comparison on screen while the sheet closes.
    @State private var conflict: GoalConflict?

    private var busy: Bool { account.working }

    var body: some View {
        NavigationStack {
            Group {
                if let conflict {
                    GoalReviewForm(conflict: conflict, source: .account(waiting: account.snapshot.pending),
                                   busy: busy) { account.resolveGoals($0) }
                }
            }
            .navigationTitle("Review goals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        if conflict?.blocked != nil {
                            Label("Close", systemImage: "xmark")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                        } else { Text("Cancel") }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("account.goals.close")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if busy {
                    ProgressView("Syncing…").padding().frame(maxWidth: .infinity).background(.themeBase)
                } else if conflict?.blocked != nil {
                    Button("Check again") { account.checkGoals() }
                        .buttonStyle(WorkoutButtonStyle(variant: conflict?.copyNames.isEmpty == false ? .secondary : .primary))
                        .padding().frame(maxWidth: .infinity).background(.themeBase)
                        .accessibilityIdentifier("account.goals.checkAgain")
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of: account.snapshot.goalReview, initial: true) { _, review in
            if let review { conflict = review } else { dismiss() }
        }
    }
}
