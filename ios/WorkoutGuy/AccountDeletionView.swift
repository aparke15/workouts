import AuthenticationServices
import SwiftUI
import WorkoutSync

/// The Account tab's way out for good (web DeleteAccount). Apple asks for it
/// wherever people can create an account. Also on the first screens of a new
/// account, which has no Account tab yet.
struct AccountDeletionSection: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        if account.snapshot.phase == .ready {
            WorkoutCard {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Delete account", systemImage: "trash").font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Deletes your login and everything in your account. You’ll see what goes before you confirm.")
                        .foregroundStyle(theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Delete account", systemImage: "trash") { account.startDeletion() }
                        .buttonStyle(WorkoutButtonStyle(variant: .danger))
                        .accessibilityHint("Shows what is deleted and asks you to confirm")
                        .accessibilityIdentifier("account.delete")
                }
                .disabled(account.working)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("account.deleteCard")
        }
    }
}

/// The sheet and the outcome, presented once from the app root. Deleting the
/// account replaces everything underneath them.
struct AccountDeletion: ViewModifier {
    @Environment(AccountModel.self) private var account
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        @Bindable var account = account
        content
            .sheet(isPresented: $account.deletingAccount) {
                AccountDeletionView().workoutSheet()
            }
            // The sheet shows its own ending. This is for a deletion that
            // finishes later: after a relaunch, a reconnect or a new sign-in.
            .alert(account.deletionNotice?.title ?? "", isPresented: Binding(
                get: { !account.deletingAccount && account.deletionNotice != nil },
                set: { if !$0 { account.deletionNotice = nil } }
            ), presenting: account.deletionNotice) { notice in
                if notice.apple { Button("Show me how") { openURL(AppleAccess.help) } }
                Button("OK", role: .cancel) {}
            } message: { Text($0.apple ? $0.message + " " + AccountModel.appleByHand : $0.message) }
    }
}

/// What is deleted, what stays, and a typed confirmation, as on web.
struct AccountDeletionView: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme
    @Environment(\.authorizationController) private var appleSheet
    @State private var typed = ""
    @State private var backingUp = false
    @FocusState private var typing: Bool
    @AccessibilityFocusState private var finished: Bool

    private var confirmed: Bool {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "delete"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if account.snapshot.accountDeleted {
                        done
                    } else {
                        // Next to the button once there is one, or it can be out of sight.
                        if account.deletionReview == nil, let problem = account.deletionProblem { failed(problem) }
                        if let review = account.deletionReview {
                            explanation(review)
                            AccountDeletionBackup(busy: $backingUp)
                            confirmation
                        }
                        if account.working {
                            ProgressView(account.deletionReview == nil ? "Checking your account" : "Deleting your account")
                                .frame(maxWidth: .infinity)
                                .accessibilityIdentifier("delete.working")
                        }
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(account.snapshot.accountDeleted ? "" : "Delete your account?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(account.snapshot.accountDeleted ? "Done" : "Cancel") { account.deletingAccount = false }
                        .accessibilityIdentifier("delete.close")
                }
            }
            .disabled(account.working)
        }
        .interactiveDismissDisabled(account.working || backingUp)
        .task { if account.deletionReview == nil { account.reviewDeletion() } }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Your account was deleted", systemImage: "checkmark.circle").font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($finished)
                .accessibilityIdentifier("delete.done")
            Text(AccountModel.deletedMessage).foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            if account.appleNeedsHand {
                Text(AccountModel.appleByHand).foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                Link(destination: AppleAccess.help) {
                    Text("How to stop using Sign in with Apple").underline().frame(minHeight: 44)
                }
                .accessibilityIdentifier("delete.appleHelp")
            }
        }
        .onAppear { finished = true }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(theme.bad)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("delete.problem")
            if account.deletionReview == nil {
                Button("Try again") { account.reviewDeletion() }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .accessibilityIdentifier("delete.retry")
            }
        }
    }

    @ViewBuilder private func explanation(_ review: AccountDeletionReview) -> some View {
        section("What’s deleted", id: "delete.goes") {
            point("Your login, your own programs and every set you’ve logged in them.")
            point("Your body weight, check-ins, settings and saved timers.")
            if !review.clients.isEmpty { point(Self.clients(review.clients.map(\.name))) }
            point("Sets, workouts and notes you logged for a trainer. They’re erased from the trainer’s copy.")
            if let unsent = Self.unsent(review.losses) { point(unsent) }
        }
        section("What stays", id: "delete.stays") {
            point("A trainer’s own program stays with the trainer.")
            point("Exercises you added to the shared library stay once approved, with no link to you.")
            point("Backup files you saved stay where you put them.")
        }
        Text("Other devices signed in to this account can’t open it any more. This can’t be undone.").bold()
            .fixedSize(horizontal: false, vertical: true)
    }

    static func clients(_ names: [String]) -> String {
        let known = names.filter { !$0.isEmpty }
        let list = known.count == names.count ? ": " + known.formatted(.list(type: .and)) : ""
        return (names.count == 1 ? "The client space you created" : "All \(names.count) client spaces you created")
            + list + ". Your clients lose those programs and everything logged in them."
    }

    /// Nothing waits to be sent: the account it would go to is being deleted.
    static func unsent(_ losses: AccountLosses) -> String? {
        var lost = [String]()
        if losses.changes > 0 {
            lost.append(losses.changes == 1 ? "1 change on this iPhone that hasn’t synced"
                                            : "\(losses.changes) changes on this iPhone that haven’t synced")
        }
        if losses.activeWorkout { lost.append("the workout in progress") }
        guard let first = lost.first else { return nil }
        return first.prefix(1).uppercased() + first.dropFirst() + (lost.count > 1 ? ", and " + lost[1] : "") + "."
    }

    private func section<Points: View>(_ title: String, id: String, @ViewBuilder _ points: () -> Points) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            points()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    private func point(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(theme.dim)
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Type “delete” to confirm").font(.subheadline.bold())
                TextField("Type “delete” to confirm", text: $typed, prompt: Text("delete").foregroundColor(theme.systemPrompt))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder).workoutSystemSurface()
                    .frame(minHeight: 44)
                    .focused($typing)
                    .submitLabel(.done)
                    .accessibilityIdentifier("delete.typed")
            }.editsOnTap(reach: 0)
            if let problem = account.deletionProblem { failed(problem) }
            if account.snapshot.appleAvailable, account.snapshot.identity?.appleUser != nil {
                Text("Apple asks you to confirm first. That also ends this app’s access to your Apple Account.")
                    .foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("delete.apple")
            }
            Button("Delete my account", role: .destructive) {
                typing = false
                account.deleteAccount(appleSheet)
            }
            .buttonStyle(WorkoutButtonStyle(variant: .danger, size: .large))
            .disabled(!confirmed || backingUp)
            .accessibilityIdentifier("delete.confirm")
        }
    }
}

/// The one place to save a backup before deleting.
struct AccountDeletionBackup: View {
    @Environment(\.workoutTheme) private var theme
    @Binding var busy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Want to keep a copy?").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Save a backup first. It has every space in your account, but only your own training from a trainer’s space.")
                .foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            BackupExportButton(title: "Save a backup", busy: $busy)
                .buttonStyle(WorkoutButtonStyle(variant: .secondary))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("delete.backup")
    }
}
