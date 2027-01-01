import SwiftUI
import WorkoutSync

/// Replaces training while no grant can show a space: checking, offline
/// before the first load finished, revoked, unreadable Keychain, first load,
/// onboarding, or sign-out waiting for the server. Never shows account rows.
struct AccountGateView: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme
    @State private var signingIn = false
    @State private var confirmSignOut = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content
                SupportLinks()
            }
            .padding()
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .disabled(account.working)
        .sheet(isPresented: $signingIn) {
            AccountSignInView().workoutSheet().modifier(AccountProblemAlert(active: true))
        }
        .modifier(AccountProblemAlert(active: !signingIn))
        .modifier(SignOutConfirmation(asking: $confirmSignOut))
        .accessibilityIdentifier("account.gate")
    }

    @ViewBuilder private var content: some View {
        let snapshot = account.snapshot
        switch snapshot.phase {
        case .ready where snapshot.spaceLocked:
            AccountSpaceChip().frame(maxWidth: .infinity, alignment: .leading)
            if let stopped = account.loadingStopped {
                status("Loading stopped", systemImage: stopped == .offline ? "wifi.slash" : "exclamationmark.icloud",
                       message: stopped == .offline
                           ? "This iPhone couldn’t connect. Loading carries on from where it stopped once there’s a connection."
                           : "Something went wrong getting your workouts from the server. Loading carries on from where it stopped, and tries again shortly.",
                       id: "gate.loadingStopped")
            } else {
                status("Loading your workouts", systemImage: "arrow.down.circle",
                       message: "Getting everything from your account first. Nothing shows until it has all arrived.",
                       id: "gate.loading", progress: true)
            }
            retry.disabled(account.stepping)
            if account.loadingStopped != nil {
                Button("Sign out") { confirmSignOut = true }
                    .buttonStyle(WorkoutButtonStyle(variant: .danger))
                    .accessibilityIdentifier("gate.signOut")
            }
        case .ready:
            onboarding(snapshot)
            AccountDeletionSection()
        case .deleting(.waiting):
            status("Deleting your account", systemImage: "trash",
                   message: "The server hasn’t confirmed it yet. This iPhone asks again when you’re connected. Your workouts stay closed.",
                   id: "gate.deleting", progress: account.working)
            retry
            remove
        case .deleting(.signIn):
            status("Sign in to finish deleting", systemImage: "trash",
                   message: "Your session ended before the server confirmed your account was deleted. Sign in with the same account and it’s deleted straight away.",
                   id: "gate.deletingSignIn")
            Button("Sign in") { signingIn = true }
                .buttonStyle(WorkoutButtonStyle(variant: .primary, size: .large))
                .accessibilityIdentifier("gate.signIn")
            remove
        case .locked(let lock):
            locked(lock)
        case .signingOut:
            status("Finishing sign-out", systemImage: "rectangle.portrait.and.arrow.right",
                   message: "This iPhone already closed the account. It finishes signing out on the server when you’re connected.",
                   id: "gate.signingOut", progress: account.working)
            retry
            remove
        case .unavailable where snapshot.revision == 0, .signedOut where snapshot.revision == 0:
            status("Checking your account", systemImage: "person.badge.clock",
                   message: "Your workouts open once this iPhone confirms who’s signed in.", id: "gate.checking", progress: true)
        case .unavailable, .signedOut:
            status("Account data on this iPhone", systemImage: "lock",
                   message: "Workouts from an account are on this iPhone, but this build can’t open them. They stay closed and unchanged.",
                   id: "gate.unavailable")
        }
    }

    /// The space stays closed until the server says what became of the request.
    private func waiting(_ departure: SpaceDeparture) -> some View {
        let leaving = departure.action == .leave
        return status(leaving ? "Leaving isn’t confirmed yet" : "Deleting isn’t confirmed yet",
                      systemImage: "clock.arrow.circlepath",
                      message: "This iPhone asked to \(leaving ? "leave your trainer" : "delete a client’s space") but didn’t get an answer. It asks again when you’re connected, and your workouts open after that.",
                      id: "gate.departure", progress: account.working)
    }

    @ViewBuilder private func locked(_ lock: AccountSnapshot.Lock) -> some View {
        // Nothing answers a request from a deleted account.
        if lock != .deleted, let departure = account.snapshot.departure, departure.answer == .waiting {
            waiting(departure)
            switch lock {
            case .signInAgain, .storage, .deleted: closed(lock)
            case .checking, .offline, .unavailable: retry
            }
        } else {
            closed(lock)
        }
    }

    @ViewBuilder private func closed(_ lock: AccountSnapshot.Lock) -> some View {
        switch lock {
        case .checking:
            status("Checking your account", systemImage: "person.badge.clock",
                   message: "Your workouts open once this iPhone confirms who’s signed in.", id: "gate.checking", progress: true)
        case .offline:
            status("Connect to open your workouts", systemImage: "wifi.slash",
                   message: "This iPhone needs to check with your account first. After that your workouts open without a connection. Unsent changes stay on this iPhone.",
                   id: "gate.offline")
            retry
        case .signInAgain:
            status("Sign in again", systemImage: "person.crop.circle.badge.exclamationmark",
                   message: "Your session ended. Changes that haven’t synced are still on this iPhone. Sign in again with the same account to send them.",
                   id: "gate.signInAgain")
            Button("Sign in") { signingIn = true }
                .buttonStyle(WorkoutButtonStyle(variant: .primary, size: .large))
                .accessibilityIdentifier("gate.signIn")
            remove
        case .storage:
            status("Couldn’t read your sign-in", systemImage: "key.slash",
                   message: AccountModel.message(.storage), id: "gate.storage")
            Button("Sign in") { signingIn = true }
                .buttonStyle(WorkoutButtonStyle(variant: .primary, size: .large))
                .accessibilityIdentifier("gate.signIn")
            remove
        case .deleted:
            status("This account was deleted", systemImage: "person.crop.circle.badge.xmark",
                   message: "It was deleted from another device, so it can’t be opened or synced again. Remove what’s left of it to use this iPhone.",
                   id: "gate.deleted")
            remove
        case .unavailable:
            status("Account unavailable", systemImage: "exclamationmark.icloud",
                   message: "Account workouts on this iPhone stay closed and unchanged. Try again later.",
                   id: "gate.lockUnavailable")
            retry
        }
    }

    /// Web ChooseAccount, then the account's own space (spaceLifecycle.ts).
    @ViewBuilder private func onboarding(_ snapshot: AccountSnapshot) -> some View {
        let context = snapshot.context
        if context?.accountTypeKnown == true && context?.accountType == nil {
            if snapshot.newAppleAccount { newAppleAccount }
            Text("How will you use workout guy?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding.heading")
            Text("You pick this once.").foregroundStyle(theme.dim)
            choice(.individual, title: "For myself",
                   body: "Build your own programs, or follow one a trainer makes for you.")
            choice(.trainer, title: "I’m a trainer",
                   body: "Build programs for clients and see what they log. You can train yourself too.")
        } else if context?.accountTypeKnown == true {
            status("Your programs", systemImage: "list.bullet.rectangle",
                   message: context?.accountType == .trainer
                       ? "Open your own programs to train. Client spaces open from coaching."
                       : "Open your programs to start training.",
                   id: "onboarding.personal")
            Button("Open my programs") { account.openPersonalSpace() }
                .buttonStyle(WorkoutButtonStyle(variant: .primary, size: .large))
                .accessibilityIdentifier("onboarding.openPersonal")
        } else {
            status("Setting up your account", systemImage: "person.crop.circle",
                   message: "Finding your spaces.", id: "onboarding.checking", progress: true)
            retry
        }
    }

    /// Someone who already has an account lands here after hiding their email
    /// from Apple's sheet. Signing out leaves this iPhone's workouts as they were.
    private var newAppleAccount: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("This is a new account", systemImage: "person.crop.circle.badge.plus").font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Used workout guy before? Your programs are in the account you made with your email or Google. Go back and sign in that way. Nothing from this iPhone has moved yet.")
                        .foregroundStyle(theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.newApple")
                Button("Use my other account") { account.signOut() }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .accessibilityHint("Signs out, so you can sign in with your email or Google")
                    .accessibilityIdentifier("onboarding.otherAccount")
            }
        }
    }

    private func choice(_ type: AccountType, title: String, body: String) -> some View {
        Button { account.chooseAccountType(type) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.bold())
                Text(body).foregroundStyle(theme.dim).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .large))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding.type.\(type.rawValue)")
    }

    private var retry: some View {
        Button("Try again") { account.tryAgain() }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
            .accessibilityHint("Checks your account again")
            .accessibilityIdentifier("gate.retry")
    }

    /// For an owner who can't sign in any more. Always asks first.
    private var remove: some View {
        Button("Remove account data") { account.reviewRemoval() }
            .buttonStyle(WorkoutButtonStyle(variant: .danger))
            .accessibilityHint("Asks before removing this account’s workouts from this iPhone")
            .accessibilityIdentifier("gate.remove")
    }

    private func status(_ title: String, systemImage: String, message: String, id: String,
                        progress: Bool = false) -> some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label(title, systemImage: systemImage).font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if progress { ProgressView().accessibilityHidden(true) }
                }
                Text(message).foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

/// Above every training screen, a running workout included, while the server
/// can't be reached. The home header's sync status is hidden in a workout.
struct AccountOfflineNotice: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme

    var body: some View {
        if let notice = account.offlineNotice {
            Label(notice, systemImage: "wifi.slash")
                .font(.footnote).foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal).padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("account.offlineNotice")
        }
    }
}

/// One presenter at a time: the root, or the sign-in sheet while it is up.
struct AccountProblemAlert: ViewModifier {
    @Environment(AccountModel.self) private var account
    let active: Bool

    func body(content: Content) -> some View {
        content.alert(account.problem?.title ?? "", isPresented: Binding(
            get: { active && account.problem != nil },
            set: { if !$0 { account.problem = nil } }
        ), presenting: account.problem) { problem in
            if problem.confirmDiscard {
                Button("Sign out and discard", role: .destructive) { account.signOut(discardUnsent: true) }
                    .accessibilityIdentifier("account.discardSignOut")
                Button("Keep signed in", role: .cancel) {}
            } else if problem.confirmRemoval {
                Button("Remove account data", role: .destructive) { account.removeAccountData() }
                    .accessibilityIdentifier("account.confirmRemoval")
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { problem in
            Text(problem.message)
        }
    }
}
