import SwiftUI
import WorkoutDomain
import WorkoutSync

/// The Account tab's sync card (web AccountCard and SyncBadge). Hidden in
/// builds without a provider, where the "On this iPhone" card says sync is off.
struct AccountSyncCard: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme
    @State private var signingIn = false
    @State private var confirmSignOut = false
    @State private var reviewingGoals = false

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                Label("Account", systemImage: "person.crop.circle").font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                switch account.snapshot.phase {
                case .signedOut:
                    Text("Sign in to keep your programs and workouts in sync across devices.")
                        .foregroundStyle(theme.dim).fixedSize(horizontal: false, vertical: true)
                    Button("Sign in", systemImage: "person.badge.key") { signingIn = true }
                        .buttonStyle(WorkoutButtonStyle(variant: .primary))
                        .accessibilityIdentifier("account.signIn")
                case .ready:
                    ready
                case .locked:
                    Text("Account workouts on this iPhone are closed until your sign-in is confirmed.")
                        .foregroundStyle(theme.dim).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("account.lockedNote")
                case .signingOut:
                    Text("Finishing sign-out when you’re connected.").foregroundStyle(theme.dim)
                        .accessibilityIdentifier("account.signingOutNote")
                case .deleting:
                    Text("Deleting your account when you’re connected.").foregroundStyle(theme.dim)
                        .accessibilityIdentifier("account.deletingNote")
                case .unavailable:
                    EmptyView()
                }
            }
            .disabled(account.working)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("account.syncCard")
        .sheet(isPresented: $signingIn) {
            AccountSignInView().workoutSheet().modifier(AccountProblemAlert(active: true))
        }
        .sheet(isPresented: $reviewingGoals) {
            AccountGoalReview().workoutSheet().modifier(AccountProblemAlert(active: true))
        }
        .modifier(AccountProblemAlert(active: !signingIn && !reviewingGoals))
        .modifier(SignOutConfirmation(asking: $confirmSignOut))
    }

    @ViewBuilder private var ready: some View {
        let snapshot = account.snapshot
        SyncStatusRow()
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("account.syncStatus")
        if let at = snapshot.lastSyncedAt {
            Text("Last synced " + LocalDates(calendar: .current).whenSynced(at, TrainingModel.now))
                .font(.footnote).foregroundStyle(theme.dim)
                .accessibilityIdentifier("account.lastSynced")
        }
        if let context = snapshot.context {
            if let shown = context.shownSpace {
                LabeledContent("Space", value: shown.title)
                    .accessibilityIdentifier("account.space")
                Button("Switch", systemImage: "arrow.left.arrow.right") { account.choosingSpace = true }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .accessibilityHint("Shows your own programs, your clients and your trainer")
                    .accessibilityIdentifier("account.switchSpace")
            }
            if context.role == .client {
                Text("Your trainer manages the program. You log workouts and notes.")
                    .font(.footnote).foregroundStyle(theme.dim)
            }
        }
        if snapshot.refused > 0 { RefusedChanges(count: snapshot.refused, changes: snapshot.refusals) }
        if case .failed(let problem) = snapshot.activity {
            Text(Self.problemText(problem))
            .font(.footnote).foregroundStyle(theme.dim)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("account.syncProblem")
        }
        if snapshot.goalReview != nil {
            Button("Review goals", systemImage: "checklist") { reviewingGoals = true }
                .buttonStyle(WorkoutButtonStyle(variant: .primary))
                .accessibilityIdentifier("account.reviewGoals")
        }
        Button("Sync now", systemImage: "arrow.triangle.2.circlepath") { account.sync() }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
            .disabled(snapshot.activity == .syncing)
            .accessibilityIdentifier("account.syncNow")
        Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right") { confirmSignOut = true }
            .buttonStyle(WorkoutButtonStyle(variant: .danger))
            .accessibilityIdentifier("account.signOut")
    }
}

/// What the server refused and why (web Sync `#refused`).
private struct RefusedChanges: View {
    @Environment(\.workoutTheme) private var theme
    let count: Int
    let changes: [RefusedChange]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(count == 1 ? "1 change couldn’t sync" : "\(count) changes couldn’t sync")
                .font(.footnote.bold()).foregroundStyle(theme.bad)
                .accessibilityIdentifier("account.refused")
            ForEach(changes) { change in
                Text(change.text).accessibilityIdentifier("account.refusedChange")
            }
            if count > changes.count { Text("And \(count - changes.count) more.") }
            Text(count == 1
                 ? "It’s still on this iPhone. Edit or delete it to try again. Everything else syncs as usual."
                 : "They’re still on this iPhone. Edit or delete them to try again. Everything else syncs as usual.")
        }
        .font(.footnote).foregroundStyle(theme.dim)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The Account tab and the stopped first load ask the same question.
struct SignOutConfirmation: ViewModifier {
    @Environment(AccountModel.self) private var account
    @Binding var asking: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog("Sign out?", isPresented: $asking, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { account.signOut() }
                .accessibilityIdentifier("account.confirmSignOut")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Changes are sent first. Your account workouts leave this iPhone; they stay in your account.")
        }
    }
}

extension AccountSyncCard {
    static func problemText(_ problem: AccountSnapshot.SyncProblem) -> String {
        switch problem {
        case .goalReview: "Restored goals need a decision before your workouts sync. They’re still on this iPhone."
        case .activeWorkout: "Finish or discard the workout in progress, then sync again."
        case .scopeChanged: "Your spaces changed. Sync again to see the latest."
        case .unavailable: "Sync didn’t finish. Your changes are still on this iPhone."
        }
    }
}

/// Web SyncBadge wording: synced, saving…, syncing, offline, sync error.
/// Restored goals that wait for a choice are not an error.
struct SyncStatusRow: View {
    /// Whether to show how many changes wait. The header leaves that to the Account page, as on the web.
    var counts = true
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme

    static func label(_ snapshot: AccountSnapshot, online: Bool) -> String {
        if !online { return "offline" }
        switch snapshot.activity {
        case .syncing: return "syncing"
        case .offline: return "offline"
        case .failed(.goalReview): return "review goals"
        case .failed: return "sync error"
        case .idle:
            if snapshot.refused > 0 && snapshot.pending == 0 { return "not all synced" }
            return snapshot.pending > 0 ? "saving…" : "synced"
        }
    }

    /// A shape for each state. A custom accent can equal the error color or
    /// the secondary text color, so the mark never rests on color alone.
    static func symbol(_ label: String) -> String {
        switch label {
        case "synced": "checkmark.circle.fill"
        case "sync error": "exclamationmark.triangle.fill"
        case "offline": "wifi.slash"
        case "not all synced", "review goals": "exclamationmark.circle"
        default: "arrow.triangle.2.circlepath"
        }
    }

    var body: some View {
        let label = Self.label(account.snapshot, online: account.online)
        HStack(spacing: 8) {
            Image(systemName: Self.symbol(label))
                .foregroundStyle(label == "synced" ? theme.hit : label == "sync error" ? theme.bad : theme.dim)
                .accessibilityHidden(true)
            Text(label.prefix(1).uppercased() + label.dropFirst())
            if counts, account.snapshot.pending > 0 {
                Text("· \(account.snapshot.pending) waiting").foregroundStyle(theme.dim)
            }
        }
        .font(.subheadline.weight(.semibold))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sync: \(label)")
        .accessibilityValue(account.snapshot.pending > 0 ? "\(account.snapshot.pending) changes waiting" : "")
    }
}
