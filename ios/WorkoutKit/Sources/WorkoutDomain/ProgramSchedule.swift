/// The synced state is separate from program structure and history.
/// Resolve competing offline selections by state time, then by UTF-16 ID.
public enum ProgramType: String, CaseIterable, Sendable { case strength, cardio, mobility }
public enum ProgramStatus: String, Sendable { case active, next, inactive, ended }
public enum ProgramAction: Sendable, Equatable {
    case makeCurrent, queue, unqueue, end, reopen
    case changeType(ProgramType)
}

/// Use the web naming sheet's trim rules before applying its UTF-16 limit.
public struct ProgramCopyName: Sendable {
    public let trimmed: String
    public let stored: RecordKey

    public init?(_ input: String) {
        let scalars = input.unicodeScalars
        guard let start = scalars.firstIndex(where: { !isWebWhitespace($0.value) }),
              let end = scalars.lastIndex(where: { !isWebWhitespace($0.value) }) else { return nil }
        trimmed = String(scalars[start...end])
        stored = RecordKey(utf16: Array(trimmed.utf16.prefix(Limits.name)))
    }
}

public struct ProgramEntry: Identifiable, Sendable, Equatable {
    public let id: RecordKey
    public let name: String
    public let tags: [RecordKey]
    public let type: ProgramType
    public private(set) var status: ProgramStatus
    public private(set) var after: RecordKey?
    public let createdAt: Double
    public let stateAt: Double
    public let endedAt: Double?
    package let stateID: RecordKey?

    fileprivate init(_ program: RecordValue, _ state: RecordValue?) {
        id = program.id
        name = program["name"].text.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled program"
        tags = program["tags"].elements?.compactMap(\.key) ?? []
        type = program["type"].text.flatMap(ProgramType.init) ?? .strength
        createdAt = program["createdAt"].number ?? 0
        stateID = state?.id
        stateAt = state?["updatedAt"].number ?? 0
        status = state?["status"].text.flatMap(ProgramStatus.init) ?? (program.has("endedAt") ? .ended : .inactive)
        after = status == .next ? state?["after"].key : nil
        let end = state == nil ? program["endedAt"].number : state?["endedAt"].number ?? stateAt
        endedAt = status == .ended ? end : nil
    }

    fileprivate func precedes(_ other: Self) -> Bool { (stateAt, id) < (other.stateAt, other.id) }

    fileprivate mutating func deactivate() {
        status = .inactive
        after = nil
    }
}

public struct ProgramTransition: Sendable {
    public fileprivate(set) var displaced = [ProgramEntry]()
    public fileprivate(set) var started: ProgramEntry?
    package fileprivate(set) var writes = [RecordKey: ProgramStatus]()
    package fileprivate(set) var after: RecordKey?
}

public enum ProgramScheduleError: Error, Equatable {
    case invalidAction, needsConfirmation, stale, activeWorkout
}

public struct ProgramSchedule: Sendable, Equatable {
    public let entries: [ProgramEntry]
    public let current: [ProgramEntry]
    private let conflicts: [RecordKey]

    package init(programs: [RecordValue], states: [RecordValue]) {
        // Web entriesOf uses the last live state in primary key order.
        var byProgram = [RecordKey: RecordValue]()
        for state in states.sorted(by: { $0.id < $1.id }) where state.live {
            if let id = state["programId"].key { byProgram[id] = state }
        }
        var all = programs.filter {
            $0.live && $0["isTemplate"] != true && $0["draft"] != true && $0.id != SlotID.oneOffs
        }.sorted { $0.id < $1.id }.map { ProgramEntry($0, byProgram[$0.id]) }
        let current = ProgramType.allCases.compactMap { type in
            all.filter { $0.type == type && $0.status == .active }.max { $0.precedes($1) }
        }
        var keep = Set(current.map(\.id))
        for entry in current {
            let queued = all.filter { $0.status == .next && $0.after == entry.id }
            if let next = queued.max(by: { $0.precedes($1) }) { keep.insert(next.id) }
        }
        var losers = [RecordKey]()
        for i in all.indices where (all[i].status == .active || all[i].status == .next) && !keep.contains(all[i].id) {
            losers.append(all[i].id)
            all[i].deactivate()
        }
        self.current = current
        entries = all
        conflicts = losers
    }

    public func current(_ type: ProgramType) -> ProgramEntry? { current.first { $0.type == type } }
    public func next(after id: RecordKey) -> ProgramEntry? { entries.first { $0.after == id } }
    public func entry(_ id: RecordKey) -> ProgramEntry? { entries.first { $0.id == id } }

    /// The program that ended last, for 14 days while nothing is current or
    /// queued: the Workout tab then offers what comes next (web NoCurrent).
    public func justEnded(at now: Int64) -> ProgramEntry? {
        guard current.isEmpty, !entries.contains(where: { $0.status == .next }) else { return nil }
        let last = entries.filter { $0.status == .ended }.max { ($0.endedAt ?? 0, $1.id) < ($1.endedAt ?? 0, $0.id) }
        guard let last, let ended = last.endedAt, ended != 0, Double(now) - ended < 14 * 86_400_000 else { return nil }
        return last
    }

    /// Only winners can displace another program. Persist the losers as
    /// inactive on the next transition so ending a winner cannot revive one.
    public func transition(_ action: ProgramAction, for id: RecordKey) throws -> ProgramTransition {
        guard let target = entry(id) else { throw ProgramScheduleError.invalidAction }
        var result = ProgramTransition()
        for loser in conflicts { result.writes[loser] = .inactive }
        func displace(_ other: ProgramEntry?) {
            guard let other, other.id != id else { return }
            result.displaced.append(other)
            result.writes[other.id] = .inactive
        }
        func takeOver(_ type: ProgramType) {
            if let old = current(type), old.id != id {
                displace(old)
                displace(next(after: old.id))
            }
            result.writes[id] = .active
        }
        switch action {
        case .makeCurrent:
            guard target.status != .ended else { throw ProgramScheduleError.invalidAction }
            takeOver(target.type)
        case .queue:
            guard target.status == .inactive, let old = current(target.type) else {
                throw ProgramScheduleError.invalidAction
            }
            displace(next(after: old.id))
            result.writes[id] = .next
            result.after = old.id
        case .unqueue:
            guard target.status == .next || target.status == .active else { throw ProgramScheduleError.invalidAction }
            result.writes[id] = .inactive
        case .end:
            guard target.status != .ended else { throw ProgramScheduleError.invalidAction }
            result.writes[id] = .ended
            if let next = next(after: id) {
                result.writes[next.id] = .active
                result.started = next
            }
        case .reopen:
            guard target.status == .ended else { throw ProgramScheduleError.invalidAction }
            result.writes[id] = current(target.type) == nil ? .active : .inactive
        case .changeType(let type):
            if target.status == .active { takeOver(type) }
        }
        return result
    }
}
