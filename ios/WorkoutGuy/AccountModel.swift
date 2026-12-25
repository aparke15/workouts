import AuthenticationServices
import Network
import SwiftUI
import WorkoutDomain
import WorkoutStore
import WorkoutSync

/// A failure to show. Never provider text, codes or callback URLs.
struct AccountProblem: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
    /// Sign-out found unsent or refused edits, or a workout in progress.
    var confirmDiscard = false
    /// The owner may never get back in. Offer to remove their data here.
    var confirmRemoval = false
}

/// The app's account shell over AccountService (ios/docs/auth-sync.md).
/// One queue: sign-in, sync, switch and sign-out never interleave. Snapshots
/// apply only when newer, and TrainingModel leaves the old scope before any
/// row of the next one is read.
@MainActor @Observable
final class AccountModel {
    private(set) var snapshot = AccountSnapshot.initial
    /// A person-started step is running (sign-in, switch, sign-out).
    private(set) var working = false
    var problem: AccountProblem?
    private(set) var online = true
    /// Email typed for the current email attempt, for "check … for a code".
    private(set) var email = ""

    @ObservationIgnored private var service: AccountService?
    @ObservationIgnored private weak var training: TrainingModel?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var editDebounce: Task<Void, Never>?
    @ObservationIgnored private var periodic: Task<Void, Never>?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var captchaCount = 0
    @ObservationIgnored private var configured = false
    #if DEBUG
    @ObservationIgnored private(set) var synthetic: SyntheticAccountServer?
    @ObservationIgnored private var staleGoalReview = false
    #endif

    /// Web runner.ts: every five minutes while open, two seconds after an edit.
    static let periodicInterval: Duration = .seconds(300)
    static let editDelay: Duration = .seconds(2)

    // MARK: launch

    func start(_ training: TrainingModel) async {
        guard service == nil else { return }
        self.training = training
        training.onAccountEdit = { [weak self] in self?.edited() }
        let writer: WorkoutStore
        do { writer = try await training.openWriter() } catch { return }
        guard service == nil else { return }
        let environment = makeEnvironment()
        service = AccountService(store: writer, environment: environment,
                                 stamp: { TrainingWrite(at: TrainingModel.now, ids: RandomIDs()) })
        configured = environment.isConfigured
        if configured { watchNetwork() }
        run { service, online in await service.start(online: online) }
    }

    private func makeEnvironment() -> AccountEnvironment {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-syntheticAccount") {
            guard TrainingDebug.testing, arguments.contains("-checkOfflineLaunch") else {
                return .unconfigured
            }
            var folder = URL.applicationSupportDirectory
            TrainingDebug.scope(&folder)
            let directory = folder.appending(path: "synthetic-account")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var options = SyntheticAccountServer.Options()
            options.captchaRequired = arguments.contains("-syntheticCaptcha")
            options.google = !arguments.contains("-syntheticNoGoogle")
            if arguments.contains("-syntheticShortSession") { options.sessionLifetime = 8_000 }
            options.refuseSettings = arguments.contains("-syntheticRefuseSettings")
            let server = SyntheticAccountServer(options: options, file: directory.appending(path: "server.json"),
                                                now: { TrainingModel.now })
            if arguments.contains("-syntheticServerOffline") { server.setOnline(false) }
            if arguments.contains("-syntheticRevoke") { server.revokeSessions() }
            if arguments.contains("-syntheticRestoredGoals"), let programs = try? BackupTestFiles.accountGoals() {
                try? server.seedPersonalSpace("restored@example.invalid", backup: programs)
            }
            staleGoalReview = arguments.contains("-staleGoalReview")
            synthetic = server
            return .synthetic(server, folder: directory)
        }
        #endif
        guard LiveSync.isEnabled, let configuration = LiveSyncConfiguration(info: Bundle.main.infoDictionary ?? [:]),
              let live = try? AccountEnvironment.live(configuration, namespace: Self.installation(),
                                                      now: { TrainingModel.now })
        else { return .unconfigured }
        return live
    }

    /// Keychain items are per installation, never shared between installs.
    private static func installation() -> UUID {
        let key = "WorkoutSyncInstallation"
        if let text = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: text) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    private func watchNetwork() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in self?.reachability(up) }
        }
        monitor.start(queue: DispatchQueue(label: "workoutguy.account.path"))
        self.monitor = monitor
    }

    private func reachability(_ up: Bool) {
        #if DEBUG
        // Synthetic runs control the network from the server, not the device.
        if synthetic != nil { return }
        #endif
        let reconnected = up && !online
        online = up
        if reconnected { sync() }
    }

    // MARK: triggers

    /// Foreground and launch (web: start, focus, online).
    func activate(_ active: Bool) {
        periodic?.cancel()
        periodic = nil
        guard active, service != nil, configured else { return }
        sync()
        periodic = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.periodicInterval)
                guard !Task.isCancelled else { return }
                self?.sync()
            }
        }
    }

    func sync() {
        run { service, online in await service.sync(online: online) }
    }

    /// Save the choices for restored goals and finish the first sync.
    func resolveGoals(_ resolution: GoalResolution) {
        guard let scope = snapshot.context?.scope else { return }
        #if DEBUG
        if staleGoalReview {
            staleGoalReview = false
            synthetic?.peerRename(space: "space-synthetic-restored", program: "p", name: "Renamed elsewhere",
                                  at: TrainingModel.now)
        }
        #endif
        run(user: true) { service, online in
            try await service.resolveGoals(resolution, from: scope, online: online)
        }
    }

    /// The person asked again whether a held review can be settled.
    func checkGoals() {
        run(user: true) { service, online in
            let next = await service.sync(online: online)
            switch next.activity {
            case .offline: throw AccountError.offline
            case .failed(.unavailable): throw AccountError.unavailable
            default: return next
            }
        }
    }

    private func edited() {
        editDebounce?.cancel()
        editDebounce = Task { [weak self] in
            try? await Task.sleep(for: Self.editDelay)
            guard !Task.isCancelled else { return }
            self?.run { service, online in await service.syncIfPending(online: online) }
        }
    }

    // MARK: sign-in (web Welcome)

    /// Live CAPTCHA has no native widget yet, so a build that requires it
    /// fails closed. Synthetic builds mint a fresh token for every step.
    var captchaAvailable: Bool {
        guard snapshot.captchaRequired else { return true }
        #if DEBUG
        return synthetic != nil
        #else
        return false
        #endif
    }

    private func captcha() -> String? {
        guard snapshot.captchaRequired else { return nil }
        #if DEBUG
        if synthetic != nil {
            captchaCount += 1
            return "synthetic-captcha-\(captchaCount)"
        }
        #endif
        return nil
    }

    /// The sheet says what signing in does with this iPhone's workouts.
    func reviewSignIn() {
        run { service, _ in await service.reviewSignIn() }
    }

    func sendCode(to address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard captchaAvailable else { return report(AccountError.captchaRequired) }
        let token = captcha()
        email = trimmed
        run(user: true) { service, _ in try await service.sendCode(to: trimmed, captcha: token) }
    }

    func verify(_ code: String) {
        guard let attempt = snapshot.attempt, attempt.kind == .email else { return report(AccountError.staleAttempt) }
        guard captchaAvailable else { return report(AccountError.captchaRequired) }
        let token = captcha()
        let digits = code.filter(\.isNumber)
        run(user: true) { service, _ in try await service.verify(attempt.id, code: digits, captcha: token) }
        // First load and onboarding follow at once, as on web.
        sync()
    }

    func useDifferentEmail() {
        email = ""
        run { service, _ in await service.cancelSignIn() }
    }

    /// ASWebAuthenticationSession with an ephemeral browser session and the
    /// app's callback scheme. The callback is parsed in WorkoutSync only.
    func signInWithGoogle(_ browser: WebAuthenticationSession) {
        run(user: true) { [weak self] service, _ in
            let request = try await service.beginGoogle()
            var callback: URL?
            var failed = false
            #if DEBUG
            if let server = self?.synthetic {
                let approve = !ProcessInfo.processInfo.arguments.contains("-syntheticGoogleCancel")
                return try await service.finishGoogle(request.attempt, callback: server.googleCallback(approve: approve))
            }
            #endif
            do {
                callback = try await browser.authenticate(using: request.url, callbackURLScheme: request.callbackScheme,
                                                          preferredBrowserSession: .ephemeral)
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                callback = nil
            } catch {
                failed = true
            }
            let finished = try await service.finishGoogle(request.attempt, callback: callback)
            if failed { throw AccountError.unavailable }
            return finished
        }
        sync()
    }

    // MARK: onboarding and transitions

    func chooseAccountType(_ type: AccountType) {
        guard let scope = snapshot.context?.scope else { return }
        run(user: true) { service, _ in try await service.chooseAccountType(type, from: scope) }
        // Web: an individual account starts in its own space. A trainer
        // chooses from the onboarding screen; dashboards come with #122.
        if type == .individual { openPersonalSpace() }
    }

    /// Reads the scope when it runs, after any queued step before it.
    func openPersonalSpace() {
        run(user: true) { [weak self] service, online in
            guard let scope = self?.snapshot.context?.scope else { throw AccountError.scopeChanged }
            return try await service.openPersonalSpace(from: scope, online: online)
        }
    }

    /// For feature views (#122): a switch requested under the scope they read.
    func request(_ transition: SessionTransition, from scope: ScopeToken) {
        run(user: true) { service, online in try await service.request(transition, from: scope, online: online) }
    }

    func signOut(discardUnsent: Bool = false) {
        run(user: true, signingOut: true) { service, online in try await service.signOut(discardUnsent: discardUnsent, online: online) }
    }

    /// Counts what would be lost, then asks. Only a closed account offers this.
    func reviewRemoval() {
        run(user: true) { [weak self] service, _ in
            let losses = try await service.accountLosses()
            self?.problem = AccountProblem(title: "Remove account data?", message: Self.removalMessage(losses),
                                           confirmRemoval: true)
            return await service.snapshot()
        }
    }

    func removeAccountData() {
        run(user: true) { service, online in try await service.removeAccountData(online: online) }
    }

    static func removalMessage(_ losses: AccountLosses) -> String {
        var lost = [String]()
        if losses.changes > 0 {
            lost.append(losses.changes == 1 ? "1 change that never synced" : "\(losses.changes) changes that never synced")
        }
        if losses.activeWorkout { lost.append("the workout in progress") }
        let first = lost.isEmpty
            ? "This iPhone has no unsynced changes to lose."
            : "This permanently deletes \(lost.joined(separator: " and "))."
        return first + " It removes the account’s workouts from this iPhone and doesn’t delete the account itself."
    }

    /// The seam for feature views: authorized scoped work under the scope
    /// they were given. Throws AccountError.scopeChanged once it is stale.
    func scoped(_ request: ScopedRequest, in scope: ScopeToken) async throws -> Data {
        guard let service else { throw AccountError.notConfigured }
        return try await service.scoped(request, in: scope)
    }

    // MARK: queue

    private func run(user: Bool = false, signingOut: Bool = false,
                     _ operation: @escaping @MainActor (AccountService, Bool) async throws -> AccountSnapshot) {
        let previous = queue
        queue = Task { [weak self] in
            await previous?.value
            guard let self, let service = self.service else { return }
            if user { self.working = true }
            do {
                let next = try await operation(service, self.online)
                await self.apply(next)
            } catch {
                await self.apply(await service.snapshot())
                self.report(error, signingOut: signingOut)
            }
            if user { self.working = false }
        }
    }

    private func apply(_ next: AccountSnapshot) async {
        guard next.revision > snapshot.revision else { return }
        // Settled goals are on this iPhone even if the push after them failed.
        let synced = next.lastSyncedAt != snapshot.lastSyncedAt
            || (snapshot.goalReview != nil && next.goalReview == nil)
        snapshot = next
        await settleTraining(reload: synced)
    }

    /// Training shows exactly the scope the latest snapshot allows.
    private func settleTraining(reload: Bool) async {
        guard let training, let service else { return }
        training.canEditPrograms = snapshot.context?.canEditPrograms ?? true
        switch snapshot.phase {
        case .unavailable, .signedOut:
            if training.accountScope != nil || training.store?.isLocal == false { training.leaveScope() }
            // Local again after sign-out, or still closed account data: open() decides.
            if training.snapshot == nil { await training.open() }
        case .ready, .locked, .signingOut:
            if let scope = snapshot.trainingScope {
                if training.accountScope != scope {
                    await training.enterAccount(service, scope: scope)
                } else if reload {
                    await training.reloadAccount(scope)
                }
            } else if training.accountScope != nil || training.store != nil || training.snapshot != nil {
                training.leaveScope()
            }
        }
    }

    /// True while training must stay hidden: no validated grant for a shown space.
    func gatesTraining(_ training: TrainingModel) -> Bool {
        switch snapshot.phase {
        case .ready: snapshot.trainingScope == nil
        case .locked, .signingOut: true
        case .unavailable, .signedOut: training.accountOwned
        }
    }

    /// Only a sign-out may offer to discard. The same failures refuse a space switch.
    private func report(_ error: Error, signingOut: Bool = false) {
        if error is CancellationError { return }
        if let refusal = error as? GoalReviewError {
            problem = switch refusal {
            case .changed:
                AccountProblem(title: "Goals changed", message: "Goals or workouts changed after you opened this review. Nothing was saved. Compare them and choose again.")
            case .clock:
                AccountProblem(title: "Check the clock", message: "Nothing was saved. To keep this iPhone’s goals, try again when the device clock is later than both versions.")
            }
            return
        }
        let failure = error as? AccountError
        if signingOut, failure == .unsentChanges || failure == .activeWorkout {
            let count = snapshot.pending + snapshot.refused
            problem = AccountProblem(
                title: "Sign out?",
                message: failure == .activeWorkout
                    ? "A workout is in progress. Signing out now discards it from this iPhone."
                    : "\(count == 1 ? "1 change hasn’t" : "\(count) changes haven’t") synced. Signing out now removes \(count == 1 ? "it" : "them") from this iPhone.",
                confirmDiscard: true)
            return
        }
        problem = AccountProblem(title: Self.title(failure), message: Self.message(failure))
    }

    static func title(_ error: AccountError?) -> String {
        switch error {
        case .cancelled?: "Sign-in cancelled"
        case .offline?: "You’re offline"
        case .otherAccount?: "Can’t sign in here yet"
        default: "Couldn’t continue"
        }
    }

    static func message(_ error: AccountError?) -> String {
        switch error {
        case .invalidEmail?: "Enter a valid email address."
        case .invalidCode?: "That code didn’t work. Check the latest email and try again."
        case .captchaRequired?: "Verification isn’t available. Try again later."
        case .staleAttempt?, .expired?: "That sign-in expired. Start again."
        case .cancelled?: "Google sign-in was cancelled."
        case .offline?: "Your workouts stay on this iPhone. Try again when you’re connected."
        case .refused?: "Too many attempts. Wait a little and try again."
        case .signInAgain?: "Sign in again to keep syncing. Unsent changes stay on this iPhone."
        case .otherAccount?: "This iPhone holds data for another account. Sign in with that account, or close this and choose Remove account data."
        case .activeWorkout?: "Finish or discard the workout in progress first."
        case .unsentChanges?: "Some changes haven’t synced yet. Sync, then try again."
        case .busy?, .loading?: "Still syncing. Try again in a moment."
        case .scopeChanged?, .denied?: "Your spaces changed. Check the latest and try again."
        case .notConfigured?: "Sync is not set up in this build."
        case .pendingSignOut?: "Sign-out is still finishing. Try again when you’re connected."
        case .removalUnfinished?: "The account is closed, but this iPhone couldn’t finish removing its data. Try again."
        case .storage?: "This iPhone couldn’t read the saved sign-in. Sign in again."
        default: "Something went wrong. Nothing was changed."
        }
    }
}
