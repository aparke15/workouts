import Foundation
import WorkoutDomain
import WorkoutStore

/// Chosen once per account, as on web (ChooseAccount.tsx).
public typealias AccountType = WorkoutDomain.AccountType

/// The account's role in one space, from the authoritative membership list.
public enum AccountRole: String, Sendable, Equatable {
    case personal, trainer, client

    init(_ role: SpaceRole) {
        switch role {
        case .personal: self = .personal
        case .trainer: self = .trainer
        case .client: self = .client
        }
    }
}

public struct AccountSpace: Sendable, Equatable, Identifiable {
    public let id: String
    public let role: AccountRole
    /// The client's name, for a trainer. Empty until the membership list is read.
    public let name: String
    public let trainerEmail: String?
    public let members: Int
    /// This stay in the space, for leaving or deleting it. See CoachingSpace.
    public let membership: UUID?

    public init(id: String, role: AccountRole, name: String = "", trainerEmail: String? = nil, members: Int = 1,
                membership: UUID? = nil) {
        self.id = id
        self.role = role
        self.name = name
        self.trainerEmail = trainerEmail
        self.members = members
        self.membership = membership
    }

    init(_ membership: Membership) {
        self.init(id: membership.id, role: AccountRole(membership.role), name: membership.name,
                  trainerEmail: membership.trainerEmail, members: membership.members, membership: membership.membership)
    }

    /// The same space for the coaching rules. It has no invite code: only
    /// coaching's own list reads one.
    public var coaching: CoachingSpace {
        CoachingSpace(id: id, name: name, role: role == .client ? .client : .trainer, personal: role == .personal,
                      trainerEmail: trainerEmail, members: members, membership: membership)
    }

    /// Web spaceLabel, in the app's sentence case.
    public var title: String {
        switch role {
        case .personal: "My programs"
        case .client: "Training with \(HiddenEmail.shown(trainerEmail) ?? "your trainer")"
        case .trainer: name.isEmpty ? "Client space" : "\(name) (client)"
        }
    }
}

/// The switcher's groups (web SpacesSheet): yours, clients by name, trainers.
public struct AccountSpaceGroups: Sendable, Equatable {
    public let personal: AccountSpace?
    public let clients: [AccountSpace]
    public let trainers: [AccountSpace]

    public init(_ spaces: [AccountSpace]) {
        personal = spaces.first { $0.role == .personal }
        clients = spaces.filter { $0.role == .trainer }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        trainers = spaces.filter { $0.role == .client }
    }
}

/// Names one validated grant: the account, the exact shown space and its
/// generation, and the service epoch that issued it. Any session change
/// (sign-in, refresh after expiry, switch, removal, sign-out) issues a new
/// epoch, so an older token fails closed even when every identifier is equal.
/// It carries no credential and cannot be minted outside WorkoutSync.
public struct ScopeToken: Sendable, Equatable {
    let epoch: UInt64
    public let account: String
    public let shown: ShownSpace

    /// The account namespace with no shown space yet. Training stays closed.
    public var hasSpace: Bool { shown.id != ShownSpace.local.id }
}

/// What a feature view may know about the current session. Credential free.
public struct AccountContext: Sendable, Equatable {
    public let scope: ScopeToken
    /// The role in the shown space, from the membership list that opened
    /// this grant or a later one. Nil when no space is shown.
    public let role: AccountRole?
    public let spaces: [AccountSpace]
    /// Nil until known. The onboarding screen asks when the server has none.
    public let accountType: AccountType?
    public let accountTypeKnown: Bool
    /// The shown space as this iPhone last knew it, until a sync of this
    /// grant reads the list. Only for its name.
    var remembered: AccountSpace?

    public var account: String { scope.account }
    public var space: String? { scope.hasSpace ? scope.shown.id : nil }
    public var generation: Int64 { scope.shown.generation }
    /// The shown space, named by the list or by what this iPhone remembers.
    public var shownSpace: AccountSpace? {
        guard let space else { return nil }
        return spaces.first { $0.id.utf8.elementsEqual(space.utf8) } ?? remembered ?? role.map { AccountSpace(id: space, role: $0) }
    }
    /// Clients log against a trainer's plan and cannot change structure (web useCanEdit).
    public var canEditPrograms: Bool { role != .client }
}

public struct AccountSnapshot: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// No provider in this build. Local training only.
        case unavailable
        /// Provider available, this iPhone holds only anonymous data.
        case signedOut
        /// Account data stays on this iPhone but can't open. See Lock.
        case locked(Lock)
        case ready
        /// Sign-out was committed locally and waits for the server or cleanup.
        case signingOut
        /// The person confirmed deleting the account. Training is closed for
        /// good unless the server refuses.
        case deleting(Deletion)
    }

    public enum Lock: Sendable, Equatable {
        /// Validation in progress.
        case checking
        /// Nothing can open without a connection yet: no space, its first
        /// load unfinished, or a space the server never confirmed here.
        case offline
        /// The server refused this session. Sign in again as the same owner.
        case signInAgain
        /// The session cannot be read from Keychain on this device.
        case storage
        /// This build cannot open the account (no provider) or validation failed.
        case unavailable
        /// The account was deleted from another device. Nothing can open it
        /// again. What is left here goes when the person says so.
        case deleted
    }

    /// Why a confirmed account deletion isn't finished.
    public enum Deletion: Sendable, Equatable {
        /// No answer yet. The next online trigger asks again.
        case waiting
        /// The session ended before the server confirmed. Signing in again
        /// finishes it.
        case signIn
    }

    public enum Activity: Sendable, Equatable {
        case idle, syncing, offline
        case failed(SyncProblem)
    }

    public enum SyncProblem: Sendable, Equatable {
        case unavailable
        /// Restored goals disagree with the server (#109, #111). No workout was pushed.
        /// See `AccountSnapshot.goalReview`.
        case goalReview
        /// Finish or discard the workout in progress, then sync again.
        case activeWorkout
        case scopeChanged
    }

    public let revision: UInt64
    public let phase: Phase
    public let context: AccountContext?
    /// What the last attempt ended with, whether or not the space is locked.
    public let activity: Activity
    /// The first load of the shown space hasn't settled (S3). Its rows stay
    /// hidden and training closed, whatever happened to the last attempt.
    public let spaceLocked: Bool
    public let pending: Int
    public let refused: Int
    /// Refused changes of the shown space. Account records never block a switch.
    public let refusedInSpace: Int
    /// The newest refused changes, for the Account tab. Can hold fewer than `refused`.
    public let refusals: [RefusedChange]
    /// This account's last sync on this iPhone, kept across relaunch.
    public let lastSyncedAt: Int64?
    /// Restored goals that wait for a decision before the first load can
    /// settle. Kept while offline. Its choices go to `resolveGoals`.
    public let goalReview: GoalConflict?
    /// The email, Google or Apple attempt waiting for its next step.
    public let attempt: SignInAttempt?
    /// What a first sign-in finds on this iPhone. `empty` unless signed out.
    public let localTraining: LocalTraining
    public let captchaRequired: Bool
    public let googleAvailable: Bool
    public let appleAvailable: Bool
    /// How the person signs in. Nil without an open grant, or when not known.
    public let identity: SignInIdentity?
    /// This session deleted the account, and this iPhone is clear of it.
    /// True until the next sign-in starts.
    public let accountDeleted: Bool
    /// The latest leave or delete on this iPhone since the app opened, or one
    /// from before that still waits for its answer.
    public let departure: SpaceDeparture?

    public static let initial = AccountSnapshot(
        revision: 0, phase: .unavailable, context: nil, activity: .idle, spaceLocked: false, pending: 0, refused: 0,
        refusedInSpace: 0, refusals: [], lastSyncedAt: nil, goalReview: nil, attempt: nil, localTraining: .empty,
        captchaRequired: false, googleAvailable: false, appleAvailable: false, identity: nil,
        accountDeleted: false, departure: nil)

    /// Signing in with Apple just made this account: no type, no space. With a
    /// hidden address that also happens to someone who already has an account
    /// under their email or Google. Nothing from this iPhone moves in until
    /// they choose to keep it.
    public var newAppleAccount: Bool {
        guard phase == .ready, identity?.appleOnly == true, let context else { return false }
        return context.accountTypeKnown && context.accountType == nil && context.spaces.isEmpty
    }

    /// The owner may never get back in: a refused session, unreadable
    /// credentials, a sign-out or deletion that can't finish, or an account
    /// deleted elsewhere. Offer to remove the account's data. A failed
    /// connection alone is not a reason.
    public var canRemoveAccountData: Bool {
        switch phase {
        case .locked(.signInAgain), .locked(.storage), .locked(.deleted), .signingOut, .deleting: true
        default: false
        }
    }

    /// Training may open only on a ready grant with a shown space.
    public var trainingScope: ScopeToken? {
        guard phase == .ready, let scope = context?.scope, scope.hasSpace, !spaceLocked else { return nil }
        return scope
    }

    /// Progress shows the signed-in person's own journal while training.
    /// A trainer viewing someone else's space can only use the separate,
    /// read-only sharing API. Unknown membership must not reveal a journal.
    public var ownerJournalScope: ScopeToken? {
        guard context?.role == .personal || context?.role == .client else { return nil }
        return trainingScope
    }
}

/// A confirmed leave or delete, for the screens that show how it went.
public struct SpaceDeparture: Sendable, Equatable {
    public enum Answer: Sendable, Equatable {
        /// Sent, but no answer arrived. The space stays closed until one does.
        case waiting
        case accepted
        /// The server did nothing. The space is still here.
        case refused
    }
    /// The operation, so one answer is announced once.
    public let id: UUID
    public let action: CoachingDeparture
    public let answer: Answer
}

/// What "Remove account data" would lose for good, for its confirmation.
public struct AccountLosses: Sendable, Equatable {
    /// Edits the server never took: unsent or refused.
    public let changes: Int
    public let activeWorkout: Bool

    public init(changes: Int, activeWorkout: Bool) {
        self.changes = changes
        self.activeWorkout = activeWorkout
    }
}

/// What deleting the account means for this person, read online just before
/// they are asked to confirm.
public struct AccountDeletionReview: Sendable, Equatable {
    public let account: String
    /// Client spaces they created. Those go for their clients too.
    public let clients: [AccountSpace]
    /// Only on this iPhone: never sent, or refused.
    public let losses: AccountLosses
}

public struct SignInAttempt: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case email, google, apple }
    public let id: UUID
    public let kind: Kind
}

/// A Google attempt for the app to present. The URL holds only the PKCE
/// challenge and the callback, never the verifier.
public struct GoogleRequest: Sendable, Equatable {
    public let attempt: UUID
    public let url: URL
    public let callbackScheme: String
}

/// Opaque feature work for #122. See ios/docs/auth-sync.md.
public struct ScopedRequest: Sendable, Equatable {
    public let operation: String
    public let body: Data

    public init(operation: String, body: Data = Data("{}".utf8)) {
        self.operation = operation
        self.body = body
    }
}

/// Session-level requests a feature may make. Leaving and deleting a space
/// go through AccountService.depart, deleting the account through
/// AccountService.deleteAccount.
public enum SessionTransition: Sendable, Equatable {
    case refresh
    case switchSpace(String)
}

/// User-facing failures. Provider text, codes, callback URLs and credentials
/// never reach this type.
public enum AccountError: Error, Equatable, Sendable {
    case notConfigured, invalidEmail, invalidCode, invalidPassword, captchaRequired, staleAttempt, cancelled
    case busy, offline, signInAgain, expired, unavailable, storage, refused
    case locked, pendingSignOut, scopeChanged, otherAccount
    case unsentChanges, activeWorkout, pendingDecision, denied, loading
    /// Not the stay in this space that the person reviewed. Nothing was sent.
    case departureChanged
    /// The account is closed for good here, but cleanup has to run again.
    case removalUnfinished
    /// Apple's sheet can't open: nobody is signed in to an Apple Account on this iPhone.
    case appleAccountMissing
    /// The server refused to delete the account. Nothing was deleted.
    case deletionRefused
    /// The owner blocked the account, so nobody can sign in to it.
    case blocked

    /// Here rather than in the app, so the package tests cover it.
    public static let blockedMessage = "This account is blocked. Write to support@integratedsoftware.dev if you think that’s a mistake."

    /// Package errors become AccountError. Anything else passes through.
    static func from(_ error: Error, signingIn: Bool = false) -> Error {
        if error is CancellationError { return error }
        if let error = error as? AccountError { return error }
        if let error = error as? SessionError {
            return switch error {
            case .invalidEmail: AccountError.invalidEmail
            case .invalidCode: AccountError.invalidCode
            case .invalidPassword: AccountError.invalidPassword
            case .captchaRequired: AccountError.captchaRequired
            case .staleAttempt: AccountError.staleAttempt
            case .busy: AccountError.busy
            case .offline: AccountError.offline
            case .unauthorized: AccountError.signInAgain
            case .expired: AccountError.expired
            case .unavailable: AccountError.unavailable
            case .storage: AccountError.storage
            case .locked: AccountError.locked
            case .pendingSignOut: AccountError.pendingSignOut
            case .scopeChanged: AccountError.scopeChanged
            case .refused: AccountError.refused
            case .denied: AccountError.denied
            case .blocked: AccountError.blocked
            case .deleted: AccountError.scopeChanged
            }
        }
        if let error = error as? LifecycleError {
            return switch error {
            case .pendingDecision: AccountError.pendingDecision
            case .unsentChanges: AccountError.unsentChanges
            case .activeWorkout: AccountError.activeWorkout
            case .denied: AccountError.denied
            case .changed: AccountError.departureChanged
            case .incompatibleRestore: AccountError.unavailable
            }
        }
        if let error = error as? ReplicationError {
            return switch error {
            case .busy: AccountError.busy
            case .invalidated: signingIn ? AccountError.otherAccount : AccountError.scopeChanged
            case .loading: AccountError.loading
            case .activeWorkoutConflict: AccountError.activeWorkout
            case .invalidScope, .staleCursor, .invalidResponse: AccountError.unavailable
            }
        }
        if let error = error as? StoreError, error == .wrongSpace { return AccountError.scopeChanged }
        // Feature errors thrown by a command body (schedule, input, goal
        // review, corrections) keep their type for the caller's own handling.
        return error
    }
}

/// Parse the provider's redirect without logging it. PKCE only: a code in
/// the query, or an error. Fragment tokens (implicit flow) are rejected.
public enum GoogleCallback: Sendable, Equatable {
    case code(String)
    case cancelled
    case blocked
    case failed

    public static func parse(_ url: URL, scheme: String) -> GoogleCallback? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == scheme.lowercased(), parts.host == "auth-callback",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.percentEncodedPath.isEmpty
        else { return nil }
        let items = parts.queryItems ?? []
        let errors = items.filter { $0.name == "error" }
        // Auth repeats an error in the fragment. It calls a block and refusals of its own
        // access_denied too, with an error_code. A cancel has none.
        if let error = errors.first {
            guard errors.count == 1, error.value == "access_denied" else { return .failed }
            let codes = items.filter { $0.name == "error_code" }
            if codes.isEmpty { return .cancelled }
            return codes.contains { $0.value == "user_banned" } ? .blocked : .failed
        }
        if let fragment = parts.fragment, !fragment.isEmpty { return .failed }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, (8...512).contains(code.utf8.count),
              code.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                      || byte == 45 || byte == 46 || byte == 95
              })
        else { return .failed }
        return .code(code)
    }
}
