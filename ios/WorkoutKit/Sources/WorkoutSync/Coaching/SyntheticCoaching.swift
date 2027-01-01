#if DEBUG
import Foundation
import os
import WorkoutDomain
import WorkoutStore

/// Deterministic IDs for synthetic runs.
public final class SyntheticIDs: IDSource {
    private let next = OSAllocatedUnfairLock(initialState: 0)
    private let prefix: String
    public init(prefix: String) { self.prefix = prefix }
    public func nextID() -> String {
        let n = next.withLock { value -> Int in
            value += 1
            return value
        }
        return "\(prefix)-\(n)"
    }
}

/// Ends with revoke. A grant made from a revoked validity never becomes valid again.
public final class SyntheticValidity: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: true)
    public init() {}
    public var valid: Bool { state.withLock { $0 } }
    public func revoke() { state.withLock { $0 = false } }
}

/// A DEBUG and test stand-in for the #120 session: one synthetic identity
/// over a real WorkoutStore. Switching, leaving, deleting and syncing go
/// through the real SyncLifecycle, so removals reach SQLite as they will
/// in production. Never compiled into Release.
public actor SyntheticCoachingAuthority: CoachingAuthority {
    public nonisolated let server: SyntheticCoachingServer
    public nonisolated let account: String
    public nonisolated let store: WorkoutStore
    private let now: @Sendable () -> Int64
    private var binding: SyncBinding?
    private var validity = SyntheticValidity()
    private var token = CoachingGrantToken()
    private var memberships = [CoachingSpace]()
    public private(set) var syncCount = 0

    public init(server: SyntheticCoachingServer, account: String, store: WorkoutStore,
                now: @escaping @Sendable () -> Int64) {
        self.server = server
        self.account = account
        self.store = store
        self.now = now
    }

    /// Bind to the store's shown space and pull it, as a fresh sign-in would.
    /// The second run sends goals the first one regenerated, so the store
    /// starts with nothing unsent.
    public func open() async throws {
        try await rebind()
        try await runSync()
        try await runSync()
        // The last verified list, for grants made while offline.
        memberships = try server.memberships(of: account)
    }

    private func rebind() async throws {
        validity.revoke()
        validity = SyntheticValidity()
        token = CoachingGrantToken()
        let shown = try await store.shownSpace()
        binding = try await store.bindSync(account: account, in: shown)
    }

    /// The session ends (sign-out, expiry or an auth-change notification).
    public func endSession() async {
        validity.revoke()
        if let binding { await store.revokeSync(binding) }
        binding = nil
    }

    public func grant() async throws -> CoachingGrant {
        guard binding != nil, validity.valid else { throw CoachingError.locked }
        let shown = try await store.shownSpace()
        if let fresh = try? server.memberships(of: account) { memberships = fresh }
        let space = memberships.first { $0.id.utf8.elementsEqual(shown.id.utf8) }
        let validity = self.validity
        return CoachingGrant(account: account, accountType: server.accountType(of: account), space: space,
                             shown: shown.id == ShownSpace.local.id ? nil : shown.id, generation: shown.generation, memberships: memberships, token: token,
                             valid: { validity.valid })
    }

    private func require(_ grant: CoachingGrant) throws -> SyncBinding {
        guard grant.token === token, grant.isValid, let binding else { throw CoachingError.stale }
        return binding
    }

    public func transport(for grant: CoachingGrant) async throws -> any CoachingTransport {
        _ = try require(grant)
        return server.transport(for: account, valid: { grant.isValid })
    }

    public func command<T: Sendable>(_ grant: CoachingGrant,
                                     _ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T {
        let binding = try require(grant)
        return try await store.sessionCommand(binding, body)
    }

    private func lifecycle(_ binding: SyncBinding) -> SyncLifecycle {
        let validity = self.validity
        return SyncLifecycle(store: store, binding: binding,
                             transport: SyntheticLifecycleTransport(server: server, binding: binding,
                                                                    valid: { validity.valid }))
    }

    public func show(_ space: String, from grant: CoachingGrant) async throws {
        let binding = try require(grant)
        _ = try await lifecycle(binding).switchTo(space)
        try await rebind()
        try await runSync()
        try await runSync()
    }

    public func depart(_ action: CoachingDeparture, membership: UUID, from grant: CoachingGrant) async throws {
        let binding = try require(grant)
        if action == .leave { try? await runSync() }
        _ = try await lifecycle(binding).depart(action.departure, membership: membership)
        try await rebind()
    }

    public func sync(_ grant: CoachingGrant) async throws {
        _ = try require(grant)
        try await runSync()
    }

    private func runSync() async throws {
        guard let binding else { throw CoachingError.locked }
        guard binding.space.id != ShownSpace.local.id else { return }
        let at = now()
        try await lifecycle(binding).sync(stamp: { TrainingWrite(at: at, ids: SyntheticIDs(prefix: "sync")) })
        syncCount += 1
    }
}

/// Synthetic coaching records. Every name, address and value is made up.
public enum CoachingFixtures {
    /// Wednesday 2026-12-16 15:00 UTC (10:00 in New York).
    public static let now: Int64 = 1_797_433_200_000
    public static let zone = "America/New_York"
    static let day = CoachingCalendar.dayMs

    public static func program(_ id: RecordKey, _ name: String, weeks: Int, at: Int64) -> RecordValue {
        ["id": .stringUnits(id), "name": .string(name), "weeks": .integer(Int64(weeks)), "isTemplate": false,
         "type": "strength", "createdAt": .integer(at), "updatedAt": .integer(at)]
    }

    public static func state(_ program: RecordKey, _ status: String, at: Int64) -> RecordValue {
        ["id": .stringUnits(program), "programId": .stringUnits(program), "status": .string(status),
         "createdAt": .integer(at), "updatedAt": .integer(at)]
    }

    public static func day(_ id: RecordKey, program: RecordKey, _ name: String, order: Int, at: Int64) -> RecordValue {
        ["id": .stringUnits(id), "programId": .stringUnits(program), "name": .string(name),
         "order": .integer(Int64(order)), "type": "strength", "createdAt": .integer(at), "updatedAt": .integer(at)]
    }

    public static func exercise(_ id: RecordKey, program: RecordKey, day: RecordKey, _ name: String, order: Int = 0,
                                startWeight: Double? = nil, at: Int64) -> RecordValue {
        var fields: RecordValue.Fields = [
            "id": .stringUnits(id), "programId": .stringUnits(program), "dayId": .stringUnits(day),
            "name": .string(name), "metric": "weight_reps", "order": .integer(Int64(order)), "repRange": "8-12",
            "defaultSets": 2, "restSeconds": 90, "weekSetCounts": [:], "activeFromWeek": 1,
            "progression": ["type": "none", "increment": 0, "unit": "kg"],
            "createdAt": .integer(at), "updatedAt": .integer(at),
        ]
        if let startWeight { fields["startWeight"] = .numeric(startWeight) }
        return .object(fields)
    }

    public static func workout(_ id: RecordKey, program: RecordKey, day: RecordKey, week: Int, ended: Int64) -> RecordValue {
        ["id": .stringUnits(id), "programId": .stringUnits(program), "dayId": .stringUnits(day),
         "week": .integer(Int64(week)), "startedAt": .integer(ended - 3_600_000), "endedAt": .integer(ended),
         "activeMs": 3_000_000, "createdAt": .integer(ended), "updatedAt": .integer(ended)]
    }

    public static func note(exercise: RecordKey, program: RecordKey, week: Int, _ text: String, at: Int64) -> RecordValue {
        ["id": .stringUnits(SlotID.exerciseNote(exercise, week: week)), "programId": .stringUnits(program),
         "exerciseId": .stringUnits(exercise), "week": .integer(Int64(week)), "text": .string(text),
         "createdAt": .integer(at), "updatedAt": .integer(at)]
    }

    public static func checkIn(_ weekStart: String, sleep: Int, soreness: Int, energy: Int, text: String,
                               at: Int64) -> RecordValue {
        ["id": .string(SlotID.checkIn(weekStart)), "weekStart": .string(weekStart), "sleep": .integer(Int64(sleep)),
         "soreness": .integer(Int64(soreness)), "energy": .integer(Int64(energy)), "text": .string(text),
         "createdAt": .integer(at), "updatedAt": .integer(at)]
    }

    public static func body(_ date: String, weight: Double, at: Int64) -> RecordValue {
        ["id": .string("body-\(date)"), "date": .string(date), "unit": "kg", "weight": .numeric(weight),
         "createdAt": .integer(at), "updatedAt": .integer(at)]
    }

    /// Avery trains Sam (joined, shares check-ins and body weight), Riley
    /// (joined, behind and ending, shares nothing) and Jordan (invited).
    /// Casey is Avery's client and also trains Morgan (invited).
    public static func server() -> SyntheticCoachingServer {
        let server = SyntheticCoachingServer(now: { now })
        server.addAccount("trainer-avery", email: "avery@trainer.test", type: .trainer)
        server.addAccount("client-sam", email: "sam@client.test", type: .individual)
        server.addAccount("client-riley", email: "riley@client.test", type: .individual)
        server.addAccount("dual-casey", email: "casey@dual.test", type: .trainer)
        server.addAccount("client-jordan", email: "jordan@client.test", type: .individual)

        let early: Int64 = 1_792_508_400_000 // 2026-10-20
        server.addSpace("avery-home", name: "Avery", trainer: "trainer-avery", personal: true)
        server.seed("avery-home", .programs, program("p-avery", "Strength block", weeks: 6, at: early))
        server.seed("avery-home", .days, day("d-avery", program: "p-avery", "Full body", order: 0, at: early))
        server.seed("avery-home", .exercises, exercise("e-avery-bench", program: "p-avery", day: "d-avery",
                                                       "Bench press", startWeight: 60, at: early))
        server.seed("avery-home", .exercises, exercise("e-avery-row", program: "p-avery", day: "d-avery",
                                                       "Cable row", order: 1, startWeight: 45, at: early))

        let stateAt: Int64 = 1_794_754_800_000 // 2026-11-15
        server.addSpace("space-sam", name: "Sam", trainer: "trainer-avery", client: "client-sam")
        server.seed("space-sam", .programs, program("p-sam", "Sam strength", weeks: 8, at: stateAt))
        server.seed("space-sam", .programStates, state("p-sam", "active", at: stateAt))
        server.seed("space-sam", .days, day("d-sam-upper", program: "p-sam", "Upper", order: 0, at: stateAt))
        server.seed("space-sam", .days, day("d-sam-lower", program: "p-sam", "Lower", order: 1, at: stateAt))
        server.seed("space-sam", .exercises, exercise("e-sam-press", program: "p-sam", day: "d-sam-upper",
                                                      "Overhead press", startWeight: 40, at: stateAt))
        server.seed("space-sam", .exercises, exercise("e-sam-squat", program: "p-sam", day: "d-sam-lower",
                                                      "Back squat", startWeight: 80, at: stateAt))
        server.seed("space-sam", .workouts, workout("w-sam-1", program: "p-sam", day: "d-sam-upper", week: 4,
                                                    ended: 1_796_770_800_000)) // Tue 2026-12-08 evening
        server.seed("space-sam", .workouts, workout("w-sam-2", program: "p-sam", day: "d-sam-lower", week: 4,
                                                    ended: 1_796_943_600_000)) // Thu 2026-12-10 evening
        server.seed("space-sam", .workouts, workout("w-sam-3", program: "p-sam", day: "d-sam-upper", week: 5,
                                                    ended: 1_797_289_200_000)) // Mon 2026-12-14 evening
        server.seed("space-sam", .exerciseNotes, note(exercise: "e-sam-press", program: "p-sam", week: 5,
                                                      "Left shoulder felt tight on the last set", at: 1_797_289_200_000))
        server.seedAccount("client-sam", .checkIns, checkIn("2026-12-13", sleep: 4, soreness: 2, energy: 3,
                                                            text: "Felt strong", at: 1_797_174_000_000))
        server.seedAccount("client-sam", .bodyEntries, body("2026-12-03", weight: 82, at: 1_796_299_200_000))
        server.seedAccount("client-sam", .bodyEntries, body("2026-12-10", weight: 81.5, at: 1_796_904_000_000))
        server.setShares("client-sam", space: "space-sam", body: true, checkIns: true)

        server.addSpace("space-riley", name: "Riley", trainer: "trainer-avery", client: "client-riley")
        server.seed("space-riley", .programs, program("p-riley", "Riley base", weeks: 4, at: early))
        server.seed("space-riley", .programStates, state("p-riley", "active", at: early))
        for (i, name) in ["Push", "Pull", "Legs"].enumerated() {
            let d = RecordKey("d-riley-\(i)")
            server.seed("space-riley", .days, day(d, program: "p-riley", name, order: i, at: early))
            server.seed("space-riley", .exercises, exercise(RecordKey("e-riley-\(i)"), program: "p-riley", day: d,
                                                            "\(name) lift", at: early))
        }
        server.seed("space-riley", .workouts, workout("w-riley-3", program: "p-riley", day: "d-riley-0", week: 3,
                                                      ended: 1_795_215_600_000)) // 2026-11-20
        server.seed("space-riley", .workouts, workout("w-riley-4", program: "p-riley", day: "d-riley-1", week: 4,
                                                      ended: 1_795_906_800_000)) // 2026-11-28
        server.seedAccount("client-riley", .checkIns, checkIn("2026-12-13", sleep: 2, soreness: 4, energy: 2,
                                                              text: "Private: not shared", at: 1_797_174_000_000))
        server.seedAccount("client-riley", .bodyEntries, body("2026-12-10", weight: 70, at: 1_796_904_000_000))

        server.addSpace("space-jordan", name: "Jordan", trainer: "trainer-avery", code: "jordan00invite01",
                        expiresAt: now + 5 * day)

        server.addSpace("casey-home", name: "Casey", trainer: "dual-casey", personal: true)
        server.addSpace("space-casey", name: "Casey", trainer: "trainer-avery", client: "dual-casey")
        server.seed("space-casey", .programs, program("p-casey", "Casey conditioning", weeks: 6, at: stateAt))
        server.seed("space-casey", .programStates, state("p-casey", "active", at: stateAt))
        server.addSpace("space-morgan", name: "Morgan", trainer: "dual-casey", code: "morgan00invite02",
                        expiresAt: now + 7 * day)
        return server
    }
}

/// Scenarios for the DEBUG host and UI tests (-coachingScenario <name>).
public enum CoachingScenario: String, CaseIterable, Sendable {
    /// Avery on their own programs: overview, assign, invite.
    case trainer
    /// Avery showing Sam's space: replies and delete.
    case trainerInClient
    /// Sam in Avery's space: check-in, sharing and leaving.
    case client
    /// Casey: Avery's client and Morgan's trainer.
    case dualRole
    /// Avery while offline: overview cards without summaries, actions refused.
    case offline

    var account: String {
        switch self {
        case .trainer, .trainerInClient, .offline: "trainer-avery"
        case .client: "client-sam"
        case .dualRole: "dual-casey"
        }
    }

    var space: String {
        switch self {
        case .trainer, .offline: "avery-home"
        case .trainerInClient: "space-sam"
        case .client: "space-sam"
        case .dualRole: "space-casey"
        }
    }

    public func storeURL(in directory: URL, account: String? = nil) -> URL {
        directory.appendingPathComponent("coaching-\(account ?? self.account)-\(rawValue).sqlite")
    }

    /// A fresh store in `directory` over `server` (the fixtures by default), opened.
    /// Two identities on one server share it to test both directions.
    public func make(in directory: URL, server: SyntheticCoachingServer = CoachingFixtures.server(),
                     account: String? = nil, space: String? = nil) async throws -> SyntheticCoachingAuthority {
        let account = account ?? self.account
        let space = space ?? self.space
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = storeURL(in: directory, account: account)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix))
        }
        let store = try WorkoutStore(url: url, initialSpace: ShownSpace(owner: .account(account), id: space))
        let authority = SyntheticCoachingAuthority(server: server, account: account, store: store,
                                                   now: { CoachingFixtures.now })
        try await authority.open()
        if self == .offline { server.setOnline(false) }
        return authority
    }
}
#endif
