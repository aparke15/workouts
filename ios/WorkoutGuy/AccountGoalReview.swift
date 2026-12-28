import SwiftUI
import WorkoutStore

/// The decision a paused sync waits for (#109, #111). Closing it
/// changes nothing. It closes itself once the goals are settled.
struct AccountGoalReview: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    /// Keeps the last comparison on screen while the sheet closes.
    @State private var conflict: GoalConflict?

    private var busy: Bool { account.working }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let conflict {
                    GoalReviewForm(conflict: conflict, source: .account(waiting: account.snapshot.pending),
                                   busy: busy) { account.resolveGoals($0) }
                }
                if busy {
                    ProgressView("Syncing…").padding().frame(maxWidth: .infinity).background(.themeBase)
                } else if let conflict, conflict.blocked != nil {
                    Button("Check again") { account.checkGoals() }
                        .buttonStyle(WorkoutButtonStyle(variant: conflict.copyNames.isEmpty ? .primary : .ghost))
                        .overlay {
                            if !conflict.copyNames.isEmpty {
                                RoundedRectangle(cornerRadius: 12).strokeBorder(.themeInk)
                            }
                        }
                        .padding().frame(maxWidth: .infinity).background(.themeBase)
                        .accessibilityIdentifier("account.goals.checkAgain")
                }
            }
            .navigationTitle("Review goals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if conflict?.isOrdinary == true {
                        HStack {
                            Button { dismiss() } label: {
                                Label("Cancel", systemImage: "xmark")
                                    .labelStyle(.iconOnly)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(busy)
                            .accessibilityIdentifier("account.goals.close")
                        }
                    } else {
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
            }
        }
        .interactiveDismissDisabled(busy)
        .onChange(of: account.snapshot.goalReview, initial: true) { _, review in
            if let review { conflict = review } else { dismiss() }
        }
    }
}
