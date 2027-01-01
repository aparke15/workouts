import Foundation
import WorkoutDomain
import WorkoutStore

/// What the coaching screens draw. Holds no client records: those come back
/// from a single call, stamped with the epoch they belong to.
public struct CoachingState: Sendable, Equatable {
    /// Compared to drop another account's content; never shown.
    public let account: String
    public let accountType: AccountType?
    /// False when the type couldn't be read, so nobody is asked to choose again.
    public let accountTypeKnown: Bool
    public let shown: CoachingSpace?
    public let spaces: [CoachingSpace]
    /// For a shown trainer's space: whether this client shares body weight / check-ins.
    public let bodyShared: Bool?
    public let checkInsShared: Bool?
    /// The shown space is missing from a fresh membership list: removed or deleted.
    public let lostShown: Bool
    /// Whether the shown space can be left or deleted here.
    public let departures: DepartureOffer
    public let epoch: Int

    public var clients: [CoachingSpace] { CoachingSpaces.clients(spaces) }
    public var trainers: [CoachingSpace] { CoachingSpaces.trainers(spaces) }
    public var personal: CoachingSpace? { CoachingSpaces.personal(spaces) }
}

public struct AssignResult: Sendable, Equatable {
    public struct Failure: Sendable, Equatable {
        public let space: String
        public let error: CoachingError
    }
    /// Clients who got their copy, in the order asked.
    public var ok: [String] = []
    /// Clients who did not. Nothing of a failed copy shows: its program record goes last.
    public var failed: [Failure] = []
    /// Retry only failed recipients, in the original order. A failure can hide a
    /// copy that landed, so a retry sends the same copy again, not a second one.
    public var retryClients: [String] { failed.map(\.space) }
    /// Clients who got it as current because there was nothing to queue it after.
    public var promoted: [String] = []
}

/// A reviewed departure. It names the exact grant, epoch, space and
/// generation, so a confirmation shown before a switch cannot act after it.
public struct DepartureReview: Sendable, Equatable {
    public let action: CoachingDeparture
    public let space: CoachingSpace
    public let generation: Int64
    public let message: String
    /// Changes the server refused. Only this phone has them, and it drops them.
    public let refused: Int
    let epoch: Int
    let token: ObjectIdentifier
}

/// The coaching journeys over one CoachingAuthority. Serializes changes of
/// space, and checks the grant, its generation and this coordinator's epoch
/// after every suspension. Invalidation (switch, leave, delete, another
/// account) drops every result still in flight.
public actor CoachingCoordinator {
    private struct Ticket: Sendable {
        let grant: CoachingGrant
        let epoch: Int
    }

    public static let assignAtOnce = 4

    private let authority: any CoachingAuthority
    private let rules: ClientOverviewRules
    private let now: @Sendable () -> Int64
    private let ids: any IDSource
    private var epoch = 0
    private var current: CoachingGrant?
    private var spaces: [CoachingSpace]?
    private var shares: CoachingShares?
    private var transitioning = false

    private struct UnsettledKey: Hashable {
        let client: String
        let program: RecordKey
        let name: String
        let keepWeights: Bool
    }
    private struct Unsettled {
        let source: AssignmentSource
        let copy: AssignmentCopy
    }
    /// Copies sent without a confirmed answer, by client. Kept in memory
    /// across grants of one account so a retry reuses their IDs.
    private var unsettled = [UnsettledKey: Unsettled]()
    private var unsettledAccount: String?

    public init(authority: any CoachingAuthority, calendar: Calendar, ids: any IDSource,
                now: @escaping @Sendable () -> Int64) {
        self.authority = authority
        rules = ClientOverviewRules(calendar: calendar)
        self.ids = ids
        self.now = now
    }

    public nonisolated var calendar: CoachingCalendar { rules.dates }

    /// Drop everything this coordinator knows. Every result in flight is then stale.
    public func invalidate() {
        epoch += 1
        current = nil
        spaces = nil
        shares = nil
    }

    private func begin() async throws -> Ticket {
        try Task.checkCancellation()
        guard !transitioning else { throw CoachingError.stale }
        let grant: CoachingGrant
        do { grant = try await authority.grant() } catch { throw CoachingError.from(error) }
        guard grant.isValid else { throw CoachingError.locked }
        guard !transitioning else { throw CoachingError.stale }
        if let old = current, !old.same(grant) { invalidate() }
        if unsettledAccount != grant.account {
            unsettled = [:]
            unsettledAccount = grant.account
        }
        current = grant
        return Ticket(grant: grant, epoch: epoch)
    }

    private func check(_ t: Ticket) throws {
        try Task.checkCancellation()
        guard t.epoch == epoch, !transitioning, t.grant.isValid, current?.same(t.grant) == true
        else { throw CoachingError.stale }
    }

    private func verify(_ t: Ticket) throws { try check(t) }

    private func transport(_ t: Ticket) async throws -> any CoachingTransport {
        let transport: any CoachingTransport
        do { transport = try await authority.transport(for: t.grant) } catch { throw CoachingError.from(error) }
        try check(t)
        return transport
    }

    /// Run a server call, then confirm the reply still belongs to this ticket.
    private func call<T: Sendable>(_ t: Ticket, _ body: () async throws -> T) async throws -> T {
        try check(t)
        let value: T
        do { value = try await body() } catch { throw CoachingError.from(error) }
        try check(t)
        return value
    }

    private func command<T: Sendable>(_ t: Ticket, _ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T {
        try check(t)
        let value: T
        do { value = try await authority.command(t.grant, body) } catch { throw CoachingError.from(error) }
        try check(t)
        return value
    }

    private func shown(_ t: Ticket) throws -> CoachingSpace {
        guard let space = t.grant.space else { throw CoachingError.notAllowed }
        return space
    }

    /// The space must be one this account is a member of, by the freshest list.
    private func member(_ id: String, _ t: Ticket) throws -> CoachingSpace {
        guard let space = (spaces ?? t.grant.memberships).first(where: { $0.id.utf8.elementsEqual(id.utf8) })
        else { throw CoachingError.denied }
        return space
    }

    private func state(_ t: Ticket) -> CoachingState {
        let list = spaces ?? t.grant.memberships
        let shown = t.grant.space.flatMap { s in list.first { $0.id.utf8.elementsEqual(s.id.utf8) } ?? s }
        // Gone from the freshest list: the client was removed, or the space deleted.
        let lost = t.grant.shown.map { id in !list.contains { $0.id.utf8.elementsEqual(id.utf8) } } ?? false
        let client = shown.flatMap { $0.isTrainerSpace ? $0.id : nil }
        return CoachingState(account: t.grant.account, accountType: t.grant.accountType,
                             accountTypeKnown: t.grant.accountTypeKnown, shown: shown, spaces: list,
                             bodyShared: client.flatMap { id in shares.map { $0.body.contains(id) } },
                             checkInsShared: client.flatMap { id in shares.map { $0.checkIns.contains(id) } },
                             lostShown: lost, departures: offer(shown, t), epoch: t.epoch)
    }

    private func offer(_ space: CoachingSpace?, _ t: Ticket) -> DepartureOffer {
        space?.membership != nil ? .available : spaces != nil || t.grant.listed ? .web : .needsConnection
    }

    // MARK: Spaces and invitations

    /// Asks which spaces there are and what this account shares. Offline,
    /// the last verified memberships come back without shares.
    public func refresh() async throws -> CoachingState {
        let t = try await begin()
        let server = try await transport(t)
        do {
            let list = try await call(t) { try await server.mySpaces() }
            spaces = list
            shares = try await call(t) { try await server.shares() }
        } catch CoachingError.offline {
            try check(t)
        }
        return state(t)
    }

    public func chooseAccountType(_ type: AccountType) async throws -> AccountType? {
        let t = try await begin()
        let server = try await transport(t)
        return try await call(t) { try await server.setAccountType(type) }
    }

    /// A trainer adds a client: a new space with an invite code. Show it next with `show`.
    public func addClient(named name: String) async throws -> CoachingSpace {
        let t = try await begin()
        guard t.grant.accountType == .trainer else { throw CoachingError.notAllowed }
        guard let title = ProgramCopyName(name) else { throw CoachingError.invalidName }
        guard title.trimmed.unicodeScalars.count <= 80 else { throw CoachingError.longName }
        let server = try await transport(t)
        let space = try await call(t) { try await server.createClientSpace(name: title.trimmed) }
        guard space.isClientSpace else { throw CoachingError.denied }
        spaces = try await call(t) { try await server.mySpaces() }
        return space
    }

    /// Joins a trainer with their code. Show it next with `show`.
    public func join(code: String) async throws -> CoachingSpace {
        let t = try await begin()
        guard InviteCode.isComplete(code) else { throw CoachingError.invalidCode }
        let server = try await transport(t)
        let space = try await call(t) { try await server.joinSpace(code: InviteCode.normalized(code)) }
        guard space.isTrainerSpace else { throw CoachingError.denied }
        spaces = try await call(t) { try await server.mySpaces() }
        return space
    }

    /// Trainer: replaces the invite code. The old one stops working.
    public func newInviteCode(for id: String) async throws -> CoachingSpace {
        let t = try await begin()
        guard try member(id, t).isClientSpace else { throw CoachingError.notAllowed }
        let server = try await transport(t)
        let space = try await call(t) { try await server.newInviteCode(space: id) }
        spaces = try await call(t) { try await server.mySpaces() }
        return space
    }

    /// Trainer: the client loses access. The program stays, with a new code.
    public func removeClient(_ id: String, confirmed: Bool) async throws -> CoachingSpace {
        guard confirmed else { throw CoachingError.needsConfirmation }
        let t = try await begin()
        let space = try member(id, t)
        guard space.isClientSpace, space.members >= 2 else { throw CoachingError.notAllowed }
        let server = try await transport(t)
        let updated = try await call(t) { try await server.removeClient(space: id) }
        spaces = try await call(t) { try await server.mySpaces() }
        return updated
    }

    /// Show another member space. Everything read for the old one is dropped first.
    public func show(_ id: String) async throws {
        let t = try await begin()
        _ = try member(id, t)
        transitioning = true
        invalidate()
        defer { transitioning = false; invalidate() }
        do { try await authority.show(id, from: t.grant) } catch { throw CoachingError.from(error) }
    }

    // MARK: Trainer views

    /// Every client at a glance, read without loading their spaces. Cards
    /// arrive through `onCard` while current. A stale card is never delivered.
    public func overview(onCard: @escaping @Sendable (ClientCard) async -> Void = { _ in }) async throws -> [ClientCard] {
        let t = try await begin()
        guard t.grant.accountType == .trainer else { throw CoachingError.notAllowed }
        let server = try await transport(t)
        do { spaces = try await call(t) { try await server.mySpaces() } } catch CoachingError.offline { try check(t) }
        let clients = CoachingSpaces.clients(spaces ?? t.grant.memberships)
        let reader = TrainerReader(transport: server, rules: rules)
        let at = now()
        let cards = try await call(t) {
            try await reader.overview(clients, now: at) { [weak self] card in
                guard let self, await self.isCurrent(t) else { return }
                await onCard(card)
            }
        }
        return cards
    }

    private func isCurrent(_ t: Ticket) -> Bool { (try? check(t)) != nil }

    /// A client's programs with their states, for the assign sheet's warnings.
    public func clientSchedule(_ id: String) async throws -> ProgramSchedule {
        let t = try await begin()
        guard try member(id, t).isClientSpace else { throw CoachingError.notAllowed }
        let reader = TrainerReader(transport: try await transport(t), rules: rules)
        let theirs = try await call(t) { try await reader.programs(id) }
        return ProgramSchedule(programs: theirs.programs, states: theirs.states)
    }

    /// A client's weigh-ins while they share them. Never stored.
    public func sharedBodyEntries(_ id: String) async throws -> [RecordValue] {
        let t = try await begin()
        guard try member(id, t).isClientSpace else { throw CoachingError.notAllowed }
        let reader = TrainerReader(transport: try await transport(t), rules: rules)
        return try await call(t) { try await reader.bodyEntries(id) }
            .sorted { ($0["date"].text ?? "") < ($1["date"].text ?? "") }
    }

    // MARK: Assigning

    public func assignablePrograms() async throws -> [(id: RecordKey, name: String)] {
        let t = try await begin()
        let space = try shown(t)
        guard CoachingPolicy.mayAssign(from: space, accountType: t.grant.accountType) else { return [] }
        return try await command(t) { try $0.assignablePrograms(in: space) }
    }

    public func assignableClients() async throws -> [CoachingSpace] {
        let t = try await begin()
        return CoachingSpaces.assignable(spaces ?? t.grant.memberships, shown: t.grant.space?.id,
                                         accountType: t.grant.accountType)
    }

    /// A copy for each client, pushed straight to their space. One client's
    /// failure is reported and the rest carry on. Nothing on this phone changes.
    public func assign(_ program: RecordKey, to clients: [String], name: String, keepWeights: Bool,
                       mode: AssignMode,
                       onDone: @escaping @Sendable (String, CoachingError?) async -> Void = { _, _ in })
        async throws -> AssignResult {
        let t = try await begin()
        let space = try shown(t)
        guard CoachingPolicy.mayAssign(from: space, accountType: t.grant.accountType) else { throw CoachingError.notAllowed }
        guard ProgramCopyName(name) != nil else { throw CoachingError.invalidName }
        let allowed = Set(CoachingSpaces.assignable(spaces ?? t.grant.memberships, shown: space.id,
                                                    accountType: t.grant.accountType).map(\.id))
        guard !clients.isEmpty, clients.allSatisfy(allowed.contains), Set(clients).count == clients.count
        else { throw CoachingError.notAllowed }
        let source = try await command(t) { try $0.assignmentSource(program, in: space) }
        let server = try await transport(t)
        let reader = TrainerReader(transport: server, rules: rules)
        let now = self.now
        let gate: @Sendable () async throws -> Void = { [weak self] in
            guard let self else { throw CoachingError.stale }
            try await self.verify(t)
        }
        let prepare: @Sendable (String, Bool) async throws -> (AssignmentCopy, Bool) = { [weak self] client, replacing in
            guard let self else { throw CoachingError.stale }
            let key = UnsettledKey(client: client, program: program, name: name, keepWeights: keepWeights)
            return try await self.copy(source, for: key, replacing: replacing, t)
        }
        var result = AssignResult()
        for start in stride(from: 0, to: clients.count, by: Self.assignAtOnce) {
            let chunk = Array(clients[start..<min(start + Self.assignAtOnce, clients.count)])
            let outcomes = await withTaskGroup(of: (String, Result<Bool, CoachingError>).self) { group in
                for client in chunk {
                    group.addTask {
                        do {
                            let promoted = try await Self.assignOne(to: client, mode: mode, server: server, reader: reader,
                                                                    now: now, prepare: prepare, gate: gate)
                            await onDone(client, nil)
                            return (client, .success(promoted))
                        } catch {
                            let failure = (CoachingError.from(error) as? CoachingError) ?? .unavailable
                            await onDone(client, failure)
                            return (client, .failure(failure))
                        }
                    }
                }
                var all = [(String, Result<Bool, CoachingError>)]()
                for await outcome in group { all.append(outcome) }
                return all
            }
            for (client, outcome) in outcomes {
                switch outcome {
                case .success(let promoted):
                    result.ok.append(client)
                    unsettled[UnsettledKey(client: client, program: program, name: name, keepWeights: keepWeights)] = nil
                    if promoted { result.promoted.append(client) }
                case .failure(let error):
                    result.failed.append(.init(space: client, error: error))
                }
            }
        }
        // In the order asked, whatever order they finished in.
        let order = Dictionary(uniqueKeysWithValues: clients.enumerated().map { ($1, $0) })
        result.ok.sort { order[$0]! < order[$1]! }
        result.promoted.sort { order[$0]! < order[$1]! }
        result.failed.sort { order[$0.space]! < order[$1.space]! }
        // A grant that changed on the way cannot take back copies that landed.
        // Say who has one, or the trainer would send everyone another.
        do { try check(t) } catch {
            guard !result.ok.isEmpty else { throw error }
        }
        return result
    }

    /// The copy to send, and whether an earlier try may already have landed.
    private func copy(_ source: AssignmentSource, for key: UnsettledKey, replacing: Bool,
                      _ t: Ticket) throws -> (AssignmentCopy, Bool) {
        try check(t)
        if !replacing, let saved = unsettled[key], saved.source == source { return (saved.copy, true) }
        let copy = try ProgramAssignment.copy(source, name: key.name, keepWeights: key.keepWeights, at: now(), ids: ids)
        unsettled[key] = Unsettled(source: source, copy: copy)
        return (copy, false)
    }

    private static func assignOne(to client: String, mode: AssignMode, server: any CoachingTransport,
                                  reader: TrainerReader, now: @Sendable () -> Int64,
                                  prepare: @Sendable (String, Bool) async throws -> (AssignmentCopy, Bool),
                                  gate: @Sendable () async throws -> Void) async throws -> Bool {
        let first = try await prepare(client, false)
        var copy = first.0
        let again = first.1
        var theirs: (programs: [RecordValue], states: [RecordValue]) = ([], [])
        if again || mode != .inactive {
            try await gate()
            theirs = try await reader.programs(client)
        }
        var landed = false
        if again, let row = theirs.programs.first(where: { $0.id == copy.program.id }) {
            if row.has("deletedAt") {
                // It arrived and was deleted since. Sending it now is a new copy.
                copy = try await prepare(client, true).0
            } else {
                landed = true
                let status = theirs.states.last {
                    $0["programId"].key == copy.program.id && !$0.has("deletedAt")
                }?["status"].text
                switch mode {
                case .inactive: return false
                case .activate: if status == ProgramStatus.active.rawValue { return false }
                case .next:
                    if status == ProgramStatus.active.rawValue { return true }
                    if status == ProgramStatus.next.rawValue { return false }
                }
            }
        }
        let plan = try ProgramAssignment.plan(copy, theirPrograms: theirs.programs, theirStates: theirs.states,
                                              mode: mode, at: now())
        for batch in landed ? plan.stateBatches : plan.batches {
            // Never send a later batch for a grant that has gone.
            try await gate()
            let verdicts = try await server.push(space: client, rows: batch)
            guard verdicts.count == batch.count else { throw CoachingError.unavailable }
            for case .refused(let kind) in verdicts { throw CoachingError.refused(kind) }
        }
        return plan.promoted
    }

    // MARK: Client sharing

    public func setBodyShare(_ on: Bool) async throws -> CoachingState {
        try await share(on) { server, id in try await server.setBodyShare(space: id, on: on) }
    }

    public func setCheckInShare(_ on: Bool) async throws -> CoachingState {
        try await share(on) { server, id in try await server.setCheckInShare(space: id, on: on) }
    }

    private func share(_ on: Bool, _ body: @Sendable (any CoachingTransport, String) async throws -> Void)
        async throws -> CoachingState {
        let t = try await begin()
        let space = try shown(t)
        guard CoachingPolicy.mayShare(in: space) else { throw CoachingError.notAllowed }
        _ = try member(space.id, t)
        let server = try await transport(t)
        try await call(t) { try await body(server, space.id) }
        // The server's answer settles it.
        shares = try await call(t) { try await server.shares() }
        return state(t)
    }

    // MARK: Check-ins and replies (this phone's store, synced by #120)

    public func thisWeek() async throws -> (week: String, row: RecordValue?) {
        let t = try await begin()
        guard try shown(t).isTrainerSpace else { throw CoachingError.notAllowed }
        let week = rules.dates.weekStartKey(now())
        return (week, try await command(t) { try $0.checkIn(weekStart: week) })
    }

    @discardableResult
    public func saveCheckIn(_ values: CheckInValues, week: String) async throws -> Bool {
        let t = try await begin()
        let space = try shown(t)
        guard space.isTrainerSpace, week == rules.dates.weekStartKey(now()) else { throw CoachingError.notAllowed }
        let at = now()
        return try await command(t) { try $0.saveCheckIn(values, weekStart: week, in: space, at: at) }
    }

    public func noteThread(exercise: RecordKey, week: Int) async throws -> NoteThread {
        let t = try await begin()
        return try await command(t) { try $0.noteThread(exercise: exercise, week: week) }
    }

    @discardableResult
    public func saveReply(_ text: String, exercise: RecordKey, week: Int) async throws -> Bool {
        let t = try await begin()
        let space = try shown(t)
        let at = now()
        return try await command(t) { try $0.saveNoteReply(text, exercise: exercise, week: week, in: space, at: at) }
    }

    /// Ask the one coordinator to send pending replies and check-ins now.
    public func syncNow() async throws {
        let t = try await begin()
        do { try await authority.sync(t.grant) } catch { throw CoachingError.from(error) }
        try check(t)
    }

    // MARK: Leaving and deleting

    /// The confirmation for leaving (client) or deleting (trainer) the shown space.
    public func review(_ action: CoachingDeparture) async throws -> DepartureReview {
        let t = try await begin()
        let space = try member(try shown(t).id, t)
        switch action {
        case .leave: guard space.isTrainerSpace else { throw CoachingError.notAllowed }
        case .deleteSpace: guard space.isClientSpace else { throw CoachingError.notAllowed }
        }
        switch offer(space, t) {
        case .available: break
        case .needsConnection: throw CoachingError.offline
        case .web: throw CoachingError.departuresUnavailable
        }
        let refused = try await command(t) { try $0.coachingRefusedCount() }
        return DepartureReview(action: action, space: space, generation: t.grant.generation,
                               message: action == .leave ? CoachingCopy.leave(space) : CoachingCopy.delete(space),
                               refused: refused, epoch: t.epoch, token: ObjectIdentifier(t.grant.token))
    }

    /// Only the exact reviewed grant, space and generation can depart, after
    /// explicit confirmation. Leaving sends unsent edits first, and refuses if it can't.
    public func depart(_ review: DepartureReview, confirmed: Bool) async throws {
        guard confirmed else { throw CoachingError.needsConfirmation }
        let t = try await begin()
        guard review.epoch == t.epoch, review.token == ObjectIdentifier(t.grant.token),
              review.generation == t.grant.generation,
              t.grant.space?.id.utf8.elementsEqual(review.space.id.utf8) == true else { throw CoachingError.stale }
        guard let membership = review.space.membership else { throw CoachingError.departuresUnavailable }
        transitioning = true
        invalidate()
        defer { transitioning = false; invalidate() }
        do { try await authority.depart(review.action, membership: membership, from: t.grant) } catch { throw CoachingError.from(error) }
    }
}
