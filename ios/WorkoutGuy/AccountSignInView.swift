import AuthenticationServices
import SwiftUI
import WorkoutStore
import WorkoutSync

/// Web Welcome: Apple, Google, or a code by email. No password. Signing in
/// moves workouts already on this iPhone into the account (#204).
struct AccountSignInView: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.workoutTheme) private var theme
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.authorizationController) private var appleSheet
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .title3) private var appleHeight = 64.0
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var code = ""
    @State private var returningToEmail = false
    @State private var challenge: Challenge?
    @FocusState private var focus: Field?

    private enum Field { case email, code }

    private struct Challenge: Identifiable {
        let id = UUID()
        let page: SignInVerification
        let attempt: UUID?
    }

    private var sent: Bool { account.snapshot.attempt?.kind == .email }
    private var busy: Bool { account.working }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Sign in or create an account. There’s no password.")
                        .foregroundStyle(theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .deleting = account.snapshot.phase {
                        notice("Signing in deletes your account", systemImage: "trash",
                               message: "You already confirmed it. Use the same account, and it’s deleted straight away.",
                               id: "signIn.deleting")
                    }
                    if account.snapshot.localTraining == .activeWorkout {
                        notice("A workout is in progress", systemImage: "figure.strengthtraining.traditional",
                               message: AccountModel.message(.activeWorkout), id: "signIn.activeWorkout")
                    } else {
                        if account.snapshot.localTraining == .moves {
                            notice("Your workouts move into this account", systemImage: "iphone.and.arrow.forward",
                                   message: "Programs, history, timers and body weight on this iPhone join what’s already in the account. If you sign out later, they’re removed from this iPhone and stay in the account.",
                                   id: "signIn.moves")
                        }
                        if !sent, account.snapshot.appleAvailable || account.snapshot.googleAvailable { providers }
                        emailSteps
                    }
                }
                .padding()
            }
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        focus = nil
                        account.useDifferentEmail()
                        dismiss()
                    }
                    .accessibilityIdentifier("signIn.close")
                }
            }
            .disabled(busy)
            .sheet(item: $challenge) { request in
                VerificationSheet(page: request.page) { token in
                    guard challenge?.id == request.id else { return }
                    challenge = nil
                    guard let token, request.attempt == account.snapshot.attempt?.id else { return }
                    submit(token)
                }
                .workoutSheet()
            }
            .task { account.reviewSignIn() }
            .onChange(of: account.snapshot.phase) {
                challenge = nil
                // Signing in to finish a deletion ends signed out.
                if account.snapshot.phase != .signedOut || account.snapshot.accountDeleted { dismiss() }
            }
            .onChange(of: sent) {
                // A successful sign-in clears the attempt as the sheet closes.
                // Only an explicit address change should reopen the keyboard.
                if sent {
                    // A code from an earlier attempt can't open this one.
                    code = ""
                    focus = .code
                } else { focus = returningToEmail ? .email : nil }
                returningToEmail = false
            }
        }
        .accessibilityIdentifier("signIn.sheet")
    }

    private func notice(_ title: String, systemImage: String, message: String, id: String) -> some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: systemImage).font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(message).foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private var providers: some View {
        VStack(spacing: 12) {
            if account.snapshot.appleAvailable {
                AppleSignInButton(light: scheme == .light) { account.signInWithApple(appleSheet) }
                    .id(scheme)
                    .frame(height: min(appleHeight, 96))
                    .frame(maxWidth: .infinity)
            }
            if account.snapshot.googleAvailable {
                Button {
                    account.signInWithGoogle(browser)
                } label: {
                    Label("Continue with Google", systemImage: "globe")
                }
                .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .large))
                .accessibilityHint("Opens Google’s sign-in page")
                .accessibilityIdentifier("signIn.google")
            }
            if account.snapshot.appleAvailable {
                Text("Already have an account? Sign in the way you did before. Hiding your email from us with Apple starts a new account.")
                    .font(.footnote).foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("signIn.appleNote")
            }
            HStack(spacing: 12) {
                Rectangle().fill(theme.line).frame(height: 1)
                Text("or get a code by email").font(.footnote).foregroundStyle(theme.dim).layoutPriority(1)
                Rectangle().fill(theme.line).frame(height: 1)
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var emailSteps: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Email").font(.subheadline.bold())
            TextField("Email", text: $email, prompt: Text("you@example.com").foregroundColor(theme.systemPrompt))
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder).workoutSystemSurface()
                .frame(minHeight: 44)
                .disabled(sent)
                .focused($focus, equals: .email)
                .submitLabel(.send)
                .onSubmit(send)
                .accessibilityIdentifier("signIn.email")
        }
        if !account.captchaAvailable {
            Text("Email verification isn’t available on iPhone in this build.")
                .font(.footnote).foregroundStyle(theme.dim)
                .accessibilityIdentifier("signIn.captchaUnavailable")
        }
        if !sent {
            Button("Email me a code", action: send)
                .buttonStyle(WorkoutButtonStyle(variant: .primary, size: .large))
                .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty || !account.captchaAvailable)
                .accessibilityIdentifier("signIn.send")
        } else {
            Text("Check \(account.email) (and the spam folder) for a code.")
                .foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("signIn.sent")
            VStack(alignment: .leading, spacing: 6) {
                Text("Code from the email").font(.subheadline.bold())
                TextField("Code from the email", text: $code)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    .font(.title2.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .textFieldStyle(.roundedBorder).workoutSystemSurface()
                    .frame(minHeight: 44)
                    .focused($focus, equals: .code)
                    .onChange(of: code) { code = String(code.filter(\.isNumber).prefix(10)) }
                    .accessibilityIdentifier("signIn.code")
            }
            Button("Sign in") {
                focus = nil
                verifyIfNeeded()
            }
            .buttonStyle(WorkoutButtonStyle(variant: .primary, size: .large))
            .disabled(code.count < 6 || !account.captchaAvailable)
            .accessibilityIdentifier("signIn.verify")
            Button("Use a different email") {
                returningToEmail = true
                code = ""
                account.useDifferentEmail()
            }
            .buttonStyle(WorkoutButtonStyle(variant: .ghost))
            .accessibilityIdentifier("signIn.differentEmail")
        }
        if busy { ProgressView().frame(maxWidth: .infinity).accessibilityLabel("Working") }
    }

    private func send() {
        guard !sent, !email.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        verifyIfNeeded()
    }

    private func verifyIfNeeded() {
        guard !busy, challenge == nil, account.captchaAvailable else { return }
        if let page = account.verificationPage {
            focus = nil
            challenge = Challenge(page: page, attempt: account.snapshot.attempt?.id)
        } else {
            submit(nil)
        }
    }

    private func submit(_ token: String?) {
        if sent { account.verify(code, verification: token) }
        else { account.sendCode(to: email, verification: token) }
    }
}
