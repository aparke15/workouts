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
    /// Any queued step is running, such as a sync. Snapshots arrive only when
    /// a step ends, so this is what shows that a retry is under way.
    private(set) var stepping = false
    var problem: AccountProblem?
    /// The switcher sheet, presented once by the app root (AccountSpacesView).
    var choosingSpace = false
    /// A refused switch, or a space this account lost. Shown by the same root.
    var spaceProblem: AccountProblem?
    /// Completed switches. The app then opens Workout, as web opens Today.
    private(set) var switches = 0
    private(set) var online = true
    /// Email typed for the current email attempt, for "check … for a code".
    private(set) var email = ""

    @ObservationIgnored private var service: AccountService?
    @ObservationIgnored private weak var training: TrainingModel?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var editDebounce: Task<Void, Never>?
    @ObservationIgnored private var periodic: Task<Void, Never>?
    @ObservationIgnored private var loadingRetry: Task<Void, Never>?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var captchaCount = 0
    @ObservationIgnored private var appleNotices: Task<Void, Never>?
    private(set) var verificationPage: SignInVerification?
    private(set) var configured = false
    @ObservationIgnored private var coach: CoachingCoordinator?
    #if DEBUG
    @ObservationIgnored private(set) var synthetic: SyntheticAccountServer?
    @ObservationIgnored private var staleGoalReview = false
    #endif

    /// Web runner.ts: every five minutes while open, two seconds after an edit.
    static let periodicInterval: Duration = .seconds(300)
    static let editDelay: Duration = .seconds(2)
    /// A first load that stopped while online tries again this soon (web LOADING_RETRY_MS).
    static let loadingRetryDelay: Duration = .seconds(15)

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
        run { service, online in await service.start(online: online) }
        // Let the scene trigger the first sync only after start is in the queue.
        configured = environment.isConfigured
        #if DEBUG
        if synthetic != nil, TrainingDebug.testing {
            training.debug.switchAccount = { [weak self] in
                guard let self, self.synthetic != nil else { return }
                // Only the offline UI fixtures use this queue. Finish each step
                // before returning the held reply to the view model.
                self.signOut(discardUnsent: true)
                await self.queue?.value
                self.sendCode(to: "b@example.invalid")
                await self.queue?.value
                self.verify(SyntheticAccountServer.code)
                await self.queue?.value
            }
        }
        #endif
        if configured {
            watchNetwork()
            watchAppleAccess()
        }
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
            if options.captchaRequired, arguments.contains("-syntheticVerificationPage") {
                verificationPage = VerificationFixture.page
            }
            options.google = !arguments.contains("-syntheticNoGoogle")
            options.apple = arguments.contains("-syntheticApple")
            if arguments.contains("-syntheticShortSession") { options.sessionLifetime = 8_000 }
            options.refuseSettings = arguments.contains("-syntheticRefuseSettings")
            let server = SyntheticAccountServer(options: options, file: directory.appending(path: "server.json"),
                                                now: { TrainingModel.now })
            if arguments.contains("-syntheticServerOffline") { server.setOnline(false) }
            if arguments.contains("-syntheticLoadFails") { server.refuseSpacePulls(.max) }
            if arguments.contains("-syntheticLoadFailsOnce") { server.refuseSpacePulls(1) }
            if arguments.contains("-syntheticRevoke") { server.revokeSessions() }
            if arguments.contains("-syntheticPeerRename") {
                server.peerRename(space: "space-a", program: "program-a", name: "Winter training", at: TrainingModel.now)
            }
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
        if configuration.captchaRequired {
            verificationPage = SignInVerification(info: Bundle.main.infoDictionary ?? [:])
        }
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

    enum LoadingStop { case offline, server }

    /// Why the first load isn't running, or nil while it is or is about to.
    var loadingStopped: LoadingStop? {
        guard snapshot.phase == .ready, snapshot.spaceLocked, !stepping else { return nil }
        if !online { return .offline }
        switch snapshot.activity {
        case .offline: return .offline
        case .failed: return .server
        case .idle, .syncing: return nil
        }
    }

    // MARK: triggers

    /// Foreground and launch (web: start, focus, online).
    func activate(_ active: Bool) {
        self.active = active
        periodic?.cancel()
        periodic = nil
        loadingRetry?.cancel()
        guard active, service != nil, configured else { return }
        sync()
        checkAppleAccess()
        periodic = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.periodicInterval)
                guard !Task.isCancelled else { return }
                self?.sync()
            }
        }
    }

    func sync() {
        loadingRetry?.cancel()
        run { service, online in await service.sync(online: online) }
    }

    /// The person asked again from the closed screen.
    func tryAgain() {
        #if DEBUG
        // -syntheticLoadFails lasts until someone taps Try again.
        synthetic?.refuseSpacePulls(0)
        #endif
        sync()
    }

    /// The space can't be used until its first load finishes, so don't leave
    /// a stopped one to the periodic sync. Reconnecting syncs by itself.
    private func scheduleLoadingRetry() {
        loadingRetry?.cancel()
        guard active, online, snapshot.phase == .ready, snapshot.spaceLocked else { return }
        loadingRetry = Task { [weak self] in
            try? await Task.sleep(for: Self.loadingRetryDelay)
            guard !Task.isCancelled else { return }
            self?.sync()
        }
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

    /// A missing verification page must never silently turn off CAPTCHA.
    var captchaAvailable: Bool {
        guard snapshot.captchaRequired, verificationPage == nil else { return true }
        #if DEBUG
        return synthetic != nil
        #else
        return false
        #endif
    }

    private func captcha(_ response: String?) -> String? {
        guard snapshot.captchaRequired else { return nil }
        if verificationPage != nil { return response }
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

    func sendCode(to address: String, verification: String? = nil) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = captcha(verification)
        guard !snapshot.captchaRequired || token != nil else { return report(AccountError.captchaRequired) }
        email = trimmed
        run(user: true) { service, _ in try await service.sendCode(to: trimmed, captcha: token) }
    }

    func verify(_ code: String, verification: String? = nil) {
        guard let attempt = snapshot.attempt, attempt.kind == .email else { return report(AccountError.staleAttempt) }
        let token = captcha(verification)
        guard !snapshot.captchaRequired || token != nil else { return report(AccountError.captchaRequired) }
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

    /// Apple's own sheet. Closing it is a choice, not a failure, so it only
    /// returns to the sign-in screen.
    func signInWithApple(_ controller: AuthorizationController) {
        run(user: true) { [weak self] service, _ in
            let request = try await service.beginApple()
            do {
                let result = try await self?.authorizeApple(controller, nonce: request.nonce)
                return try await service.finishApple(request.attempt, token: result?.token)
            } catch AccountError.cancelled {
                return await service.snapshot()
            } catch {
                _ = await service.cancelSignIn()
                throw error
            }
        }
        sync()
    }

    private func authorizeApple(_ controller: AuthorizationController, nonce: String?) async throws -> AppleAuthorization? {
        #if DEBUG
        if synthetic != nil {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-syntheticAppleCancel") { return nil }
            if arguments.contains("-syntheticAppleMissing") { throw AccountError.appleAccountMissing }
            return AppleAuthorization(token: nonce.map(SyntheticAccountServer.appleToken),
                                      code: SyntheticAccountServer.appleCode)
        }
        #endif
        return try await AppleSheet.authorize(controller, nonce: nonce)
    }

    /// The step before deleting an account. Call it inside the deletion's own
    /// turn in the queue, right before the server deletes. It never throws:
    /// after `.byHand`, delete anyway and offer `AppleAccess.help`. Nil means
    /// this account has no Apple identity (ios/docs/apple-sign-in.md).
    func revokeAppleBeforeDeletion(_ service: AccountService, controller: AuthorizationController) async -> AppleRevocation? {
        let now = await service.snapshot()
        guard now.identity?.appleUser != nil, let scope = now.context?.scope else { return nil }
        guard now.appleAvailable else { return .byHand }
        let result = try? await authorizeApple(controller, nonce: nil)
        return await service.revokeApple(code: result?.code, from: scope)
    }

    // MARK: Apple access removed in the person's Apple settings

    private func watchAppleAccess() {
        appleNotices = Task { [weak self] in
            let name = ASAuthorizationAppleIDProvider.credentialRevokedNotification
            for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) {
                self?.checkAppleAccess()
            }
        }
    }

    /// Asked outside the queue, so a slow answer never holds up sync. The
    /// service ignores an answer about anyone but the person signed in now.
    private func checkAppleAccess() {
        guard snapshot.appleAvailable, snapshot.phase == .ready, let identity = snapshot.identity, identity.appleOnly,
              let user = identity.appleUser else { return }
        Task { [weak self] in
            guard let self, await self.appleAccessRemoved(user) else { return }
            self.run { [weak self] service, _ in
                let next = await service.appleAccessRemoved(user: user)
                if next.phase == .locked(.signInAgain) {
                    self?.problem = AccountProblem(title: "Apple access was removed",
                                                   message: "Sign in with Apple is turned off for workout guy in your Apple Account settings, so this iPhone closed your account. Sign in with Apple again to open it. Unsent changes stay on this iPhone.")
                }
                return next
            }
        }
    }

    private func appleAccessRemoved(_ user: String) async -> Bool {
        #if DEBUG
        if synthetic != nil { return ProcessInfo.processInfo.arguments.contains("-syntheticAppleRevoked") }
        #endif
        return await AppleSheet.accessRemoved(user: user)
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

    /// Show another space, requested under the scope the switcher read. Nil
    /// opens the account's own programs, made now if it has none (web
    /// openMyPrograms).
    func switchSpace(to space: AccountSpace?, from scope: ScopeToken) {
        run(user: true, finished: { [weak self] in self?.switched(to: space, $0) }) { service, online in
            guard let space else { return try await service.openPersonalSpace(from: scope, online: online) }
            return try await service.request(.switchSpace(space.id), from: scope, online: online)
        }
    }

    private func switched(to space: AccountSpace?, _ error: Error?) {
        if let error {
            guard !(error is CancellationError) else { return }
            let failure = error as? AccountError
            spaceProblem = AccountProblem(title: failure == .offline ? Self.title(failure) : "Couldn’t switch",
                                          message: failure == .unsentChanges && snapshot.pending == 0 && snapshot.refused > 0
                                              ? Self.refusedBeforeSwitch(snapshot.refused) : Self.message(failure))
            return
        }
        choosingSpace = false
        // A sign-in that ended on the way shows its own screen instead.
        guard let shown = snapshot.context?.shownSpace,
              space.map({ $0.id.utf8.elementsEqual(shown.id.utf8) }) ?? (shown.role == .personal) else { return }
        switches += 1
        UIAccessibility.post(notification: .announcement, argument: "Switched to \(shown.title)")
    }

    static func refusedBeforeSwitch(_ count: Int) -> String {
        count == 1
            ? "The server refused 1 change, so it’s only on this iPhone. Switching would lose it. Edit it so it can sync, then try again."
            : "The server refused \(count) changes, so they’re only on this iPhone. Switching would lose them. Edit them so they can sync, then try again."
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

    // MARK: coaching (#122)

    /// The one coaching coordinator over this account's session. Its switches
    /// and syncs take their turn in the queue below. Nil without a provider.
    func coaching() -> CoachingCoordinator? {
        guard configured, let service else { return nil }
        if let coach { return coach }
        let authority = SessionCoachingAuthority(service: service) { [weak self] user, step in
            guard let self else { throw CoachingError.locked }
            return try await self.inTurn(user, step)
        }
        let made = CoachingCoordinator(authority: authority, calendar: .current, ids: RandomIDs(),
                                       now: { TrainingModel.now })
        coach = made
        return made
    }

    private func inTurn(_ user: Bool, _ step: @escaping CoachingStep) async throws -> AccountSnapshot {
        let error: Error? = await withCheckedContinuation { reply in
            run(user: user, finished: { reply.resume(returning: $0) }) { service, online in
                try await step(service, online)
            }
        }
        if let error { throw error }
        return snapshot
    }

    // MARK: queue

    private func run(user: Bool = false, signingOut: Bool = false, finished: (@MainActor (Error?) -> Void)? = nil,
                     _ operation: @escaping @MainActor (AccountService, Bool) async throws -> AccountSnapshot) {
        let previous = queue
        queue = Task { [weak self] in
            await previous?.value
            guard let self, let service = self.service else { return }
            if user { self.working = true }
            self.stepping = true
            do {
                let next = try await operation(service, self.online)
                await self.apply(next)
                finished?(nil)
            } catch {
                await self.apply(await service.snapshot())
                if let finished { finished(error) } else { self.report(error, signingOut: signingOut) }
            }
            if user { self.working = false }
            self.stepping = false
        }
    }

    private func apply(_ next: AccountSnapshot) async {
        guard next.revision > snapshot.revision else { return }
        // Settled goals are on this iPhone even if the push after them failed.
        let synced = next.lastSyncedAt != snapshot.lastSyncedAt
            || (snapshot.goalReview != nil && next.goalReview == nil)
        if !working, let lost = Self.lostSpace(snapshot, next) {
            spaceProblem = AccountProblem(title: "Space no longer available",
                                          message: "You no longer have access to “\(lost.title)”. Its workouts were removed from this iPhone.")
        }
        let opened = snapshot.phase != .ready && next.phase == .ready
        snapshot = next
        scheduleLoadingRetry()
        await settleTraining(reload: synced)
        if opened { checkAppleAccess() }
    }

    /// Only a removal changes the space of a signed-in account by itself.
    private static func lostSpace(_ old: AccountSnapshot, _ new: AccountSnapshot) -> AccountSpace? {
        guard old.phase == .ready, new.phase == .ready, let before = old.context, let after = new.context,
              before.account == after.account, let lost = before.shownSpace,
              !lost.id.utf8.elementsEqual((after.space ?? "").utf8) else { return nil }
        return lost
    }

    /// Training shows exactly the scope the latest snapshot allows.
    private func settleTraining(reload: Bool) async {
        guard let training, let service else { return }
        training.canEditPrograms = snapshot.context?.canEditPrograms ?? true
        training.ownerJournalScope = snapshot.ownerJournalScope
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
        case .appleAccountMissing?: "This iPhone needs an Apple Account for this. Sign in to one in Settings, or use your email instead."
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
