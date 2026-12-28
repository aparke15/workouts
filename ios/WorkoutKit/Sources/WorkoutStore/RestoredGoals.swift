import Foundation
import WorkoutDomain

// Local-only provenance. An updatedAt written by goal generation is not
// evidence that the lifter made a new choice.
private extension RecordValue {
    var weekKey: Self { .array([self["programId"], self["exerciseId"], self["week"]]) }
    var position: Self { .array([weekKey, self["setNumber"]]) }
    var slot: Self { .array([self["programId"], self["exerciseId"], self["week"], self["setNumber"], self["createdAt"]]) }
    var generated: Self { .array([self["goalWeight"], self["goalReps"], self["goalTime"]]) }
    var choice: Self? {
        guard has("override") else { return nil }
        let goal = self["override"]
        return goal == .null ? .null : .array([goal["weight"], goal["reps"], goal["time"], goal["propagate"]])
    }
    var liveGoalRow: Bool { self["deletedAt"] == .null }
}

struct GoalSelection {
    let saved: [RecordKey: RecordValue]
    let trained: Set<RecordValue>

    func prefers(_ local: RecordValue, _ incoming: RecordValue) -> Bool {
        guard let original = saved[incoming.id], local.liveGoalRow, incoming.liveGoalRow,
              let at = original["at"].number, let updated = incoming["updatedAt"].number, updated >= at,
              local.slot == original["slot"], local.position == incoming.position,
              local.choice == original.fields?["choice"] else { return false }
        // Legacy plans can omit creation time. Compare it only when
        // both sides supply a clock, as in preferRestoredGoal.
        if let created = incoming["createdAt"].number, let here = local["createdAt"].number, created < here {
            return false
        }
        if incoming.choice != local.choice { return updated > at }
        return trained.contains(local.weekKey) && local.generated != incoming.generated
    }
}

extension StoreCommand {
    func saveBaseline(_ plan: RecordValue) throws {
        var fields: RecordValue.Fields = ["slot": plan.slot, "at": plan["updatedAt"]]
        fields["choice"] = plan.choice
        let text = String(decoding: try RecordValue.object(fields).jsonData(), as: UTF8.self)
        try db.execute("INSERT OR REPLACE INTO restored_goals VALUES (?, ?, ?, ?)",
                       space.bindings + [plan.id.binding, .text(text)])
    }

    func retireBaseline(_ id: RecordKey) throws {
        try db.execute("DELETE FROM restored_goals WHERE owner = ? AND space = ? AND plan_id = ?",
                       space.bindings + [id.binding])
    }

    func hasBaseline(_ id: RecordKey) throws -> Bool {
        try db.integer("SELECT count(*) FROM restored_goals WHERE owner = ? AND space = ? AND plan_id = ?",
                       space.bindings + [id.binding]) != 0
    }

    func savedGoals() throws -> [RecordKey: RecordValue] {
        let entries = try db.rows("""
            SELECT plan_id, typeof(plan_id), value FROM restored_goals WHERE owner = ? AND space = ?
            """, space.bindings) { row in
                try Task.checkCancellation()
                return (try row.recordKey(), try RecordValue(json: row.blob(2)))
            }
        return Dictionary(uniqueKeysWithValues: entries)
    }

    func goalRow(_ kind: RecordKind, _ id: RecordKey) throws -> RecordValue? {
        try record(kind, key: id).map { try RecordValue(json: Data($0.payload.utf8)) }
    }

    func goalSelection(_ saved: [RecordKey: RecordValue], logs: [RecordValue]) throws -> GoalSelection {
        var trained = Set<RecordValue>()
        if !saved.isEmpty {
            for log in logs where log.liveGoalRow {
                try Task.checkCancellation()
                if let local = try goalRow(.setLogs, log.id),
                   let at = local["updatedAt"].number, let incoming = log["updatedAt"].number, at >= incoming { continue }
                trained.insert(log.weekKey)
            }
        }
        return GoalSelection(saved: saved, trained: trained)
    }
}

public enum GoalReviewError: Error { case changed, clock }
public enum GoalSide: Sendable { case local, incoming }

public struct GoalConflict: Error, Equatable {
    package struct Pair: Sendable, Equatable {
        package let local, incoming: RecordValue
    }
    /// Only the comparison fields cross the app boundary. The source rows,
    /// including arbitrary backup fields, remain private to the package.
    public struct Values: Sendable {
        public let weight, reps, time: Double?

        fileprivate init(_ row: RecordValue, generated: Bool = false) {
            weight = row[generated ? "goalWeight" : "weight"].number
            reps = row[generated ? "goalReps" : "reps"].number
            time = row[generated ? "goalTime" : "time"].number
        }
    }

    public struct PerSide: Equatable, Sendable {
        public let weight, amount: Bool

        fileprivate init(_ exercise: RecordValue?) {
            let settings: RecordValue
            if let exercise, exercise.liveGoalRow {
                settings = Equipment.perSide(of: exercise)
            } else {
                settings = [:]
            }
            weight = settings["weight"] == true
            amount = settings["amount"] == true
        }
    }

    public struct SetGoal: Sendable {
        public let perSide: PerSide
        public let number: Int
        public let unit: String?
        public let effective, generated: Values
        public let manual: Values?
        public let continues: Bool
    }

    public struct Location: Sendable, Equatable {
        public let dayNumber: Int
        public let dayName: String
        public let exerciseNumber: Int
    }

    public struct Group: Sendable, Equatable {
        public let location: Location?
        let localSide, incomingSide: PerSide
        package let program, exercise, unit, incomingUnit: RecordValue
        public let week: Int
        public fileprivate(set) var manualOnly = false
        package fileprivate(set) var sets: [Pair]

        public var programName: String { program.text ?? "Unknown program" }
        public var exerciseName: String { exercise.text ?? "Unknown exercise" }

        public func goals(for side: GoalSide) -> [SetGoal] {
            sets.map { pair in
                let row = side == .local ? pair.local : pair.incoming
                return SetGoal(perSide: side == .local ? localSide : incomingSide,
                               number: row["setNumber"].int ?? 0,
                               unit: (side == .local ? unit : incomingUnit).text,
                               effective: Values(Goals.effective(row)), generated: Values(row, generated: true),
                               manual: row["override"] == .null ? nil : Values(row["override"]),
                               continues: row["override"]["propagate"] == true)
            }
        }
    }
    public enum Block: Sendable { case ownership, incompatible, perSide }
    public let groups: [Group]
    public let blocked: Block?
    package fileprivate(set) var ordinary: ManualGoalReview?
    public var isOrdinary: Bool { ordinary != nil }
    public var trainerGoalOnly: Bool { ordinary?.context?["binding"]["role"] == "client" }
    public fileprivate(set) var copyNames: [String] = []

    /// This is only offered for an owner's blocked first sync. File restores
    /// and reviews that can be settled by choosing goals never offer a copy.
    public func keepBothCopies() -> GoalResolution? {
        guard blocked != nil, !copyNames.isEmpty else { return nil }
        return GoalResolution(copying: self)
    }

    /// Build an opaque decision only for this complete, unblocked review.
    /// Confirmation reconstructs the comparison in the restore transaction.
    public func resolution(_ choices: [Int: GoalSide]) -> GoalResolution? {
        guard blocked == nil, !groups.isEmpty, choices.count == groups.count else { return nil }
        let sides = groups.indices.compactMap { choices[$0] }
        guard sides.count == groups.count, !trainerGoalOnly || sides == [.incoming] else { return nil }
        return GoalResolution(review: self, sides: sides)
    }

    // Never reuse a review with a different connection, transaction
    // revision, destination, file preview or staged first load.
    fileprivate let connection, source: UUID
    fileprivate let space: ShownSpace
    fileprivate let version: Int64
}

public struct GoalResolution: Sendable {
    let review: GoalConflict
    let sides: [GoalSide]
    fileprivate let copying: Bool

    package var ordinary: (ticket: ManualGoalReview, side: GoalSide)? {
        guard let ticket = review.ordinary, review.blocked == nil, !copying, sides.count == 1 else { return nil }
        return (ticket, sides[0])
    }

    package init(review: GoalConflict, sides: [GoalSide]) {
        self.review = review
        self.sides = sides
        copying = false
    }

    fileprivate init(copying review: GoalConflict) {
        self.review = review
        sides = []
        copying = true
    }
}

package struct GoalDecisions {
    package var incoming = Set<RecordKey>()
    var retained = Set<RecordKey>()
    package var held = [RecordKey: GoalSide]()
    package var reviewedAt = [RecordKey: Int64]()
}

extension StoreCommand {
    // Called before any incoming logs or structure are visible in records.
    func decideGoals(records: RecordValue, plans: [RecordValue], logs: [RecordValue],
                     saved: [RecordKey: RecordValue], source: UUID, writable: Bool,
                     mayCopy: Bool = false, manualGoals: ManualGoals? = nil,
                     resolution: GoalResolution?, stamp: () -> TrainingWrite) throws -> GoalDecisions {
        var decisions = GoalDecisions()
        let selection = try goalSelection(saved, logs: logs)
        var frozen = [GoalConflict.Pair]()
        var weeks = [RecordKey: Int]()
        var progress = [RecordKey: ProgramProgress]()
        var logged = Set<RecordValue>()
        var manual = Set<RecordKey>()
        var open = Set<RecordKey>()
        for row in plans where saved[row.id] != nil || manualGoals != nil {
            try Task.checkCancellation()
            guard let local = try goalRow(.setPlans, row.id), let id = local["programId"].key,
                  let week = local["week"].int else { continue }
            if let manualGoals, try manualGoals.combine(local: local, remote: row, keepLocalRow: false) == .review {
                manual.insert(row.id)
            }
            let preferred = selection.prefers(local, row)
            guard preferred || manual.contains(row.id) else { continue }
            if weeks[id] == nil {
                if let program = try record(.programs, key: id), program.deletedAt == nil {
                    let local = try trainingProgram(id).progress
                    progress[id] = local
                    weeks[id] = local.currentWeek
                } else {
                    weeks[id] = 1
                }
                logged.formUnion(try liveRows(.setLogs, program: id).map(\.weekKey))
            }
            if week < (weeks[id] ?? 1) || logged.contains(local.weekKey) {
                decisions.incoming.insert(row.id)
                frozen.append(.init(local: local, incoming: row))
            } else if manual.contains(row.id) {
                // Unknown or tied clocks require a choice even in a week
                // nobody has logged. Keep the generated progression intact.
                open.insert(row.id)
                frozen.append(.init(local: local, incoming: row))
            } else {
                decisions.incoming.insert(row.id)
            }
        }
        guard !frozen.isEmpty else {
            if resolution != nil { throw GoalReviewError.changed }
            return decisions
        }
        var review = try reviewTraining(frozen, records, logs, source, writable, progress: progress, open: open)
        if review.blocked != nil, writable, mayCopy, receiving?.staged == true {
            let write = stamp()
            let versions = try deviceVersions(for: Set(frozen.compactMap { $0.local["programId"].key }),
                                              staged: records, at: write.at)
            review.copyNames = versions.map { String(decoding: $0.name.units, as: UTF16.self) }
            if let resolution, resolution.copying, !versions.isEmpty, resolution.review == review {
                try keepDeviceVersions(versions, staged: records, write: write)
                return decisions
            }
        }
        guard let resolution, !resolution.copying, review.blocked == nil else { throw review }
        guard resolution.review == review, resolution.sides.count == review.groups.count
        else { throw GoalReviewError.changed }
        for (group, side) in zip(review.groups, resolution.sides) {
            for pair in group.sets {
                if manual.contains(pair.local.id) {
                    decisions.held[pair.local.id] = side
                } else if manualGoals != nil, !group.manualOnly {
                    decisions.reviewedAt[pair.local.id] = stamp().at
                }
            }
            guard side == .local, !group.manualOnly else { continue }
            let write = stamp()
            for pair in group.sets {
                guard let remote = pair.incoming["updatedAt"].number, let local = pair.local["updatedAt"].number,
                      Double(write.at) > remote, Double(write.at) >= local else { throw GoalReviewError.clock }
                decisions.retained.insert(pair.local.id)
                try revise(.setPlans, pair.local, write) { _ in }
                try retireBaseline(pair.local.id)
                decisions.incoming.remove(pair.local.id)
            }
        }
        return decisions
    }

    package func verifyGoals(_ resolution: GoalResolution?, held: [RecordKey: GoalSide] = [:]) throws {
        guard let resolution, !resolution.copying else { return }
        for (group, side) in zip(resolution.review.groups, resolution.sides) {
            for pair in group.sets {
                let wanted = side == .local ? pair.local : pair.incoming
                let original = held[wanted.id] == nil ? wanted : pair.local
                guard let actual = try goalRow(.setPlans, wanted.id), actual.liveGoalRow,
                      actual.slot == wanted.slot, group.manualOnly || actual.generated == wanted.generated,
                      actual.choice == original.choice, held[wanted.id] == nil || actual["overrideAt"] == original["overrideAt"]
                else { throw GoalReviewError.changed }
            }
        }
    }

    package func reconcileStagedGoals(writable: Bool, mayCopy: Bool = false, manualGoals: ManualGoals? = nil,
                                      resolution: GoalResolution?, stamp: () -> TrainingWrite) throws -> GoalDecisions {
        guard let source = receiving?.id else { throw ReplicationError.loading }
        let saved = try savedGoals()
        guard !saved.isEmpty || manualGoals != nil else {
            if resolution != nil { throw GoalReviewError.changed }
            return GoalDecisions()
        }
        var rows = [RecordKey: [RecordValue]]()
        try mergeStaged { kind, data in
            rows[RecordKey(kind.rawValue), default: []].append(data)
        }
        let decisions = try decideGoals(records: .object(rows.mapValues(RecordValue.array)),
                                        plans: rows["setPlans"] ?? [], logs: rows["setLogs"] ?? [],
                                        saved: saved, source: source, writable: writable, mayCopy: mayCopy,
                                        manualGoals: manualGoals, resolution: resolution, stamp: stamp)
        try db.execute("DELETE FROM restored_goals WHERE owner = ? AND space = ?", space.bindings)
        return decisions
    }
}

extension StoreCommand {
    /// The comparison is about one override only. Neither side supplies a
    /// replacement workout, log or generated set. Reuse the same structural
    /// checks and day positions as the first-load comparison.
    package func ordinaryConflict(_ ticket: ManualGoalReview, context: RecordValue, client: Bool) throws -> GoalConflict {
        try checkManualReview(ticket)
        let binding = context["binding"]
        guard context["plan"] == ticket.remote, context["rev"] == .integer(ticket.revision),
              binding["role"] == (client ? "client" : "trainer"),
              let id = ticket.local["programId"].key else { throw ManualGoals.Failure.changed }
        var progress = [RecordKey: ProgramProgress]()
        if let program = try goalRow(.programs, id), program.liveGoalRow {
            progress[id] = try trainingProgram(id).progress
        }
        func rows(_ name: String, _ kind: RecordKind) -> RecordValue {
            let row = context[name]
            guard kind.isValid(row), (binding[name].int ?? 0) > 0 else { return .array([]) }
            return .array([row])
        }
        let records: RecordValue = [
            "programs": rows("program", .programs), "days": rows("day", .days),
            "exercises": rows("exercise", .exercises), "setPlans": .array([ticket.remote])
        ]
        let bound = try ticket.bound(to: context, displaying: manualContext(ticket.local))
        return try reviewTraining([.init(local: ticket.local, incoming: ticket.remote)], records, [],
                                  db.connectionID, true, progress: progress, open: [ticket.local.id], ordinary: bound)
    }

    private func reviewTraining(_ frozen: [GoalConflict.Pair], _ records: RecordValue, _ logs: [RecordValue],
                        _ source: UUID, _ writable: Bool, progress: [RecordKey: ProgramProgress],
                        open: Set<RecordKey>, ordinary: ManualGoalReview? = nil) throws -> GoalConflict {
        // Use the same local projection as TrainingDay, including swap visibility.
        // Index each reviewed day/week once, independently of file and group order.
        var locations = [RecordValue: [RecordKey: GoalConflict.Location]]()
        func location(_ program: RecordKey, _ exercise: RecordValue?, _ week: Int) -> GoalConflict.Location? {
            guard let exercise, let day = exercise["dayId"].key, let local = progress[program] else { return nil }
            let key: RecordValue = .array([.stringUnits(program), .stringUnits(day), .integer(Int64(week))])
            if locations[key] == nil, let index = local.days.firstIndex(where: { $0.id == day }) {
                let name = local.days[index]["name"].text ?? "Unknown day"
                let ordered = local.sortedExercises(day: day, week: week)
                locations[key] = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { offset, row in
                    (row.id, GoalConflict.Location(dayNumber: index + 1, dayName: name, exerciseNumber: offset + 1))
                })
            }
            return locations[key]?[exercise.id]
        }

        let plans = records["setPlans"].elements ?? []
        func index(_ values: [RecordValue]) -> [RecordKey: RecordValue] {
            Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let incoming = index(plans)
        let programs = index(records["programs"].elements ?? [])
        let exercises = index(records["exercises"].elements ?? [])
        let days = index(records["days"].elements ?? [])
        var unsafe = incoming.count != plans.count || index(logs).count != logs.count
        var groups = [GoalConflict.Group]()
        var indices = [RecordValue: Int]()
        for pair in frozen {
            try Task.checkCancellation()
            let plan = pair.local
            guard let programID = plan["programId"].key, let exerciseID = plan["exerciseId"].key,
                  let week = plan["week"].int else { throw StoreError.invalidRecord }
            if plan["createdAt"] != pair.incoming["createdAt"] { unsafe = true }
            if let i = indices[plan.weekKey] {
                groups[i].sets.append(pair)
                continue
            }
            let program = try goalRow(.programs, programID)
            let exercise = try goalRow(.exercises, exerciseID)
            let other = exercises[exerciseID]
            indices[plan.weekKey] = groups.count
            groups.append(.init(location: location(programID, exercise, week),
                                localSide: .init(exercise), incomingSide: .init(other),
                                program: program?["name"] ?? "unknown program",
                                exercise: exercise?["name"] ?? "unknown exercise",
                                unit: exercise?["progression"]["unit"] ?? .null,
                                incomingUnit: other?["progression"]["unit"] ?? .null,
                                week: week, manualOnly: open.contains(plan.id), sets: [pair]))
            func active(_ ex: RecordValue, _ parent: RecordValue) -> Bool {
                week >= (ex["activeFromWeek"].int ?? 1) && week <= (parent["weeks"].int ?? 0)
                    && week <= (ex["activeUntilWeek"].int ?? Int.max)
            }
            guard let program, program.liveGoalRow, let parent = programs[programID], parent.liveGoalRow,
                  program["createdAt"] == parent["createdAt"],
                  let exercise, exercise.liveGoalRow, let other, other.liveGoalRow,
                  exercise["createdAt"] == other["createdAt"], exercise["programId"].key == programID,
                  other["programId"].key == programID, let dayID = exercise["dayId"].key,
                  other["dayId"].key == dayID, let day = try goalRow(.days, dayID), day.liveGoalRow,
                  let otherDay = days[dayID], otherDay.liveGoalRow, day["createdAt"] == otherDay["createdAt"],
                  day["programId"].key == programID, otherDay["programId"].key == programID,
                  active(exercise, program), active(other, parent),
                  exercise.setCount(week: week) == other.setCount(week: week),
                  exercise["name"] == other["name"], exercise["metric"] == other["metric"],
                  exercise["progression"]["unit"] == other["progression"]["unit"]
            else { unsafe = true; continue }
        }

        // A choice can only resolve a goal difference. It cannot select a
        // parent, reassign a log, collapse two slots or combine log versions.
        if let ordinary {
            guard let group = groups.first, let number = ordinary.local["setNumber"].int else {
                throw ManualGoals.Failure.changed
            }
            let count = ordinary.context?["exercise"].setCount(week: group.week) ?? 0
            let block: GoalConflict.Block? = unsafe || number > count ? .incompatible :
                (group.localSide == group.incomingSide ? nil : .perSide)
            var result = GoalConflict(groups: groups, blocked: block, connection: db.connectionID,
                                      source: source, space: space, version: version)
            result.ordinary = ordinary
            return result
        }
        var local = [RecordKey: RecordValue](), history = [RecordKey: RecordValue]()
        var dirty = Set<RecordKey>()
        _ = try db.rows("""
            SELECT kind, payload, pending FROM records
            WHERE owner = ? AND space = ? AND kind IN ('setPlans', 'setLogs')
            """, space.bindings) { row in
                try Task.checkCancellation()
                let value = try RecordValue(json: row.blob(1))
                if row.text(0) == "setLogs" {
                    history[value.id] = value
                } else {
                    local[value.id] = value
                    if row.optionalInteger(2) != nil { dirty.insert(value.id) }
                }
            }
        let chosen = Set(frozen.map { $0.local.id })
        let trained = Set(logs.filter(\.liveGoalRow).map(\.weekKey))
        for side in [Array(local.values), plans] {
            var slots = Set<RecordValue>()
            for row in side where row.liveGoalRow && indices[row.weekKey] != nil {
                guard slots.insert(row.position).inserted,
                      let a = local[row.id], a.liveGoalRow, let b = incoming[row.id], b.liveGoalRow,
                      a.slot == b.slot else { unsafe = true; continue }
                if !chosen.contains(row.id) {
                    let stays = dirty.contains(a.id) && !trained.contains(a.weekKey)
                        && (a["updatedAt"].number ?? 0) > (b["updatedAt"].number ?? 0)
                    if a.choice != b.choice || (a.generated != b.generated && !stays) { unsafe = true }
                }
            }
        }
        for log in Array(history.values) + logs where log.liveGoalRow && indices[log.weekKey] != nil {
            guard let key = log["setPlanId"].key, let plan = local[key], plan.liveGoalRow,
                  plan.weekKey == log.weekKey else { unsafe = true; continue }
        }
        for log in logs {
            if let old = history[log.id], old != log, indices[log.weekKey] != nil || indices[old.weekKey] != nil {
                unsafe = true
            }
        }
        for i in groups.indices {
            groups[i].sets.sort { ($0.local["setNumber"].int ?? 0) < ($1.local["setNumber"].int ?? 0) }
        }
        let block: GoalConflict.Block?
        if unsafe {
            block = .incompatible
        } else if groups.contains(where: { $0.localSide != $0.incomingSide }) {
            block = .perSide
        } else {
            block = writable ? nil : .ownership
        }
        return GoalConflict(groups: groups, blocked: block,
                            connection: db.connectionID, source: source, space: space, version: version)
    }
}
