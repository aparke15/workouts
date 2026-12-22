import Foundation

/// What happens to a program a trainer assigns, in the client's space
/// (src/domain/programState.ts AssignMode).
public enum AssignMode: String, Sendable, CaseIterable {
    /// Their current program of its type. The one it replaces becomes inactive.
    case activate
    /// Starts when their current program of its type ends. With none current, it becomes current.
    case next
    /// Waits under inactive until someone starts it.
    case inactive
}

/// A trainer's program as read from the trainer's own shown space. Live rows only.
public struct AssignmentSource: Sendable, Equatable {
    public let program: RecordValue
    public let days: [RecordValue]
    public let exercises: [RecordValue]
    public let plans: [RecordValue]

    public init(program: RecordValue, days: [RecordValue], exercises: [RecordValue], plans: [RecordValue]) {
        self.program = program
        self.days = days
        self.exercises = exercises
        self.plans = plans
    }

    public var name: String { program["name"].text ?? "" }
    public var id: RecordKey { program.id }
}

public struct AssignmentRow: Sendable, Equatable {
    public let kind: RecordKind
    public let row: RecordValue
    public init(_ kind: RecordKind, _ row: RecordValue) {
        self.kind = kind
        self.row = row
    }
}

/// A Program copy for a client (copyProgram with into 'client'): new IDs,
/// as of week 1, no logs and no library tags. Built in memory and never
/// written to this phone.
public struct AssignmentCopy: Sendable {
    public let program: RecordValue
    public let days: [RecordValue]
    public let exercises: [RecordValue]
    public let setPlans: [RecordValue]

    /// The program record goes last so a copy cut off partway never shows up as a program.
    public var rows: [AssignmentRow] {
        days.map { AssignmentRow(.days, $0) } + exercises.map { AssignmentRow(.exercises, $0) }
            + setPlans.map { AssignmentRow(.setPlans, $0) } + [AssignmentRow(.programs, program)]
    }
}

/// One client's copy and the program states it writes in their space.
public struct AssignmentPlan: Sendable {
    public let copy: AssignmentCopy
    public let states: [RecordValue]
    /// Queued with nothing current of its type, so it became current instead.
    public let promoted: Bool
    /// Their programs that move to inactive.
    public let displaced: [ProgramEntry]

    public var rows: [AssignmentRow] { copy.rows + states.map { AssignmentRow(.programStates, $0) } }

    /// Batches under push_records' 500 rows (ASSIGN_BATCH).
    public var batches: [[AssignmentRow]] { Self.split(rows) }

    /// Only the program states, for a copy the client already has.
    public var stateBatches: [[AssignmentRow]] { Self.split(states.map { AssignmentRow(.programStates, $0) }) }

    private static func split(_ all: [AssignmentRow]) -> [[AssignmentRow]] {
        stride(from: 0, to: all.count, by: ProgramAssignment.batch).map {
            Array(all[$0..<min($0 + ProgramAssignment.batch, all.count)])
        }
    }
}

public enum ProgramAssignmentError: Error, Equatable {
    case invalidName, invalidSource, invalidRow(RecordKind)
}

public enum ProgramAssignment {
    public static let batch = 400

    /// staysInCopy: a swapped-out exercise or one that ends early stays behind.
    public static func staysInCopy(_ ex: RecordValue) -> Bool {
        !ex.has("replacedById") && !ex.has("activeUntilWeek")
    }

    public static func copy(_ src: AssignmentSource, name: String, keepWeights: Bool, at: Int64,
                            ids: some IDSource) throws -> AssignmentCopy {
        guard let title = ProgramCopyName(name) else { throw ProgramAssignmentError.invalidName }
        guard var program = src.program.fields, !src.program.has("deletedAt") else {
            throw ProgramAssignmentError.invalidSource
        }
        let stamp: RecordValue = .integer(at)
        let programID = RecordKey(ids.nextID())
        for key in ["draft", "endedAt", "deletedAt", "tags"] { program[key] = nil }
        program["id"] = .stringUnits(programID)
        program["name"] = .stringUnits(title.stored)
        program["isTemplate"] = false
        program["createdAt"] = stamp
        program["updatedAt"] = stamp
        let weeks = program["weeks"]?.int ?? 1

        var dayIDs = [RecordKey: RecordKey]()
        var days = [RecordValue]()
        for day in src.days {
            guard var fields = day.fields else { throw ProgramAssignmentError.invalidSource }
            let id = RecordKey(ids.nextID())
            dayIDs[day.id] = id
            fields["id"] = .stringUnits(id)
            fields["programId"] = .stringUnits(programID)
            fields["createdAt"] = stamp
            fields["updatedAt"] = stamp
            days.append(.object(fields))
        }

        var exercises = [RecordValue]()
        var plans = [RecordValue]()
        for ex in src.exercises {
            guard let oldDay = ex["dayId"].key, let day = dayIDs[oldDay], staysInCopy(ex), !ex.has("deletedAt"),
                  var fields = ex.fields else { continue }
            let id = RecordKey(ids.nextID())
            fields["id"] = .stringUnits(id)
            fields["programId"] = .stringUnits(programID)
            fields["dayId"] = .stringUnits(day)
            fields["createdAt"] = stamp
            fields["updatedAt"] = stamp
            fields["activeFromWeek"] = 1
            if !keepWeights { fields["startWeight"] = nil }
            // countsForCopy: the weeks given to a quick swap stay behind. Number(key) like web.
            let given = Set(src.exercises.filter { $0["swapOf"].key == ex.id && !$0.has("deletedAt") }
                .compactMap { $0["activeFromWeek"].number })
            let counts = (ex["weekSetCounts"].fields ?? [:]).filter { key, _ in
                guard let text = key.string else { return true }
                let trimmed = JSNumber.webTrimmed(text)
                let week = trimmed.isEmpty ? 0 : Double(trimmed)
                return week.map { !given.contains($0) } ?? true
            }
            fields["weekSetCounts"] = .object(counts)
            let copy = RecordValue.object(fields)
            exercises.append(copy)
            plans += try copyPlans(for: copy, weeks: weeks, keepWeights: keepWeights, source: ex, src.plans, at: at)
        }
        let result = AssignmentCopy(program: .object(program), days: days, exercises: exercises, setPlans: plans)
        for row in result.rows where !row.kind.isValid(row.row) { throw ProgramAssignmentError.invalidRow(row.kind) }
        return result
    }

    private static func copyPlans(for copy: RecordValue, weeks: Int, keepWeights: Bool, source ex: RecordValue,
                                  _ sourcePlans: [RecordValue], at: Int64) throws -> [RecordValue] {
        func slot(_ fields: RecordValue.Fields) -> RecordValue? {
            guard let week = fields["week"]?.int, let n = fields["setNumber"]?.int else { return nil }
            var plan = fields
            plan["id"] = .stringUnits(SlotID.plan(copy.id, week: week, set: n))
            plan["programId"] = copy["programId"]
            plan["exerciseId"] = copy["id"]
            plan["createdAt"] = .integer(at)
            plan["updatedAt"] = .integer(at)
            return .object(plan)
        }
        var overrides = [RecordValue]()
        if keepWeights {
            for plan in sourcePlans where plan["exerciseId"].key == ex.id && plan["override"].fields != nil
                && !plan.has("deletedAt") {
                var fields = plan.fields ?? [:]
                for key in ["id", "createdAt", "updatedAt", "programId", "exerciseId"] { fields[key] = nil }
                guard let row = slot(fields) else { throw ProgramAssignmentError.invalidSource }
                overrides.append(row)
            }
        }
        guard Set(overrides.map(\.id)).count == overrides.count else { throw ProgramAssignmentError.invalidSource }
        let changes = Goals.generate(exercise: copy, weeks: weeks, plans: overrides, logs: [], frozen: [], current: 1)
        let removed = Set(changes.remove)
        let updated = Dictionary(changes.update.map { ($0.id, $0.goals) }, uniquingKeysWith: { _, last in last })
        var byID = [RecordKey: RecordValue]()
        for plan in overrides where !removed.contains(plan.id) {
            guard var fields = plan.fields else { continue }
            if let goals = updated[plan.id] {
                for key in ["goalWeight", "goalReps", "goalTime"] { fields[key] = goals.fields?[key] }
            }
            byID[plan.id] = .object(fields)
        }
        for created in changes.create {
            guard let fields = created.fields, let row = slot(fields) else { continue }
            byID[row.id] = row
        }
        return byID.values.sorted {
            let (wa, wb) = ($0["week"].int ?? 0, $1["week"].int ?? 0)
            return wa != wb ? wa < wb : ($0["setNumber"].int ?? 0) < ($1["setNumber"].int ?? 0)
        }
    }

    /// assignTransition in the client's space, as read now: the state rows
    /// to push after the copy. Nothing for inactive.
    public static func plan(_ copy: AssignmentCopy, theirPrograms: [RecordValue], theirStates: [RecordValue],
                            mode: AssignMode, at: Int64) throws -> AssignmentPlan {
        guard mode != .inactive else { return AssignmentPlan(copy: copy, states: [], promoted: false, displaced: []) }
        let id = copy.program.id
        let schedule = ProgramSchedule(programs: theirPrograms.filter { $0.id != id } + [copy.program],
                                       states: theirStates)
        let type = copy.program["type"].text.flatMap(ProgramType.init) ?? .strength
        let action: ProgramAction = mode == .next && schedule.current(type) != nil ? .queue : .makeCurrent
        let transition = try schedule.transition(action, for: id)
        let displaced = transition.displaced.map(\.id)
        // Tidying first, then the displaced in order, then the copy (web Map order).
        let tidy = transition.writes.keys.filter { $0 != id && !displaced.contains($0) }.sorted()
        let order = tidy + displaced.filter { transition.writes[$0] != nil } + (transition.writes[id] == nil ? [] : [id])
        var previous = [RecordKey: RecordValue]()
        for state in theirStates.sorted(by: { $0.id < $1.id }) where !state.has("deletedAt") {
            if let program = state["programId"].key { previous[program] = state }
        }
        var seen = Set<RecordKey>()
        let states: [RecordValue] = try order.compactMap { program in
            guard seen.insert(program).inserted, let status = transition.writes[program] else { return nil }
            let old = previous[program]
            var fields: RecordValue.Fields = [
                "id": .stringUnits(old?.id ?? program), "programId": .stringUnits(program),
                "status": .string(status.rawValue),
                "createdAt": old?.fields?["createdAt"] ?? .integer(at), "updatedAt": .integer(at),
            ]
            if status == .next, let after = transition.after, program == id { fields["after"] = .stringUnits(after) }
            if status == .ended { fields["endedAt"] = .integer(at) }
            let row = RecordValue.object(fields)
            guard RecordKind.programStates.isValid(row) else { throw ProgramAssignmentError.invalidRow(.programStates) }
            return row
        }
        return AssignmentPlan(copy: copy, states: states, promoted: mode == .next && action == .makeCurrent,
                              displaced: transition.displaced)
    }
}
