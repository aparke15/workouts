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
    /// A deletion ended without ending Apple's access. Offer Apple's steps.
    var apple = false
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
    /// The delete-account sheet and how a deletion ended (AccountDeletionView).
    var deletingAccount = false
    private(set) var deletionReview: AccountDeletionReview?
    /// Why the sheet couldn't check or delete. Nothing was deleted.
    private(set) var deletionProblem: String?
    var deletionNotice: AccountProblem?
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
    /// The running sync, so leaving a space that is still loading needn't
    /// wait for it. Syncs asked for before `loadsLeft` changed are skipped.
    @ObservationIgnored private var load: Task<AccountSnapshot, Never>?
    @ObservationIgnored private var loadsLeft = 0
    /// A switch was asked for and hasn't ended. It may wait for a queued step.
    private(set) var switching = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var lastShown: (account: String, space: AccountSpace)?
    @ObservationIgnored private var captchaCount = 0
    @ObservationIgnored private var appleNotices: Task<Void, Never>?
    private(set) var verificationPage: SignInVerification?
    private(set) var configured = false
    @ObservationIgnored private var coach: CoachingCoordinator?
    /// The coaching screen is leaving or deleting, and says how it went.
    @ObservationIgnored private var coachingDeparts = false
    @ObservationIgnored private var announced: UUID?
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
            options.departures = !arguments.contains("-syntheticOldServer")
            let server = SyntheticAccountServer(options: options, file: directory.appending(path: "server.json"),
                                                now: { TrainingModel.now })
            if arguments.contains("-syntheticServerOffline") { server.setOnline(false) }
            // The server file keeps an earlier launch's lost connection.
            if arguments.contains("-syntheticServerOnline") { server.setOnline(true) }
            if arguments.contains("-syntheticServerStalled") { server.holdNextRenewal() }
            if arguments.contains("-syntheticRemoved") {
                server.removeMembership("client@example.invalid", space: "space-coach")
            }
            if arguments.contains("-syntheticClientNote") { server.seedClientNote() }
            if arguments.contains("-syntheticLibrary") { server.seedLibrary() }
            if let at = arguments.firstIndex(of: "-syntheticDeparture"), arguments.indices.contains(at + 1),
               let how = SyntheticAccountServer.Disruption(rawValue: arguments[at + 1]) {
                server.disruptNextDeparture(how)
            }
            if arguments.contains("-syntheticLoadFails") { server.refuseSpacePulls(.max) }
            if arguments.contains("-syntheticLoadFailsOnce") { server.refuseSpacePulls(1) }
            if arguments.contains("-syntheticClientLoadFails") { server.setPullFault(.fails, space: "space-coach") }
            if arguments.contains("-syntheticClientLoadStalls") {
                server.setPullFault(.stalls(SyntheticGate()), space: "space-coach")
            }
            if arguments.contains("-syntheticRevoke") { server.revokeSessions() }
            if arguments.contains("-syntheticDeletedElsewhere") { server.deleteAccount("a@example.invalid") }
            for (flag, fault) in [("-syntheticRefuseDeletion", SyntheticAccountServer.DeletionFault.refuse),
                                  ("-syntheticLostDeletion", .loseReply)] where arguments.contains(flag) {
                server.failNextDeletion(fault)
                if fault == .loseReply { server.goOfflineAfterDeletion() }
            }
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
        let left = loadsLeft
        run { [weak self] service, online in
            guard let self, self.loadsLeft == left else { return await service.snapshot() }
            let load = Task { await service.sync(online: online) }
            self.load = load
            defer { self.load = nil }
            return await load.value
        }
    }

    /// Nothing of a locked space is in use, and a load that is cut off
    /// resumes at its cursor.
    private func leaveLoading() {
        guard snapshot.phase == .ready, snapshot.spaceLocked else { return }
        loadsLeft += 1
        load?.cancel()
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

    /// Each try takes its own check, as Auth asks for one here too.
    func signIn(with password: String, email address: String, verification: String? = nil) {
        let token = captcha(verification)
        guard !snapshot.captchaRequired || token != nil else { return report(AccountError.captchaRequired) }
        run(user: true) { service, _ in try await service.signIn(email: address, password: password, captcha: token) }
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
        guard !switching else { return }
        switching = true
        leaveLoading()
        run(user: true, finished: { [weak self] error in
            self?.switching = false
            self?.switched(to: space, error)
            // Load the new space, or carry on with the one still shown. The
            // loading screen offers another switch meanwhile.
            self?.sync()
        }) { service, online in
            guard let space else { return try await service.openPersonalSpace(from: scope, online: online, load: false) }
            return try await service.request(.switchSpace(space.id), from: scope, online: online, load: false)
        }
    }

    private func switched(to space: AccountSpace?, _ error: Error?) {
        if let error {
            guard !(error is CancellationError) else { return }
            let failure = error as? AccountError
            spaceProblem = AccountProblem(title: failure == .offline ? Self.title(failure) : "Couldn’t switch",
                                          message: failure == .unsentChanges && snapshot.pending == 0 && snapshot.refusedInSpace > 0
                                              ? Self.refusedBeforeSwitch(snapshot.refusedInSpace) : Self.message(failure))
            return
        }
        choosingSpace = false
        // A sign-in that ended on the way shows its own screen instead.
        guard let shown = snapshot.context?.shownSpace,
              space.map({ $0.id.utf8.elementsEqual(shown.id.utf8) }) ?? (shown.role == .personal) else { return }
        opened(shown.title)
    }

    /// A space is open: the app goes to its Workout tab. Coaching's client
    /// cards report theirs here too.
    func opened(_ title: String) {
        switches += 1
        UIAccessibility.post(notification: .announcement, argument: "Switched to \(title)")
    }

    static func refusedBeforeSwitch(_ count: Int) -> String {
        count == 1
            ? "The server refused 1 change, so it’s only on this iPhone. Switching would lose it. The Account tab says what it is. Edit or delete it, then try again."
            : "The server refused \(count) changes, so they’re only on this iPhone. Switching would lose them. The Account tab lists them. Edit or delete them, then try again."
    }

    func signOut(discardUnsent: Bool = false) {
        run(user: true, signingOut: true) { service, online in try await service.signOut(discardUnsent: discardUnsent, online: online) }
    }

    /// Counts what would be lost, then asks. Only a closed account offers this.
    func reviewRemoval() {
        run(user: true) { [weak self] service, _ in
            let losses = try await service.accountLosses()
            let state = await service.snapshot()
            self?.problem = AccountProblem(title: "Remove account data?",
                                           message: Self.removalMessage(losses, phase: state.phase), confirmRemoval: true)
            return state
        }
    }

    func removeAccountData() {
        run(user: true) { service, online in try await service.removeAccountData(online: online) }
    }

    static func removalMessage(_ losses: AccountLosses, phase: AccountSnapshot.Phase) -> String {
        var lost = [String]()
        if losses.changes > 0 {
            lost.append(losses.changes == 1 ? "1 change that never synced" : "\(losses.changes) changes that never synced")
        }
        if losses.activeWorkout { lost.append("the workout in progress") }
        let first = lost.isEmpty
            ? "This iPhone has no unsynced changes to lose."
            : "This permanently deletes \(lost.joined(separator: " and "))."
        let rest = switch phase {
        case .locked(.deleted): " It removes the deleted account’s workouts from this iPhone."
        case .deleting: " This iPhone then stops trying to delete the account, and the server hasn’t confirmed that it’s gone."
        default: " It removes the account’s workouts from this iPhone and doesn’t delete the account itself."
        }
        return first + rest
    }

    // MARK: deleting the account

    static let appleByHand = "Apple still lists workout guy under Sign in with Apple. You can remove it in your Apple Account settings."
    static let deletedMessage = "Everything in it was deleted, and nothing from it is left on this iPhone. You can keep using the app signed out."

    func startDeletion() {
        deletionReview = nil
        deletionProblem = nil
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-syntheticOfflineDeletion") { synthetic?.setOnline(false) }
        #endif
        deletingAccount = true
    }

    /// What deleting means right now. Reads the server, so it also shows
    /// there is a connection before the person confirms.
    func reviewDeletion() {
        deletionProblem = nil
        guard let scope = snapshot.context?.scope else {
            deletingAccount = false
            return
        }
        run(user: true, finished: { [weak self] in self?.deletionStopped($0) }) { [weak self] service, online in
            self?.deletionReview = try await service.reviewDeletion(from: scope, online: online)
            return await service.snapshot()
        }
    }

    /// Only after the typed confirmation. A deletion without an answer yet
    /// closes the sheet, and AccountGateView takes over.
    func deleteAccount(_ appleSheet: AuthorizationController) {
        deletionProblem = nil
        guard deletionReview != nil, let scope = snapshot.context?.scope else { return }
        run(user: true, finished: { [weak self] in self?.deletionStopped($0) }) { [weak self] service, online in
            // Offline nothing is deleted, so Apple isn't asked either. The
            // account is deleted even if Apple's access can't be ended.
            if online { self?.appleNeedsHand = await self?.revokeAppleBeforeDeletion(service, controller: appleSheet) == .byHand }
            return try await service.deleteAccount(from: scope, online: online)
        }
    }

    /// The last deletion couldn't end Apple's access, so its ending shows
    /// Apple's steps. Saved, because that ending can come after a relaunch.
    private(set) var appleNeedsHand = UserDefaults.standard.bool(forKey: appleNeedsHandKey) {
        didSet { UserDefaults.standard.set(appleNeedsHand, forKey: Self.appleNeedsHandKey) }
    }
    private static let appleNeedsHandKey = "account.appleNeedsHand"

    private func deletionStopped(_ error: Error?) {
        guard snapshot.phase == .ready else {
            // The sheet shows a finished deletion. Anything else has a gate.
            if !snapshot.accountDeleted { deletingAccount = false }
            return
        }
        guard let error, !(error is CancellationError) else { return }
        // A refusal can come with a new scope. Review it again before retrying.
        if snapshot.context?.scope.account != deletionReview?.account { deletionReview = nil }
        deletionProblem = switch error as? AccountError {
        case .offline?: "Deleting your account needs a connection. Nothing was deleted."
        case .scopeChanged?, .denied?: "Your spaces changed. Nothing was deleted. Try again."
        case .busy?: "Still syncing. Nothing was deleted. Try again in a moment."
        default: "The server couldn’t delete your account. Nothing was deleted. Try again."
        }
    }

    /// The seam for feature views: authorized scoped work under the scope
    /// they were given. Throws AccountError.scopeChanged once it is stale.
    func scoped(_ request: ScopedRequest, in scope: ScopeToken) async throws -> Data {
        guard let service else { throw AccountError.notConfigured }
        return try await service.scoped(request, in: scope)
    }

    /// Where an import or a restore goes, for its review.
    var restoreDestination: String {
        snapshot.context?.shownSpace?.title ?? "This iPhone · signed out"
    }

    /// A backup of the whole account, or of this iPhone when there's no
    /// connection (AccountBackup.source). BackupExportButton shows and saves it.
    func backup(in scope: ScopeToken, at: Int64,
                progress: @escaping @Sendable (AccountBackup.Progress) -> Void) async throws -> AccountBackup {
        guard let service else { throw AccountError.notConfigured }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-syntheticBackupOffline") { synthetic?.setOnline(false) }
        #endif
        do { return try await service.backup(in: scope, online: online, at: at, progress: progress) }
        catch let error as AccountError {
            // Show the account as it is now: another space, or signed out.
            if error == .scopeChanged || error == .signInAgain { sync() }
            throw error
        }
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
        if let lost = lostSpace(next), !working {
            spaceProblem = AccountProblem(title: "Space no longer available",
                                          message: "You no longer have access to “\(lost.title)”. Its workouts were removed from this iPhone, including any changes that hadn’t synced.")
        }
        // The open sheet shows how its own deletion ended.
        if !deletingAccount, next.accountDeleted, !snapshot.accountDeleted {
            deletionNotice = AccountProblem(title: "Your account was deleted", message: Self.deletedMessage, apple: appleNeedsHand)
        } else if !deletingAccount, case .deleting = snapshot.phase, next.phase == .ready {
            deletionNotice = AccountProblem(title: "Your account wasn’t deleted",
                                            message: "The server refused, so nothing was deleted. You can try again from Account.")
        }
        let opened = snapshot.phase != .ready && next.phase == .ready
        snapshot = next
        announce()
        scheduleLoadingRetry()
        await settleTraining(reload: synced)
        if opened { checkAppleAccess() }
        if synced, next.lastSyncedAt != nil { refreshLibrary() }
    }

    /// The last step of a sync (web refreshLibrary). It has its own task, so a
    /// slow answer never holds up training, a switch or a sign-out.
    private func refreshLibrary() {
        guard let service, let scope = snapshot.context?.scope else { return }
        let online = online
        Task { [weak self] in
            let changed = await service.refreshLibrary(in: scope, online: online)
            guard let self else { return }
            if changed, let training = self.training, training.accountScope == scope { await training.loadLibrary() }
            // A session the server no longer accepts closed during the refresh.
            if await !service.isCurrent(scope) { self.run { service, _ in await service.snapshot() } }
        }
    }

    /// A leave or delete can be answered long after it was asked for: at a
    /// launch, a sign-in or a sync. Say so once, wherever the person is.
    private func announce() {
        // A deleted account is refused everything. Its own screen says why.
        guard !coachingDeparts, snapshot.phase != .locked(.deleted),
              let departure = snapshot.departure, departure.answer != .waiting,
              departure.id != announced else { return }
        announced = departure.id
        spaceProblem = Self.outcome(departure)
    }

    /// The coaching screen reports its own departures, unless it closed
    /// because no space is left to show.
    func departing(_ on: Bool) {
        coachingDeparts = on
        guard !on, let departure = snapshot.departure, departure.answer != .waiting else { return }
        if snapshot.trainingScope == nil { announce() } else { announced = departure.id }
    }

    static func outcome(_ departure: SpaceDeparture) -> AccountProblem {
        switch (departure.answer, departure.action) {
        case (.accepted, .leave):
            AccountProblem(title: "You left your trainer", message: "Their program is off this iPhone. They keep it, with the sets you logged.")
        case (.accepted, .deleteSpace):
            AccountProblem(title: "Space deleted", message: "Its programs and logged sets were deleted for both of you.")
        default:
            AccountProblem(title: "Nothing was changed", message: "That space changed before this iPhone could finish. Check it and try again.")
        }
    }

    /// Only a removal changes the space of a signed-in account by itself.
    /// The connection can drop right after one, so remember the space until
    /// the account opens again.
    private func lostSpace(_ next: AccountSnapshot) -> AccountSpace? {
        // Nor is a space this person left or deleted: `announce` and the
        // coaching screen say how that ended.
        if next.departure != snapshot.departure, next.departure?.answer == .accepted { lastShown = nil }
        switch next.phase {
        case .locked:
            // A switch the person asked for, cut off halfway, is not a loss.
            if working { lastShown = nil }
            return nil
        case .deleting:
            // A refused deletion opens the same space again.
            return nil
        case .unavailable, .signedOut, .signingOut:
            lastShown = nil
            return nil
        case .ready: break
        }
        guard let context = next.context else { return nil }
        let before = lastShown
        lastShown = context.shownSpace.map { (context.account, $0) }
        guard let before, before.account == context.account,
              !before.space.id.utf8.elementsEqual((context.space ?? "").utf8) else { return nil }
        return before.space
    }

    /// What the offline notice says, or nil. The app can be open without the
    /// server: a relaunch in airplane mode, or Wi-Fi with a login page.
    var offlineNotice: String? {
        guard snapshot.trainingScope != nil else { return nil }
        if !online || snapshot.activity == .offline {
            return "You’re offline. Changes are saved on this iPhone and will sync when you’re back online."
        }
        if snapshot.activity == .failed(.unavailable) {
            return "Can’t reach your account. Changes are saved on this iPhone and will sync later."
        }
        return nil
    }

    /// Training shows exactly the scope the latest snapshot allows.
    private func settleTraining(reload: Bool) async {
        guard let training, let service else { return }
        training.canEditPrograms = snapshot.context?.canEditPrograms ?? true
        training.canWriteNotes = snapshot.context?.role != .trainer
        training.ownerJournalScope = snapshot.ownerJournalScope
        switch snapshot.phase {
        case .unavailable, .signedOut:
            if training.accountScope != nil || training.store?.isLocal == false { training.leaveScope() }
            // Local again after sign-out, or still closed account data: open() decides.
            if training.snapshot == nil { await training.open() }
        case .ready, .locked, .signingOut, .deleting:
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
        case .locked, .signingOut, .deleting: true
        case .unavailable, .signedOut: training.accountOwned
        }
    }

    /// Only a sign-out may offer to discard. The same failures refuse a space switch.
    private func report(_ error: Error, signingOut: Bool = false) {
        if error is CancellationError { return }
        if error is GoalReviewError {
            problem = AccountProblem(title: "Goals changed", message: "Goals or workouts changed after you opened this review. Nothing was saved. Compare them and choose again.")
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

    nonisolated static func message(_ error: AccountError?) -> String {
        switch error {
        case .invalidEmail?: "Enter a valid email address."
        case .invalidCode?: "That code didn’t work. Check the latest email and try again."
        case .invalidPassword?: "That email and password don’t match."
        case .captchaRequired?: "The verification didn’t go through. Try again."
        case .staleAttempt?, .expired?: "That sign-in expired. Start again."
        case .cancelled?: "Google sign-in was cancelled."
        case .appleAccountMissing?: "This iPhone needs an Apple Account for this. Sign in to one in Settings, or use your email instead."
        case .offline?: "Your workouts stay on this iPhone. Try again when you’re connected."
        case .refused?: "Too many attempts. Wait a little and try again."
        case .blocked?: AccountError.blockedMessage
        case .signInAgain?: "Sign in again to keep syncing. Unsent changes stay on this iPhone."
        case .otherAccount?: "This iPhone holds data for another account. Sign in with that account, or close this and choose Remove account data."
        case .activeWorkout?: "Finish or discard the workout in progress first."
        case .unsentChanges?: "Some changes haven’t synced yet. Sync, then try again."
        case .busy?, .loading?: "Still syncing. Try again in a moment."
        case .scopeChanged?, .denied?: "Your spaces changed. Check the latest and try again."
        case .notConfigured?: "Sync is not set up in this build."
        case .pendingSignOut?: "Sign-out is still finishing. Try again when you’re connected."
        case .deletionRefused?: "The server couldn’t delete your account. Nothing was deleted. Try again."
        case .removalUnfinished?: "The account is closed, but this iPhone couldn’t finish removing its data. Try again."
        case .storage?: "This iPhone couldn’t read the saved sign-in. Sign in again."
        default: "Something went wrong. Nothing was changed."
        }
    }
}
