import Foundation
import WorkoutDomain
import WorkoutStore

/// Identity of a single validated grant. Compared by reference: a later
/// grant for the same account, space and generation is a different grant.
public final class CoachingGrantToken: Sendable {
    public init() {}
}

/// What the session lifecycle (#120) vouches for, with no credentials.
/// The coordinator checks `isValid` and token identity after every await.
public struct CoachingGrant: Sendable {
    public let account: String
    public let accountType: AccountType?
    /// False when the type couldn't be read, for example offline.
    public let accountTypeKnown: Bool
    /// The store's shown space with this account's role in it. Nil while
    /// the account has no space yet.
    public let space: CoachingSpace?
    /// The store's shown space ID, kept when the account is no longer a
    /// member of it (removed or deleted). Nil for the local namespace.
    public let shown: String?
    /// The store's shown generation. A command from an earlier visit is refused.
    public let generation: Int64
    /// Every space the account belongs to, from the last verified membership list.
    public let memberships: [CoachingSpace]
    /// False when `memberships` holds only the shown space and its role,
    /// because this grant has not read the list yet.
    public let listed: Bool
    public let token: CoachingGrantToken
    private let valid: @Sendable () -> Bool

    public init(account: String, accountType: AccountType?, accountTypeKnown: Bool = true,
                space: CoachingSpace?, shown: String? = nil, generation: Int64, memberships: [CoachingSpace], listed: Bool = true,
                token: CoachingGrantToken = CoachingGrantToken(), valid: @escaping @Sendable () -> Bool) {
        self.account = account
        self.accountType = accountType
        self.accountTypeKnown = accountTypeKnown
        self.space = space
        self.shown = shown ?? space?.id
        self.generation = generation
        self.memberships = memberships
        self.listed = listed
        self.token = token
        self.valid = valid
    }

    public var isValid: Bool { !account.isEmpty && valid() }
    public func same(_ other: CoachingGrant) -> Bool { token === other.token }
}

public enum CoachingDeparture: String, Sendable, Equatable {
    /// Client: leaves the trainer shown on this phone.
    case leave
    /// Trainer: deletes the client space shown on this phone, for both people.
    case deleteSpace

    var departure: Departure { self == .leave ? .leave : .deleteSpace }

    init?(_ departure: Departure) {
        switch departure {
        case .leave: self = .leave
        case .deleteSpace: self = .deleteSpace
        case .deleteAccount: return nil
        }
    }
}

/// Whether the shown space can be left or deleted from this phone.
public enum DepartureOffer: Sendable, Equatable {
    case available
    /// The list of spaces hasn't been read, so it isn't known.
    case needsConnection
    /// The server can't say safely what became of a lost request.
    case web
}

/// The narrow contract #120 supplies. Every method acts for exactly one
/// grant and must refuse once it is invalid. No method takes or returns a
/// token, code, email address or record payload for logging.
public protocol CoachingAuthority: Sendable {
    /// The current validated grant, or CoachingError.locked when signed out,
    /// locked, offline before validation or awaiting a lifecycle decision.
    func grant() async throws -> CoachingGrant
    /// A transport pinned to this grant's identity.
    func transport(for grant: CoachingGrant) async throws -> any CoachingTransport
    /// A store command bound to the grant (SessionCoordinator.command).
    func command<T: Sendable>(_ grant: CoachingGrant,
                              _ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T
    /// Show another member space through the one lifecycle (SyncLifecycle.switchTo).
    func show(_ space: String, from grant: CoachingGrant) async throws
    /// A confirmed departure from the shown space (SyncLifecycle.depart).
    /// `membership` is the reviewed stay. Returns only once the server has
    /// accepted it: a refusal throws departureRefused, and a reply that never
    /// came throws departureUnconfirmed and is asked for again later.
    func depart(_ action: CoachingDeparture, membership: UUID, from grant: CoachingGrant) async throws
    /// Ask the one sync coordinator to run (pending replies and check-ins go up).
    func sync(_ grant: CoachingGrant) async throws
}

/// A record read from another space or shared by a client. Unchecked until validated.
public struct CoachingRow: Sendable, Equatable {
    public let kind: RecordKind
    public let data: RecordValue
    public init(kind: RecordKind, data: RecordValue) {
        self.kind = kind
        self.data = data
    }
}

/// A client who shares check-ins, with one of theirs (nil when they share but have none).
public struct SharedCheckIn: Sendable, Equatable {
    public let space: String
    public let row: RecordValue?
    public init(space: String, row: RecordValue?) {
        self.space = space
        self.row = row
    }
}

public struct CoachingShares: Sendable, Equatable {
    /// Client spaces this account shares its body weight with.
    public let body: Set<String>
    /// Client spaces this account shares its weekly check-ins with.
    public let checkIns: Set<String>
    public init(body: Set<String>, checkIns: Set<String>) {
        self.body = body
        self.checkIns = checkIns
    }
}

public enum PushVerdict: Sendable, Equatable {
    case accepted
    case refused(RecordKind)
}

/// The server calls coaching needs, bound to one authenticated identity
/// (src/sync/spaceServer.ts, trainerView.ts TrainerServer and the share RPCs).
/// An adapter maps provider failures to CoachingError and never forwards
/// provider text. Leaving and deleting the shown space go through
/// CoachingAuthority.depart, not here.
public protocol CoachingTransport: Sendable {
    func mySpaces() async throws -> [CoachingSpace]
    func shares() async throws -> CoachingShares
    func setAccountType(_ type: AccountType) async throws -> AccountType?
    func createClientSpace(name: String) async throws -> CoachingSpace
    func joinSpace(code: String) async throws -> CoachingSpace
    func newInviteCode(space: String) async throws -> CoachingSpace
    func removeClient(space: String) async throws -> CoachingSpace
    func spaceRecords(space: String, kinds: [RecordKind], since: Int64?) async throws -> [CoachingRow]
    func sharedBodyEntries(space: String) async throws -> [CoachingRow]
    func sharedCheckIns(since weekStart: String) async throws -> [SharedCheckIn]
    func push(space: String, rows: [AssignmentRow]) async throws -> [PushVerdict]
    func setBodyShare(space: String, on: Bool) async throws
    func setCheckInShare(space: String, on: Bool) async throws
}

/// Coaching failures as people read them. Nothing here carries a server
/// message, a record or an identifier other than a kind.
public enum CoachingError: Error, Equatable, Sendable {
    /// Signed out, locked or not yet validated.
    case locked
    /// The grant, space or generation changed while waiting. The result was dropped.
    case stale
    case offline
    /// The server refused: not a member, removed, or not this role.
    case denied
    /// This role cannot do that here.
    case notAllowed
    case notFound
    case invalidName, longName
    case invalidCode, expiredCode, usedCode, tooManyCodes
    case tooManyClients
    case refused(RecordKind)
    case unsentChanges(Int)
    case needsConfirmation
    /// Finish or discard the workout in progress first.
    case activeWorkout
    /// Another sync or switch is running.
    case busy
    /// The server has no safe way to leave or delete from here yet.
    case departuresUnavailable
    /// The space is not as it was reviewed. Nothing was left or deleted.
    case departureRefused
    /// Sent, but the reply was lost.
    case departureUnconfirmed
    case unavailable

    public var message: String {
        switch self {
        case .locked: "sign in again to use coaching."
        case .stale: "that changed while it was loading. try again."
        case .offline: "you're offline. this needs a connection."
        case .denied: "you no longer have access to that space."
        case .notAllowed: "you can't do that in this space."
        case .notFound: "that's no longer there."
        case .invalidName: "give it a name."
        case .longName: "that name is too long."
        case .invalidCode: "that invite code doesn't work. check it with your trainer."
        case .expiredCode: "that invite code has expired. ask your trainer for a new one."
        case .usedCode: "that invite code has already been used."
        case .tooManyCodes: "too many wrong codes. try again in an hour."
        case .tooManyClients: "you have 50 clients, the most an account can have."
        case .refused(let kind): "the server refused \(kind.noun)."
        case .unsentChanges(let n): CoachingCopy.unsent(n)
        case .needsConfirmation: "confirm first."
        case .activeWorkout: "finish or discard the workout in progress first."
        case .busy: "still syncing. try again in a moment."
        case .departuresUnavailable: "that isn't available on iPhone yet. use workout guy on the web."
        case .departureRefused: "that space changed since you opened it, so nothing was done. check it and try again."
        case .departureUnconfirmed: "that isn't confirmed yet. it finishes when you're connected."
        case .unavailable: "couldn't reach the server."
        }
    }

    /// Anything else becomes unavailable, so no provider text reaches the screen or a log.
    static func from(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if let coaching = error as? CoachingError { return coaching }
        if let session = error as? SessionError {
            switch session {
            case .offline: return CoachingError.offline
            case .unauthorized, .expired, .locked, .pendingSignOut: return CoachingError.locked
            case .scopeChanged, .staleAttempt: return CoachingError.stale
            case .denied: return CoachingError.denied
            default: return CoachingError.unavailable
            }
        }
        if error is ReplicationError { return CoachingError.stale }
        if let lifecycle = error as? LifecycleError {
            switch lifecycle {
            case .denied: return CoachingError.denied
            case .unsentChanges: return CoachingError.unsentChanges(1)
            case .activeWorkout: return CoachingError.activeWorkout
            case .changed: return CoachingError.departureRefused
            default: return CoachingError.notAllowed
            }
        }
        if let account = error as? AccountError {
            switch account {
            case .offline: return CoachingError.offline
            case .signInAgain, .locked, .pendingSignOut, .notConfigured, .storage: return CoachingError.locked
            case .scopeChanged, .staleAttempt: return CoachingError.stale
            case .denied: return CoachingError.denied
            case .unsentChanges: return CoachingError.unsentChanges(1)
            case .activeWorkout: return CoachingError.activeWorkout
            case .busy, .loading: return CoachingError.busy
            case .departureChanged: return CoachingError.departureRefused
            default: return CoachingError.unavailable
            }
        }
        if let store = error as? CoachingStoreError {
            switch store {
            case .notSignedIn: return CoachingError.locked
            case .notAllowed: return CoachingError.notAllowed
            case .wrongSpace: return CoachingError.stale
            case .notFound: return CoachingError.notFound
            }
        }
        if let store = error as? StoreError { return store == .wrongSpace ? CoachingError.stale : CoachingError.unavailable }
        if let assignment = error as? ProgramAssignmentError {
            return assignment == .invalidName ? CoachingError.invalidName : CoachingError.notFound
        }
        return CoachingError.unavailable
    }
}
