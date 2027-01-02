#if DEBUG
import CryptoKit
import Foundation
import os
import WorkoutDomain
import WorkoutStore

/// Debug builds only. An offline stand-in for the identity provider and the
/// record service, with synthetic identities on example.invalid. It models
/// owner checks, membership, revisions and refusals, not SQL policies or a
/// hosted service. Release builds do not compile this file.
///
/// - a@ and b@ have personal spaces with "Program A" and "Program B".
/// - client@ follows "Coach plan" in a trainer's space.
/// - coach@ is that trainer, and also has a personal space with "Own plan".
/// - librarycoach@ has tagged programs at home and a legacy tag in a client's library.
/// - both@ has all three roles: "Both plan" of their own, "Pat plan" from
///   their trainer pat@, and "Lee plan" for a client who hasn't joined yet.
/// - any other name@ is a new account with no space or account type.
/// - Google signs in as a separate account with "Program G".
/// - Apple signs in as a new account of its own, as with a hidden address.
/// - blocked@ can't sign in.
/// The code is always 000000. coach@ and client@ also have the password
/// "synthetic-password", like the listed accounts on the server. CAPTCHA responses start with "synthetic-captcha-".
public final class SyntheticAccountServer: Sendable {
    public struct Options: Sendable, Equatable {
        public var captchaRequired = false
        public var google = true
        public var apple = false
        /// Refuse account settings pushes, to show refused edits.
        public var refuseSettings = false
        public var sessionLifetime: Int64 = 3_600_000
        /// False models a server without depart_space, as production is until
        /// its schema is updated.
        public var departures = true
        public init() {}
    }

    struct Row: Codable, Sendable {
        var set: String, owner: String, space: String?, kind: String, id: String
        var rev: Int64
        var data: String
    }

    struct Member: Codable, Sendable, Equatable {
        var id: String, role: String
        /// This stay. Optional so files written before it existed still load.
        var stay: UUID?

        init(id: String, role: String) {
            self.id = id
            self.role = role
            stay = UUID()
        }
    }

    /// A departure the server carried out, kept to answer it again.
    struct Departed: Codable, Sendable, Hashable {
        var account: String, action: String, space: String, stay: UUID
    }

    /// What goes wrong with the next leave or delete.
    public enum Disruption: String, Codable, Sendable {
        /// The request never arrives, and the connection is gone.
        case request
        /// The server does it, but its reply is lost.
        case reply
        /// The server does it, then the connection is gone.
        case connection
        /// The other person changes the space first.
        case refusal
    }

    /// What my_spaces says about a space beyond this account's role.
    struct Place: Codable, Sendable, Equatable {
        var name: String, trainer: String, members: Int
        var code: String?
        var expires: Int64?
    }

    struct State: Codable, Sendable {
        var online = true
        var revision: Int64 = 0
        var refresh: [String: String] = [:]
        var access: [String: String] = [:]
        var memberships: [String: [Member]] = [:]
        var accountTypes: [String: String] = [:]
        var rows: [Row] = []
        var seeded: [String] = []
        var challenge: String?
        var spacePullsBeforeDrop: Int?
        /// How many space pulls still fail with a server error.
        var spacePullsToRefuse: Int?
        /// Optional so files written before it existed still load.
        var expireRecords: Bool?
        var places: [String: Place]?
        /// Coaching (SyntheticAccountCoaching): what each client shares, and counters.
        var shares: [String]?
        var serial: Int?
        var wrongCodes: [String: Int]?
        /// The shared exercise library (SyntheticLibrary).
        var library: [SharedExercise]?
        var departed: [String: Departed]?
        /// Deleted spaces.
        var deletedSpaces: [String]?
        var disruption: Disruption?
        var events: [String] = []
        /// Deleted accounts, their unexpired tokens and a planned fault.
        var deleted: [String]?
        var retired: [String: String]?
        var deletionFault: DeletionFault?
        var offlineAfterDeletion: Bool?
    }

    public static let code = "000000"
    public static let password = "synthetic-password"
    private static let passwordAccounts: Set = ["synthetic-coach", "synthetic-client"]
    public static let googleCode = "synthetic-google-code-0001"
    public static let callbackScheme = "workoutguy-synthetic"

    public let options: Options
    let now: @Sendable () -> Int64
    private let file: URL?
    private let state: OSAllocatedUnfairLock<State>
    private let pullFaults = OSAllocatedUnfairLock<[String: PullFault]>(initialState: [:])
    let holds = OSAllocatedUnfairLock<[String: SyntheticHold]>(initialState: [:])

    /// With a file, state survives relaunch inside a disposable test folder.
    public init(options: Options = Options(), file: URL? = nil, now: @escaping @Sendable () -> Int64) {
        self.options = options
        self.file = file
        self.now = now
        var initial = State()
        if let file, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(State.self, from: data) {
            initial = saved
        }
        state = OSAllocatedUnfairLock(initialState: initial)
    }

    func mutate<T>(_ event: String? = nil, _ body: (inout State) throws -> T) rethrows -> T {
        let (result, snapshot) = try state.withLockUnchecked { current -> (T, State) in
            if let event { current.events.append(event) }
            let result = try body(&current)
            return (result, current)
        }
        if let file, let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: file, options: .atomic)
        }
        return result
    }

    // MARK: controls for tests and the debug app

    public var events: [String] { state.withLock { $0.events } }
    public var isOnline: Bool { state.withLock { $0.online } }

    public func setOnline(_ online: Bool) { mutate { $0.online = online } }

    /// Answer this many more space pulls, then go offline at the next one.
    public func dropConnection(afterSpacePulls count: Int) {
        mutate { $0.spacePullsBeforeDrop = max(0, count) }
    }

    /// Answer this many space pulls with a server error while staying online.
    public func refuseSpacePulls(_ count: Int) { mutate { $0.spacePullsToRefuse = count } }

    /// The provider revokes every session. The next request is refused.
    public func revokeSessions() {
        mutate("revoke") { current in
            current.refresh = [:]
            current.access = [:]
        }
    }

    /// Answer every record request as expired, however fresh the session is.
    public func expireRecords(_ on: Bool) { mutate { $0.expireRecords = on } }

    /// A trainer removes this account from a space, as remove_client would.
    public func removeMembership(_ email: String, space: String) {
        let account = Self.account(email: email)
        mutate("remove") {
            $0.memberships[account ?? ""]?.removeAll { $0.id == space }
            $0.places?[space]?.members = 1
        }
    }

    public func disruptNextDeparture(_ how: Disruption) { mutate { $0.disruption = how } }

    /// Apply the next leave or delete, then keep its reply until `release` opens.
    func holdNextDeparture() -> SyntheticHold {
        let hold = SyntheticHold()
        holds.withLock { $0["depart"] = hold }
        return hold
    }

    /// Apply the next space pull, then keep its reply until `release` opens.
    func holdNextPull() -> SyntheticHold {
        let hold = SyntheticHold()
        holds.withLock { $0["pull"] = hold }
        return hold
    }

    /// Read the next page of a backup, then keep its reply until `release` opens.
    func holdNextBackupPage() -> SyntheticHold {
        let hold = SyntheticHold()
        holds.withLock { $0["backup"] = hold }
        return hold
    }

    /// Downloads of one space, until cleared. Not kept across a relaunch.
    public enum PullFault: Sendable {
        /// A server error each time.
        case fails
        /// No answer until the phone gives up. The gate opens at the first one.
        case stalls(SyntheticGate)
    }

    public func setPullFault(_ fault: PullFault?, space: String) { pullFaults.withLock { $0[space] = fault } }

    /// Leave the next session renewal without an answer until `release` opens,
    /// as a stalled network would. Nothing reaches the server before then.
    @discardableResult
    public func holdNextRenewal() -> SyntheticHold {
        let hold = SyntheticHold()
        holds.withLock { $0["resume"] = hold }
        return hold
    }

    /// How many leaves and deletes the server carried out.
    var departedCount: Int { state.withLock { $0.departed?.count ?? 0 } }
    func memberIDs(_ email: String) -> [String] {
        state.withLock { ($0.memberships[Self.account(email: email) ?? ""] ?? []).map(\.id) }
    }

    /// The records the server holds for one space, whoever sent them.
    func rows(in space: String) -> [Row] { state.withLock { $0.rows.filter { $0.set == "space" && $0.space == space } } }

    /// A web peer renames a program with a newer clock.
    public func peerRename(space: String, program: String, name: String, at: Int64) {
        mutate("peer") { current in
            guard let index = current.rows.firstIndex(where: {
                $0.set == "space" && $0.space == space && $0.kind == "programs" && $0.id == program
            }), var value = try? RecordValue(json: Data(current.rows[index].data.utf8)), var fields = value.fields
            else { return }
            fields["name"] = .string(name)
            fields["updatedAt"] = .integer(at)
            value = .object(fields)
            current.revision += 1
            current.rows[index].rev = current.revision
            current.rows[index].data = String(decoding: (try? value.jsonData()) ?? Data(), as: UTF8.self)
        }
    }

    /// Give an account its own space holding the programs of a phone backup,
    /// as if another device had synced them. Runs once per account.
    public func seedPersonalSpace(_ email: String, backup: Data) throws {
        guard let account = Self.account(email: email),
              let records = try RecordValue(json: backup)["spaces"].elements?.first?["records"]
        else { throw SessionError.invalidEmail }
        try mutate { current in
            guard !current.seeded.contains(account) else { return }
            current.seeded.append(account)
            let space = "space-" + account
            current.memberships[account] = [Member(id: space, role: "personal")]
            current.accountTypes[account] = "individual"
            for kind in RecordSet.space.kinds {
                for data in records[kind.rawValue].elements ?? [] {
                    current.revision += 1
                    current.rows.append(Row(set: "space", owner: "", space: space, kind: kind.rawValue,
                                            id: data.id.string ?? "", rev: current.revision,
                                            data: String(decoding: try data.jsonData(), as: UTF8.self)))
                }
            }
        }
    }

    /// The redirect a browser would deliver for the pending Google attempt.
    public func googleCallback(approve: Bool) -> URL {
        URL(string: approve ? "\(Self.callbackScheme)://auth-callback?code=\(Self.googleCode)"
                            : "\(Self.callbackScheme)://auth-callback?error=access_denied")!
    }

    func authorize(_ challenge: String) -> URL? {
        mutate { $0.challenge = challenge }
        return URL(string: "\(Self.callbackScheme)://authorize")
    }

    /// Casey's note for the first week, which coach@ can answer in the workout.
    public func seedClientNote() {
        let note = CoachingFixtures.note(exercise: "program-coach-row", program: "program-coach", week: 1,
                                         "My left shoulder felt tight on the last set", at: 20)
        mutate { current in
            Self.seed("synthetic-coach", &current)
            let id = note.id.string ?? ""
            guard !current.rows.contains(where: { $0.space == "space-coach" && $0.id == id }) else { return }
            current.revision += 1
            current.rows.append(Row(set: "space", owner: "", space: "space-coach", kind: RecordKind.exerciseNotes.rawValue,
                                    id: id, rev: current.revision,
                                    data: String(decoding: (try? note.jsonData()) ?? Data(), as: UTF8.self)))
        }
    }

    // MARK: identities and seed data

    static let appleAccount = "synthetic-apple"
    public static let appleUser = "synthetic-apple-user"
    /// The authorization code Apple's sheet would return with the token.
    public static let appleCode = "synthetic-apple-code"

    /// The ID token Apple would sign for this request.
    public static func appleToken(nonce: String) -> String { "synthetic-apple-token." + nonce }

    static func account(email: String) -> String? {
        let parts = email.lowercased().split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "example.invalid", (1...20).contains(parts[0].count),
              parts[0].utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }) else { return nil }
        return "synthetic-" + parts[0]
    }

    private static func program(_ id: String, _ name: String) -> [(RecordKind, RecordValue)] {
        let day = id + "-day", exercise = id + "-row"
        return [
            (.programs, ["id": .string(id), "name": .string(name), "weeks": 4, "isTemplate": false, "updatedAt": 10]),
            (.days, ["id": .string(day), "programId": .string(id), "name": "A", "type": "strength",
                     "order": 0, "updatedAt": 10]),
            (.exercises, ["id": .string(exercise), "programId": .string(id), "dayId": .string(day), "order": 0,
                          "activeFromWeek": 1, "name": "Row", "metric": "weight_reps", "defaultSets": 2,
                          "repRange": "8-12", "startWeight": 20, "restSeconds": 60, "weekSetCounts": [:],
                          "updatedAt": 10, "progression": ["type": "double_progression", "unit": "kg", "increment": 2]]),
            (.programStates, ["id": .string(id), "programId": .string(id), "status": "active", "updatedAt": 10]),
        ]
    }

    private static func seed(_ account: String, _ state: inout State) {
        guard !state.seeded.contains(account) else { return }
        state.seeded.append(account)
        func space(_ id: String, _ role: String, _ program: (String, String)?, _ place: Place? = nil,
                   extra: [(RecordKind, RecordValue)] = []) {
            if state.deletedSpaces?.contains(id) == true { return }
            // Removed by the trainer before this client ever signed in.
            if role == "client", let known = state.places?[id], known.members < 2 { return }
            state.memberships[account, default: []].append(Member(id: id, role: role))
            if let place { state.places = (state.places ?? [:]).merging([id: place]) { old, _ in old } }
            guard let program, !state.rows.contains(where: { $0.space == id }) else { return }
            for (kind, data) in Self.program(program.0, program.1) + extra {
                state.revision += 1
                state.rows.append(Row(set: "space", owner: "", space: id, kind: kind.rawValue, id: data.id.string ?? "",
                                      rev: state.revision, data: String(decoding: (try? data.jsonData()) ?? Data(), as: UTF8.self)))
            }
        }
        let casey = Place(name: "Casey", trainer: "coach@example.invalid", members: 2)
        let blake = Place(name: "Blake", trainer: "pat@example.invalid", members: 2)
        switch account {
        case "synthetic-a": space("space-a", "personal", ("program-a", "Program A")); state.accountTypes[account] = "individual"
        case "synthetic-b": space("space-b", "personal", ("program-b", "Program B")); state.accountTypes[account] = "individual"
        case "synthetic-client": space("space-coach", "client", ("program-coach", "Coach plan"), casey); state.accountTypes[account] = "individual"
        case "synthetic-coach":
            space("space-own", "personal", ("program-own", "Own plan"))
            space("space-coach", "trainer", ("program-coach", "Coach plan"), casey)
            state.accountTypes[account] = "trainer"
        case "synthetic-librarycoach":
            space("library-home", "personal", ("home", "Home plan"), extra: [
                (.programs, ["id": "block", "name": "Home block", "weeks": 4, "isTemplate": false,
                             "tags": .array(["strength"]), "updatedAt": 10])
            ])
            let member = Place(name: "Robin", trainer: "librarycoach@example.invalid", members: 2)
            space("library-client", "trainer", ("shared", "Robin plan"), member, extra: [
                (.programs, ["id": "old", "name": "Robin block", "weeks": 4, "isTemplate": false,
                             "tags": .array(["legacy"]), "updatedAt": 10]),
                (.workouts, ["id": "session", "programId": "shared", "dayId": "shared-day", "week": 1,
                             "startedAt": 2000, "endedAt": 3000, "activeMs": 1000, "updatedAt": 3000])
            ])
            state.accountTypes[account] = "trainer"
        case "synthetic-pat":
            space("space-pat-own", "personal", ("program-pat-own", "Pat’s own plan"))
            space("space-pat", "trainer", ("program-pat", "Pat plan"), blake)
            state.accountTypes[account] = "trainer"
        case "synthetic-both":
            space("space-both", "personal", ("program-both", "Both plan"))
            space("space-pat", "client", ("program-pat", "Pat plan"), blake)
            space("space-lee", "trainer", ("program-lee", "Lee plan"),
                  Place(name: "Lee", trainer: "both@example.invalid", members: 1, code: "lee0invite00code"))
            state.accountTypes[account] = "trainer"
        case "synthetic-google": space("space-g", "personal", ("program-g", "Program G")); state.accountTypes[account] = "individual"
        default: state.memberships[account] = state.memberships[account] ?? []
        }
    }

    private func issue(_ account: String, _ state: inout State) -> SessionCredentials {
        Self.seed(account, &state)
        let access = "access-" + UUID().uuidString, refresh = "refresh-" + UUID().uuidString
        state.access[access] = account
        state.refresh[refresh] = account
        return SessionCredentials(account: account, access: access, refresh: refresh,
                                  expiresAt: now() + options.sessionLifetime,
                                  identity: account == Self.appleAccount
                                      ? SignInIdentity(appleOnly: true, appleUser: Self.appleUser)
                                      : SignInIdentity(appleOnly: false, appleUser: nil))
    }

    func requireOnline(_ state: State) throws {
        guard state.online else { throw SessionError.offline }
    }
}

extension SyntheticAccountServer: SessionTransport {
    package func sendCode(email: String, captcha: String?) async throws {
        let required = options.captchaRequired
        try mutate("send") { current in
            try requireOnline(current)
            if required, captcha?.hasPrefix("synthetic-captcha-") != true { throw SessionError.captchaRequired }
            guard Self.account(email: email) != nil else { throw SessionError.invalidEmail }
        }
    }

    package func verify(email: String, code: String, captcha: String?) async throws -> SessionCredentials {
        let required = options.captchaRequired
        return try mutate("verify") { current in
            try requireOnline(current)
            if required, captcha?.hasPrefix("synthetic-captcha-") != true { throw SessionError.captchaRequired }
            guard let account = Self.account(email: email) else { throw SessionError.invalidEmail }
            guard code == Self.code else { throw SessionError.invalidCode }
            if account == "synthetic-blocked" { throw SessionError.blocked }
            // The provider gives a deleted address a new, empty account.
            let gone = current.deleted?.filter { $0 == account || $0.hasPrefix(account + "-again") }.count ?? 0
            return issue(gone == 0 ? account : account + "-again\(gone)", &current)
        }
    }

    /// One answer for a wrong password, an unlisted account and no account.
    package func signIn(email: String, password: String, captcha: String?) async throws -> SessionCredentials {
        let required = options.captchaRequired
        return try mutate("password") { current in
            try requireOnline(current)
            if required, captcha?.hasPrefix("synthetic-captcha-") != true { throw SessionError.captchaRequired }
            let account = Self.account(email: email)
            if account == "synthetic-blocked" { throw SessionError.blocked }
            guard let account, Self.passwordAccounts.contains(account), password == Self.password,
                  current.deleted?.contains(account) != true else { throw SessionError.invalidPassword }
            return issue(account, &current)
        }
    }

    package func exchangeGoogle(code: String, verifier: String) async throws -> SessionCredentials {
        let digest = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return try mutate("google") { current in
            try requireOnline(current)
            guard code == Self.googleCode, current.challenge == digest else { throw SessionError.staleAttempt }
            current.challenge = nil
            return issue("synthetic-google", &current)
        }
    }

    package func exchangeApple(token: String, nonce: String) async throws -> SessionCredentials {
        try mutate("apple") { current in
            try requireOnline(current)
            guard token == Self.appleToken(nonce: AppleChallenge.hash(nonce)) else { throw SessionError.unavailable }
            return issue(Self.appleAccount, &current)
        }
    }

    package func revokeApple(code: String, access: String) async throws -> Bool {
        try mutate("revokeApple") { current in
            try requireOnline(current)
            guard current.access[access] == Self.appleAccount else { throw SessionError.unavailable }
            return code == Self.appleCode
        }
    }

    package func resume(_ saved: SessionCredentials) async throws -> SessionCredentials {
        if let hold = holds.withLock({ $0.removeValue(forKey: "resume") }) {
            hold.arrived.open()
            await hold.release.wait()
        }
        return try mutate("resume") { current in
            try requireOnline(current)
            guard current.refresh.removeValue(forKey: saved.refresh) == saved.account else { throw SessionError.unauthorized }
            current.access = current.access.filter { $0.value != saved.account || $0.key != saved.access }
            return issue(saved.account, &current)
        }
    }

    package func signOut(_ saved: SessionCredentials, instance: UUID) async throws {
        try mutate("signOut") { current in
            try requireOnline(current)
            current.refresh = current.refresh.filter { $0.value != saved.account }
            current.access = current.access.filter { $0.value != saved.account }
        }
    }

    func owner(_ access: String, _ binding: SyncBinding, _ state: State) throws -> String {
        // PostgREST accepts a deleted account's token until it expires. It
        // then finds no memberships and no records.
        guard let account = state.access[access] ?? state.retired?[access], binding.space.owner == .account(account) else {
            throw SessionError.unauthorized
        }
        return account
    }

    package func prepare(_ binding: SyncBinding, access: String) async throws -> PreparedTransport {
        _ = try state.withLockUnchecked { try owner(access, binding, $0) }
        return PreparedTransport(binding: binding) { [self] request in
            { try await self.reply(request, binding: binding, access: access) }
        }
    }

    /// As push_records: accepted rows return nothing, a newer stored row or
    /// one merged with it returns as the winner, a refusal has no revision.
    static func store(_ pushed: [RecordValue], _ set: RecordSet, owner: String, space: String?, _ current: inout State,
                      refusing: (String) -> String?) -> [RecordValue] {
        pushed.compactMap { row -> RecordValue? in
            let kind = row["kind"].text ?? "", id = row["id"].text ?? ""
            if let reason = refusing(kind) {
                return ["kind": row["kind"], "id": row["id"], "data": row["data"], "updated_at": row["updated_at"],
                        "rev": 0, "refused": .string(reason)]
            }
            let index = current.rows.firstIndex { $0.set == set.rawValue && $0.owner == owner
                && $0.space == space && $0.kind == kind && $0.id == id }
            func answer(_ data: RecordValue, _ revision: Int64) -> RecordValue {
                ["kind": row["kind"], "id": row["id"], "data": data, "updated_at": data["updatedAt"],
                 "rev": .integer(revision), "refused": .null]
            }
            var data = row["data"]
            if let index, let stored = try? RecordValue(json: Data(current.rows[index].data.utf8)),
               let theirs = stored["updatedAt"].number, let ours = row["updated_at"].number {
                let (newer, older) = theirs > ours ? (stored, data) : (data, stored)
                data = GoalMerge.versions(RecordKind(rawValue: kind), base: newer, other: older)
                if theirs > ours, data == stored { return answer(stored, current.rows[index].rev) }
            }
            current.revision += 1
            let next = Row(set: set.rawValue, owner: owner, space: space, kind: kind, id: id, rev: current.revision,
                           data: String(decoding: (try? data.jsonData()) ?? Data(), as: UTF8.self))
            if let index { current.rows[index] = next } else { current.rows.append(next) }
            return data == row["data"] ? nil : answer(data, next.rev)
        }
    }

    private func countPull(_ current: inout State) throws {
        if let left = current.spacePullsToRefuse, left > 0 {
            current.spacePullsToRefuse = left - 1
            throw SessionError.unavailable
        }
        guard let remaining = current.spacePullsBeforeDrop else { return }
        if remaining == 0 {
            current.spacePullsBeforeDrop = nil
            current.online = false
            throw SessionError.offline
        }
        current.spacePullsBeforeDrop = remaining - 1
    }

    private static func page(_ current: State, _ set: RecordSet, owner: String, space: String?, kinds: [String],
                             after: Int64, limit: Int64) -> [RecordValue] {
        current.rows
            .filter { $0.set == set.rawValue && $0.owner == owner && $0.space == space
                && $0.rev > after && kinds.contains($0.kind) }
            .sorted { $0.rev < $1.rev }
            .prefix(Int(limit))
            .compactMap { row -> RecordValue? in
                guard let data = try? RecordValue(json: Data(row.data.utf8)) else { return nil }
                return ["kind": .string(row.kind), "id": .string(row.id), "data": data,
                        "updated_at": data["updatedAt"], "rev": .integer(row.rev)]
            }
    }

    /// As row-level security: a space the account isn't in reads as empty.
    package func backupPage(_ page: BackupPage, for binding: SyncBinding, access: String) async throws -> Data {
        let rows = try mutate("backup") { current -> [RecordValue] in
            try requireOnline(current)
            let account = try owner(access, binding, current)
            if current.expireRecords == true { throw SessionError.expired }
            if let space = page.space {
                try countPull(&current)
                guard current.memberships[account]?.contains(where: { $0.id == space }) == true else { return [] }
            }
            return Self.page(current, page.space == nil ? .account : .space, owner: page.space == nil ? account : "",
                             space: page.space, kinds: page.kinds.map(\.rawValue), after: page.after,
                             limit: BackupPage.limit)
        }
        if let hold = holds.withLock({ $0.removeValue(forKey: "backup") }) {
            hold.arrived.open()
            await hold.release.wait()
        }
        return try RecordValue.array(rows).jsonData()
    }

    private func reply(_ request: LifecycleRequest, binding: SyncBinding, access: String) async throws -> LifecycleResponse {
        switch request {
        case .membership:
            return try mutate("membership") { current in
                try requireOnline(current)
                let account = try owner(access, binding, current)
                return .membership((current.memberships[account] ?? []).map {
                    let place = current.places?[$0.id]
                    return Membership($0.id, $0.role == "personal" ? .personal : $0.role == "trainer" ? .trainer : .client,
                                      name: place?.name ?? "my programs", trainerEmail: place?.trainer,
                                      members: place?.members ?? 1, membership: self.options.departures ? $0.stay : nil)
                })
            }
        case .records(let set, let data):
            let call = try RecordValue(json: data)
            if set == .space, call["rpc"].text == nil, let fault = pullFaults.withLock({ $0[binding.space.id] }) {
                switch fault {
                case .fails: throw SessionError.unavailable
                case .stalls(let arrived):
                    arrived.open()
                    try await Task.sleep(for: .seconds(3_600))
                }
            }
            let refuse = options.refuseSettings
            let rows = try mutate(call["rpc"].text != nil ? "push" : "pull") { current -> [RecordValue] in
                try requireOnline(current)
                let account = try owner(access, binding, current)
                let space: String? = set == .space ? binding.space.id : nil
                if let space, current.memberships[account]?.contains(where: { $0.id == space }) != true {
                    throw SessionError.unavailable
                }
                if current.expireRecords == true { throw SessionError.expired }
                let ownerKey = set == .account ? account : ""
                if let pushed = call["rows"].elements {
                    // Rows of a deleted account break a foreign key.
                    if current.deleted?.contains(account) == true { throw SessionError.unavailable }
                    // push_records refuses the whole push when a client sends a new program.
                    let client = current.memberships[account]?.contains { $0.id == space && $0.role == "client" } == true
                    if client, pushed.contains(where: { row in
                        row["kind"].text == RecordKind.programs.rawValue && row["id"].text != "one-offs"
                            && !current.rows.contains { $0.space == space && $0.kind == RecordKind.programs.rawValue
                                && $0.id == row["id"].text }
                    }) { throw SessionError.denied }
                    let trainer = current.memberships[account]?.contains { $0.id == space && $0.role == "trainer" } == true
                    return Self.store(pushed, set, owner: ownerKey, space: space, &current) { kind in
                        if refuse && kind == RecordKind.accountSettings.rawValue { return "synthetic refusal" }
                        return trainer && kind == RecordKind.exerciseNotes.rawValue
                            ? "only your client writes their workout notes" : nil
                    }
                }
                guard case .integer(let after) = call["after"], case .integer(let limit) = call["limit"],
                      let kinds = call["kinds"].elements?.compactMap(\.text) else { throw SessionError.unavailable }
                if set == .space { try countPull(&current) }
                return Self.page(current, set, owner: ownerKey, space: space, kinds: kinds, after: after, limit: limit)
            }
            if set == .space, call["rpc"].text == nil, let hold = holds.withLock({ $0.removeValue(forKey: "pull") }) {
                hold.arrived.open()
                await hold.release.wait()
            }
            return .records(try RecordValue.array(rows).jsonData())
        case .depart(let decision) where decision.action == .deleteAccount:
            let fault = try mutate("deleteAccount") { current -> DeletionFault? in
                try requireOnline(current)
                let account = try owner(access, binding, current)
                let fault = current.deletionFault
                current.deletionFault = nil
                if current.offlineAfterDeletion == true { current.online = false }
                current.offlineAfterDeletion = nil
                if fault == .refuse || fault == .loseRequest { return fault }
                Self.delete(account, &current)
                return fault
            }
            switch fault {
            case .refuse: return .decision(decision, accepted: false)
            case .loseRequest, .loseReply: throw SessionError.offline
            case nil: return .decision(decision, accepted: true)
            }
        case .depart(let departure):
            // Decide under the lock, but fail outside `mutate`, which keeps
            // what the server did even when its reply is lost.
            let result = try mutate("depart") { current -> (accepted: Bool, lost: Bool) in
                try requireOnline(current)
                let account = try owner(access, binding, current)
                let disruption = current.disruption
                current.disruption = nil
                switch disruption {
                case .request?:
                    current.online = false
                    return (false, true)
                case .refusal?: return (false, false)
                case .reply?, .connection?, nil: break
                }
                let accepted = try depart(departure, account: account, space: binding.space.id, &current)
                if disruption == .connection { current.online = false }
                return (accepted, disruption != nil)
            }
            if let hold = holds.withLock({ $0.removeValue(forKey: "depart") }) {
                hold.arrived.open()
                await hold.release.wait()
            }
            if result.lost { throw SessionError.offline }
            return .decision(departure, accepted: result.accepted)
        }
    }

    /// As delete_account, except that it doesn't model who wrote a row, so a
    /// client's sets stay in the trainer's space here (schema.test.ts covers
    /// those). A later sign-in with the address is a new account.
    static func delete(_ account: String, _ current: inout State) {
        for member in current.memberships[account] ?? [] {
            if member.role == "client" {
                current.places?[member.id]?.members = 1
                continue
            }
            current.rows.removeAll { $0.space == member.id }
            current.places?[member.id] = nil
            current.deletedSpaces = (current.deletedSpaces ?? []) + [member.id]
            for id in current.memberships.keys { current.memberships[id]?.removeAll { $0.id == member.id } }
        }
        current.rows.removeAll { $0.set == "account" && $0.owner == account }
        current.memberships[account] = nil
        current.accountTypes[account] = nil
        current.refresh = current.refresh.filter { $0.value != account }
        var retired = current.retired ?? [:]
        for (token, owner) in current.access where owner == account { retired[token] = owner }
        current.retired = retired
        current.access = current.access.filter { $0.value != account }
        current.deleted = (current.deleted ?? []) + [account]
        current.departed = current.departed?.filter { $0.value.account != account }
    }

    /// Another device deletes the account.
    public func deleteAccount(_ email: String) {
        mutate("deleted") { current in
            if let account = Self.account(email: email) { Self.delete(account, &current) }
        }
    }

    /// What goes wrong with the next deletion.
    public enum DeletionFault: String, Codable, Sendable { case refuse, loseRequest, loseReply }
    public func failNextDeletion(_ fault: DeletionFault) { mutate { $0.deletionFault = fault } }

    /// The connection drops as the next deletion is sent.
    public func goOfflineAfterDeletion() { mutate { $0.offlineAfterDeletion = true } }

    package func accountDeleted(_ account: String) async throws -> Bool {
        try mutate { current in
            try requireOnline(current)
            return current.deleted?.contains(account) == true
        }
    }

    package func account(_ request: AccountRequest, for binding: SyncBinding, access: String) async throws -> AccountReply {
        try mutate("account") { current in
            try requireOnline(current)
            let account = try owner(access, binding, current)
            if request != .accountType, current.deleted?.contains(account) == true { throw SessionError.unavailable }
            switch request {
            case .accountType:
                return .accountType(current.accountTypes[account].flatMap(AccountType.init(rawValue:)))
            case .chooseAccountType(let type):
                if current.accountTypes[account] == nil { current.accountTypes[account] = type.rawValue }
                return .accountType(current.accountTypes[account].flatMap(AccountType.init(rawValue:)))
            case .createPersonalSpace:
                if let personal = current.memberships[account]?.first(where: { $0.role == "personal" }) {
                    return .space(Membership(personal.id, .personal, membership: options.departures ? personal.stay : nil))
                }
                let id = "space-" + account + "-mine"
                let made = Member(id: id, role: "personal")
                current.memberships[account, default: []].append(made)
                return .space(Membership(id, .personal, membership: options.departures ? made.stay : nil))
            }
        }
    }
}

/// Synthetic credentials only, in the disposable debug folder.
struct SyntheticFileVault: SessionVault {
    let url: URL
    func load() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }
    func save(_ bytes: Data) throws { try bytes.write(to: url, options: .atomic) }
    func remove() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

struct SyntheticMemoryVault: SessionVault {
    let data = OSAllocatedUnfairLock<Data?>(initialState: nil)
    func load() throws -> Data? { data.withLock { $0 } }
    func save(_ bytes: Data) throws { data.withLock { $0 = bytes } }
    func remove() throws { data.withLock { $0 = nil } }
}

extension AccountEnvironment {
    /// Debug builds only. Pass a folder to keep the synthetic session across relaunch.
    public static func synthetic(_ server: SyntheticAccountServer, folder: URL?) -> AccountEnvironment {
        let vault: any SessionVault = folder.map { SyntheticFileVault(url: $0.appending(path: "synthetic-session")) }
            ?? SyntheticMemoryVault()
        var google: (callbackScheme: String, authorize: @Sendable (String) -> URL?)?
        if server.options.google {
            let authorize: @Sendable (String) -> URL? = { server.authorize($0) }
            google = (SyntheticAccountServer.callbackScheme, authorize)
        }
        return AccountEnvironment(remote: server, vault: vault, captchaRequired: server.options.captchaRequired,
                                  google: google, apple: server.options.apple, now: server.now)
    }
}
#endif
