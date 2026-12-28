import Foundation
import WorkoutDomain

public struct TrainingWrite: Sendable {
    public let at: Int64
    let ids: any IDSource
    package private(set) var manualGoals: ManualGoals?

    public init(at: Int64, ids: some IDSource) {
        self.at = at
        self.ids = ids
    }

    #if DEBUG
    package func rehearsing(_ rules: ManualGoals) -> Self {
        var write = self
        write.manualGoals = rules
        return write
    }
    #endif

    var time: RecordValue { .integer(at) }

    // Draft edits can follow a restore from a faster clock. Only advance
    // versions of rows we replace. Keep the actual clock for backup checks,
    // creation dates and unrelated writes (including restore regeneration).
    private var advancesVersions = false
    var draftEdit: Self {
        var edit = self
        edit.advancesVersions = true
        return edit
    }

    func version(after previous: RecordValue?) -> RecordValue {
        guard advancesVersions, let prior = previous?.number, prior >= Double(at) else { return time }
        // Next whole millisecond, even for fractional web dates. Above
        // 2^53 one millisecond may no longer change a JavaScript number.
        return .numeric(max(prior.rounded(.down) + 1, prior.nextUp))
    }

    func newRow(_ fields: RecordValue.Fields, id: RecordKey? = nil, replacing old: RecordValue? = nil) -> RecordValue {
        var row = fields
        row["id"] = .stringUnits(id ?? RecordKey(ids.nextID()))
        row["createdAt"] = time
        row["updatedAt"] = version(after: old?["updatedAt"])
        return .object(row)
    }
}

extension ProgramProgress {
    func requireMetric(_ metric: PhoneMetric, for plan: RecordValue) throws {
        guard exercises.first(where: { $0["id"] == plan["exerciseId"] })?.phoneMetric == metric
        else { throw WorkoutInputError.unsupportedMetric }
    }
}

extension StoreCommand {
    func write(_ kind: RecordKind, _ row: RecordValue) throws {
        guard kind.isValid(row) else { throw StoreError.invalidRecord }
        try put(kind, payload: String(decoding: row.jsonData(), as: UTF8.self))
    }

    func insert(_ kind: RecordKind, _ row: RecordValue) throws {
        guard kind.isValid(row) else { throw StoreError.invalidRecord }
        try put(kind, payload: String(decoding: row.jsonData(), as: UTF8.self), inserting: true)
    }

    func revise(_ kind: RecordKind, _ row: RecordValue, _ stamp: TrainingWrite,
                _ change: (inout RecordValue.Fields) -> Void) throws {
        guard var fields = row.fields else { throw StoreError.invalidRecord }
        change(&fields)
        fields["updatedAt"] = stamp.version(after: row["updatedAt"])
        try write(kind, .object(fields))
    }

    // A live state supersedes the legacy endedAt flag (web effectiveState).
    func canRegenerate(_ id: RecordKey) throws -> Bool {
        guard let program = try liveRows(.programs, program: id).first else { return false }
        if let state = try liveRows(.programStates, program: id).last {
            return state["status"] != "ended"
        }
        return !program.has("endedAt")
    }

    func editable(_ id: RecordKey) throws -> TrainingProgram {
        guard try activeSession() == nil, try canRegenerate(id)
        else { throw StoreError.invalidRecord }
        return try trainingProgram(id)
    }

    public func createProgram(name: String, weeks: Int, type: ProgramType = .strength, draft: Bool = false,
                              _ stamp: TrainingWrite) throws -> RecordKey {
        guard try activeSession() == nil else { throw ProgramScheduleError.activeWorkout }
        var fields: RecordValue.Fields = ["name": .string(name), "weeks": .integer(Int64(weeks)),
                                          "isTemplate": false, "notes": ""]
        if type != .strength { fields["type"] = .string(type.rawValue) }
        if draft { fields["draft"] = true }
        return try insertProgram(stamp.newRow(fields))
    }

    func insertProgram(_ row: RecordValue) throws -> RecordKey {
        guard row.id != SlotID.oneOffs, try record(.programStates, key: row.id) == nil,
              try db.integer("SELECT count(*) FROM records WHERE owner = ? AND space = ? AND program_id = ?",
                             space.bindings + [row.id.binding]) == 0 else {
            throw StoreError.invalidRecord
        }
        try insert(.programs, row)
        return row.id
    }

    public func activate(_ id: RecordKey, _ stamp: TrainingWrite) throws {
        try changeProgram(id, action: .makeCurrent, reviewing: programLineup(), stamp)
    }

    @discardableResult
    public func addDay(program id: RecordKey, name: String, _ stamp: TrainingWrite) throws -> RecordKey {
        try checkMayEdit(id)
        return try insertDay(in: editable(id), name: name, type: nil, notes: nil, stamp)
    }

    func insertDay(in program: TrainingProgram, name: String, type: RecordValue?, notes: RecordValue?,
                   _ stamp: TrainingWrite) throws -> RecordKey {
        let days = program.progress.days
        let order = (days.compactMap { $0["order"].number }.max() ?? -1) + 1
        var fields: RecordValue.Fields = ["programId": program.program["id"], "name": .string(name),
            "type": type ?? (program.program["type"] == "cardio" ? "cardio" : "strength"), "order": .numeric(order)]
        fields["notes"] = notes
        let row = stamp.newRow(fields)
        try insert(.days, row)
        if program.program["draft"] == true { try checkDraftBackup(stamp) }
        return row.id
    }

    @discardableResult
    public func addExercise(program id: RecordKey, day: RecordKey, input: RecordValue,
                            _ stamp: TrainingWrite) throws -> RecordKey {
        try checkMayEdit(id)
        let full = try editable(id)
        let progress = full.progress
        let result = try insertExercise(progress, program: id, day: day, input: input,
                                        week: progress.currentWeek, onlyThisWeek: false, stamp)
        try regenerate(id, full.program["draft"] == true ? stamp.draftEdit : stamp, creatingFor: [result])
        if full.program["draft"] == true { try checkDraftBackup(stamp) }
        return result
    }

    func insertExercise(_ progress: ProgramProgress, program id: RecordKey, day: RecordKey, input: RecordValue,
                        week: Int, onlyThisWeek: Bool, _ stamp: TrainingWrite) throws -> RecordKey {
        guard progress.days.contains(where: { $0.id == day }) else { throw StoreError.invalidRecord }
        let siblings = progress.exercises.filter { $0["dayId"].key == day }
        let order = (siblings.compactMap { $0["order"].number }.max() ?? -1) + 1
        var fields: RecordValue.Fields = [
            "programId": .stringUnits(id), "dayId": .stringUnits(day), "order": .numeric(order),
            "weekSetCounts": [:], "activeFromWeek": .integer(Int64(week)),
        ]
        if onlyThisWeek { fields["activeUntilWeek"] = .integer(Int64(week)) }
        for key in ["name", "metric", "repRange", "defaultSets", "startWeight", "progression",
                    "restSeconds", "perSide", "lastSet", "notes", "timer", "bar"] {
            fields[key] = input.fields?[key]
        }
        if input.phoneMetric != .weighted {
            fields["startWeight"] = nil
            fields["bar"] = nil
        }
        if input.phoneMetric == .interval {
            fields["lastSet"] = nil
            fields["perSide"] = nil
        }
        let row = stamp.newRow(fields)
        try insert(.exercises, row)
        return row.id
    }

    public func planLastSet(program id: RecordKey, exercise: RecordValue, type: SetChoice,
                            _ stamp: TrainingWrite) throws {
        try checkMayEdit(id)
        let full = try editable(id)
        guard full.progress.exercises.contains(exercise), let metric = exercise.phoneMetric,
              metric != .interval, type == .normal || SetRules.allowedLastSet(metric.rawValue).contains(type.rawValue)
        else { throw WorkoutInputError.staleSet }
        try revise(.exercises, exercise, stamp.draftEdit) {
            $0["lastSet"] = type.resolved(nil).map(RecordValue.string)
        }
        try regenerate(id, stamp.draftEdit)
        if full.program["draft"] == true { try checkDraftBackup(stamp) }
    }

    public func linkToNext(program id: RecordKey, day: RecordKey, week: Int, exercise: RecordKey,
                           next: RecordKey, link: Bool, _ stamp: TrainingWrite) throws {
        try checkMayEdit(id)
        let full = try editable(id)
        guard week == full.progress.currentWeek else { throw StoreError.invalidRecord }
        try linkToNext(in: full.day(day, week: week), exercise: exercise, next: next, link: link,
                       full.program["draft"] == true ? stamp.draftEdit : stamp)
        if full.program["draft"] == true { try checkDraftBackup(stamp) }
    }

    // Only the ordered exercises visible in this day and week can participate.
    // Refuse a stale tap before allocating a superset ID or changing any row.
    func linkToNext(in training: TrainingDay, exercise: RecordKey, next: RecordKey,
                    link: Bool, _ stamp: TrainingWrite) throws {
        let day = training.exercises
        guard let i = day.firstIndex(where: { $0.id == exercise }), i + 1 < day.count,
              day[i + 1].id == next, Supersets.linked(day[i], day[i + 1]) != link
        else { throw StoreError.invalidRecord }
        for (key, group) in Supersets.linkToNext(day, at: i, link: link, ids: stamp.ids) {
            guard let row = day.first(where: { $0.id == key }) else { throw StoreError.invalidRecord }
            try revise(.exercises, row, stamp) { $0["supersetId"] = group.map(RecordValue.stringUnits) }
        }
    }

    public func setGoal(program id: RecordKey, plan: RecordKey, weight: Double?, reps: Int?,
                        future: Bool, _ stamp: TrainingWrite) throws {
        guard weight != nil || reps != nil else { throw StoreError.invalidRecord }
        var goal: RecordValue.Fields = [:]
        goal["weight"] = weight.map(RecordValue.numeric)
        goal["reps"] = reps.map { .integer(Int64($0)) }
        try setGoalOverride(program: id, plan: plan, values: goal, future: future, allowLogged: false,
                            metric: .weighted, stamp)
    }

    public func setGoal(program id: RecordKey, plan: RecordKey, reps: Double, future: Bool,
                        _ stamp: TrainingWrite) throws {
        try setGoalOverride(program: id, plan: plan, values: ["reps": .numeric(reps)], future: future,
                            allowLogged: false, metric: .repsOnly, stamp)
    }

    public func setGoal(program id: RecordKey, plan: RecordKey, seconds: Double, future: Bool,
                        _ stamp: TrainingWrite) throws {
        try setGoalOverride(program: id, plan: plan, values: ["time": .numeric(seconds)], future: future,
                            allowLogged: false, metric: .time, stamp)
    }

    public func clearGoal(program id: RecordKey, plan: RecordKey, metric: PhoneMetric, _ stamp: TrainingWrite) throws {
        guard metric != .interval else { throw WorkoutInputError.unsupportedMetric }
        try setGoalOverride(program: id, plan: plan, values: nil, future: false, allowLogged: false,
                            metric: metric, stamp)
    }

    // Explicit choices include clearing and reaffirming the same value.
    // The app editor continues to reject changes to completed sets.
    func setGoalOverride(program id: RecordKey, plan: RecordKey, values: RecordValue.Fields?,
                         future: Bool, allowLogged: Bool, metric: PhoneMetric? = nil, _ stamp: TrainingWrite) throws {
        let full = try editable(id)
        let progress = full.progress
        let stamp = full.program["draft"] == true ? stamp.draftEdit : stamp
        let logged = Set(progress.logs.map { $0["setPlanId"] })
        guard let row = progress.plans.first(where: { $0.id == plan }), allowLogged || !logged.contains(row["id"])
        else { throw StoreError.invalidRecord }
        if let metric { try progress.requireMetric(metric, for: row) }
        var goal = values
        goal?["propagate"] = .bool(future)
        func choose(_ plan: RecordValue, _ value: RecordValue?) throws {
            try retireBaseline(plan.id)
            if let rules = stamp.manualGoals {
                try write(.setPlans, rules.explicit(plan, choice: value, at: stamp.at))
            } else {
                try revise(.setPlans, plan, stamp) { $0["override"] = value }
            }
        }
        try choose(row, goal.map(RecordValue.object))
        if future && goal != nil {
            for later in progress.plans where later["exerciseId"] == row["exerciseId"]
                && later["setNumber"] == row["setNumber"] && (later["week"].int ?? 0) > (row["week"].int ?? 0)
                && later.has("override") && !logged.contains(later["id"]) {
                try choose(later, nil)
            }
        }
        try regenerate(id, stamp)
        if full.program["draft"] == true { try checkDraftBackup(stamp) }
    }

    /// Run explicitly inside goal-changing commands. Return prior rows for
    /// undo, including a marker for a slot which did not exist before.
    @discardableResult
    func regenerate(_ id: RecordKey, _ stamp: TrainingWrite, editingWeek: Int? = nil,
                    creatingFor: Set<RecordKey> = [], givingBack: Bool = false,
                    protectForeignSlots: Bool = false) throws -> [RecordValue] {
        // Logs, skips, exits and explicit edits can commit while waiting
        // for other pages. Only materialize the slots required to train
        // a newly added exercise or give sets back to a giver.
        let deferred = try deferRegeneration(id, editingWeek: editingWeek)
        if deferred && creatingFor.isEmpty { return [] }
        var loggedSlots: Set<RecordKey>?
        return try regenerate(id, stamp, editingWeek: editingWeek, asClient: false, loggedSlots: &loggedSlots,
                              createOnly: deferred ? creatingFor : nil, givingBack: deferred && givingBack,
                              protectForeignSlots: protectForeignSlots)
    }

    // Do not overwrite another row if the ID source collides. Bound retries
    // so a broken source cannot hold the writer indefinitely.
    private func insertFreshPlan(_ fields: RecordValue.Fields, _ stamp: TrainingWrite, asClient: Bool,
                                 avoiding referenced: Set<RecordKey> = []) throws -> RecordKey {
        if !asClient {
            let row = stamp.newRow(fields)
            guard !referenced.contains(row.id) else { throw StoreError.invalidRecord }
            try insert(.setPlans, row)
            return row.id
        }
        for _ in 0..<8 {
            try Task.checkCancellation()
            let row = stamp.newRow(fields)
            guard !referenced.contains(row.id), try record(.setPlans, key: row.id) == nil else { continue }
            try write(.setPlans, row)
            return row.id
        }
        throw StoreError.invalidRecord
    }

    // In a frozen week with gaps, the generator can remove an open set
    // above the count and immediately recreate the same numbered slot.
    // Keep the actual appended row (including a collision-safe ID) only
    // for that pair. A count reduction or swap still removes the slot.
    private func unchangedDrops(_ changes: Goals.Changes, plans: [RecordKey: RecordValue],
                                exercise: RecordValue, program: RecordKey) throws -> [Int: RecordKey] {
        guard !changes.remove.isEmpty, !changes.create.isEmpty, exercise.phoneMetric == .weighted,
              let workout = try session(), RecordKey(workout.programId) == program,
              exercise["dayId"].key == RecordKey(workout.dayId),
              let drops = workout.addedDrops, !drops.isEmpty else { return [:] }
        let numbers = Set(changes.create.compactMap { draft in
            draft["week"].int == workout.week ? draft["setNumber"].int : nil
        })
        var kept = [Int: RecordKey]()
        for id in changes.remove {
            guard let plan = plans[id], plan["week"].int == workout.week,
                  let number = plan["setNumber"].int, numbers.contains(number),
                  drops.contains(.init(plan)) else { continue }
            kept[number] = id
        }
        return kept
    }

    // A restore can regenerate many programs after all logs have landed.
    // Share the lazy reference set only for that fixed view of the logs.
    func regenerate(_ id: RecordKey, _ stamp: TrainingWrite, editingWeek: Int? = nil, asClient: Bool,
                    loggedSlots: inout Set<RecordKey>?, createOnly: Set<RecordKey>? = nil,
                    givingBack: Bool = false, protectForeignSlots: Bool = false,
                    willInsert: () throws -> Void = {}) throws -> [RecordValue] {
        let full = try trainingProgram(id, projectingReturns: false)
        let progress = full.progress
        // Moving the last open sets can briefly make this week look complete.
        // Keep it editable until the giver or replacement has its plans again.
        let current = min(progress.currentWeek, editingWeek ?? progress.weeks)
        let byID = Dictionary(uniqueKeysWithValues: full.allPlans.map { ($0.id, $0) })
        let moved = try movedSlots(id)
        var before = [RecordKey: RecordValue]()
        for ex in progress.exercises where createOnly?.contains(ex.id) != false {
            let changes = Goals.generate(
                exercise: ex, weeks: progress.weeks, plans: full.allPlans.filter { $0["exerciseId"].key == ex.id },
                logs: progress.logs.filter { $0["exerciseId"].key == ex.id },
                frozen: progress.frozenWeeks(for: ex.id, current: current), current: current)
            let kept = try unchangedDrops(changes, plans: byID, exercise: ex, program: id)
            for key in changes.remove where createOnly == nil && !moved.contains(key) && !kept.values.contains(key) {
                guard let row = byID[key] else { throw StoreError.invalidRecord }
                before[key] = row
                try revise(.setPlans, row, stamp) { $0["deletedAt"] = stamp.time }
            }
            for draft in changes.create {
                try Task.checkCancellation()
                guard let week = draft["week"].int, let number = draft["setNumber"].int,
                      var fields = draft.fields else { throw StoreError.invalidRecord }
                if let key = kept[number], byID[key]?["week"].int == week { continue }
                fields["programId"] = .stringUnits(id)
                fields["exerciseId"] = ex["id"]
                if stamp.manualGoals != nil, !draft.has("override") { fields["overrideAt"] = 0 }
                let slot = SlotID.plan(ex.id, week: week, set: number)
                if createOnly != nil, let editingWeek, editingWeek != week { continue }
                let old = try record(.setPlans, key: slot).map { try RecordValue(json: Data($0.payload.utf8)) }
                if givingBack {
                    // A pre-load swap may already have tombstoned this
                    // slot. Keep its identity usable for logs without
                    // publishing a competing plan or using staged goals.
                    if loggedSlots == nil { loggedSlots = try liveLogPlanIDs() }
                    if loggedSlots?.contains(slot) != true,
                       old == nil || (old?.has("deletedAt") == true && old?["programId"].key == id
                           && old?["exerciseId"].key == ex.id && old?["week"].int == week
                           && old?["setNumber"].int == number) {
                        let row = stamp.newRow(fields, id: slot)
                        try holdReturnedPlan(row, program: id)
                        continue
                    }
                }
                if createOnly != nil, try stagedRow(.setPlans, id: slot) != nil {
                    let fresh = try insertFreshPlan(fields, stamp, asClient: asClient)
                    before[fresh] = ["id": .stringUnits(fresh)]
                    continue
                }
                // An existing deletion marker without a parent is not an empty
                // slot. A client may only reuse a slot owned by this program.
                // Imported logs can also reference a plan missing from the
                // file. Extending a program must not adopt those actuals.
                var protected = false
                if let old {
                    let foreignSlot = (protectForeignSlots || full.program["draft"] == true) && (old["programId"].key != id
                        || old["exerciseId"].key != ex.id || old["week"].int != week || old["setNumber"].int != number)
                    protected = createOnly != nil || foreignSlot || (asClient && old["programId"].key != id)
                }
                if old != nil || protectForeignSlots {
                    if loggedSlots == nil { loggedSlots = try liveLogPlanIDs() }
                    if protected || loggedSlots?.contains(slot) == true {
                        try willInsert()
                        let fresh = try insertFreshPlan(fields, stamp, asClient: asClient, avoiding: loggedSlots ?? [])
                        before[fresh] = ["id": .stringUnits(fresh)]
                        continue
                    }
                }
                if old == nil { try willInsert() }
                let row = stamp.newRow(fields, id: slot, replacing: old)
                if old != nil { try retireBaseline(slot) }
                if before[slot] == nil { before[slot] = old ?? ["id": row["id"]] }
                try write(.setPlans, row)
            }
            for (key, goals) in changes.update where createOnly == nil {
                guard let row = byID[key] else { throw StoreError.invalidRecord }
                before[key] = row
                try revise(.setPlans, row, stamp) { fields in
                    for name in ["goalWeight", "goalReps", "goalTime"] { fields[name] = goals.fields?[name] }
                }
            }
        }
        return Array(before.values)
    }
}
