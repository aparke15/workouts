import Foundation
import WorkoutDomain

public enum DraftSource: Sendable, Equatable {
    case scratch(weeks: Int, type: ProgramType)
    case builtIn
    case template(RecordKey)

    public static let builtInName = "strength + cardio, 5 days"
}

private enum CopyDestination { case draft, inactive, template }

extension StoreCommand {
    func checkSetup(_ review: ProgramLineup) throws {
        try checkLineup(review)
        guard try !hasStandaloneRun else { throw ProgramScheduleError.stale }
        try checkRestoreReady()
    }

    // Copying or extending a template can produce thousands of slots.
    // Reuse the actual file rules, including future timestamps and byte limits.
    func checkDraftBackup(_ stamp: TrainingWrite) throws {
        if space.owner == .anonymous { _ = try checkedPhoneBackup(at: stamp.at) }
        try Task.checkCancellation()
    }

    // A malformed backup must not let a draft action hide training, activate
    // an old state or change a template. Never trust the editor's ID alone.
    @discardableResult
    public func checkDraft(_ id: RecordKey, reviewing review: ProgramLineup) throws -> RecordValue {
        try checkSetup(review)
        guard let row = review.drafts.first(where: { $0.id == id }),
              try liveRows(.programs, program: id).first == row, !row.has("endedAt")
        else { throw ProgramScheduleError.invalidAction }
        for kind: RecordKind in [.programStates, .workouts, .setLogs, .exerciseNotes, .noteReplies] {
            guard try liveRows(kind, program: id).isEmpty else { throw ProgramScheduleError.invalidAction }
        }
        return row
    }

    public func beginDraft(name: String, from source: DraftSource, reviewing review: ProgramLineup,
                           _ stamp: TrainingWrite) throws -> RecordKey {
        try checkSetup(review)
        let name = try draftName(name)
        let id: RecordKey
        switch source {
        case .scratch(let weeks, let type):
            guard (1...Limits.weeks).contains(weeks) else { throw ProgramScheduleError.invalidAction }
            id = try createProgram(name: name, weeks: weeks, type: type, draft: true, stamp)
        case .builtIn:
            id = try copyStructure(builtIn(unit: plateSettings().unit), name: RecordKey(name), into: .draft, stamp)
        case .template(let key):
            guard let row = review.templates.first(where: { $0.id == key }),
                  try liveRows(.programs, program: key).first == row else { throw ProgramScheduleError.invalidAction }
            id = try copyStructure(trainingProgram(key), name: RecordKey(name), into: .draft, stamp)
        }
        try checkDraftBackup(stamp)
        return id
    }

    private func draftName(_ name: String) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf16.count <= Limits.name else { throw ProgramScheduleError.invalidAction }
        return clean
    }

    public func renameDraft(_ id: RecordKey, to name: String, reviewing review: ProgramLineup,
                            _ stamp: TrainingWrite) throws {
        let row = try checkDraft(id, reviewing: review)
        let title = try draftName(name)
        try revise(.programs, row, stamp.draftEdit) { $0["name"] = .string(title) }
        try checkDraftBackup(stamp)
    }

    public func resizeDraft(_ id: RecordKey, adding: Bool, reviewing review: ProgramLineup,
                            _ stamp: TrainingWrite) throws {
        let row = try checkDraft(id, reviewing: review)
        guard let weeks = row["weeks"].int else { throw ProgramScheduleError.invalidAction }
        let stamp = stamp.draftEdit
        let length = weeks + (adding ? 1 : -1)
        guard (1...Limits.weeks).contains(length) else { throw ProgramScheduleError.invalidAction }
        if adding {
            for ex in try trainingProgram(id).progress.exercises {
                guard var counts = ex["weekSetCounts"].fields, let count = counts[String(weeks)] else { continue }
                counts[String(length)] = count
                try revise(.exercises, ex, stamp) { $0["weekSetCounts"] = .object(counts) }
            }
        }
        try revise(.programs, row, stamp) { $0["weeks"] = .integer(Int64(length)) }
        try regenerate(id, stamp)
        try checkDraftBackup(stamp)
    }

    public func discardDraft(_ id: RecordKey, reviewing review: ProgramLineup, confirmed: Bool,
                             _ stamp: TrainingWrite) throws {
        let row = try checkDraft(id, reviewing: review)
        guard confirmed else { throw ProgramScheduleError.needsConfirmation }
        try revise(.programs, row, stamp.draftEdit) { $0["deletedAt"] = stamp.time }
        try checkDraftBackup(stamp)
    }

    public func finishDraft(_ id: RecordKey, makeActive: Bool, reviewing review: ProgramLineup,
                            confirmed: Bool = false, _ stamp: TrainingWrite) throws {
        let row = try checkDraft(id, reviewing: review)
        guard review.schedule == (try programSchedule()) else { throw ProgramScheduleError.stale }
        let type = row["type"].text.flatMap(ProgramType.init) ?? .strength
        if makeActive && !confirmed && review.schedule.current(type) != nil {
            throw ProgramScheduleError.needsConfirmation
        }
        let stamp = stamp.draftEdit
        try revise(.programs, row, stamp) { $0["draft"] = nil }
        if makeActive {
            try changeProgram(id, action: .makeCurrent, reviewing: programLineup(), confirmed: confirmed, stamp)
        }
        try checkDraftBackup(stamp)
    }

    /// Copy a reviewed lineup entry in the offline personal space. Both
    /// destinations start without state. Activation is a separate action.
    public func copyProgram(_ source: RecordKey, name: String, asTemplate: Bool,
                            reviewing review: ProgramLineup, _ stamp: TrainingWrite) throws -> RecordKey {
        try checkSetup(review)
        guard space.owner == .anonymous, space.id == ShownSpace.local.id else {
            throw PhoneBackupError.unsupportedDestination
        }
        guard review.schedule.entry(source) != nil, review.schedule == (try programSchedule()) else {
            throw ProgramScheduleError.invalidAction
        }
        guard let title = ProgramCopyName(name) else { throw ProgramScheduleError.invalidAction }
        let id = try copyStructure(trainingProgram(source), name: title.stored,
                                   into: asTemplate ? .template : .inactive, stamp)
        try checkDraftBackup(stamp)
        return id
    }

    public func beginNextProgram(_ review: NextProgramReview, name: String,
                                 edits: [RecordKey: StartWeightEdit], _ stamp: TrainingWrite) throws -> RecordKey {
        let fresh = try nextProgramReview(after: review.finished, from: review.source, reviewing: review.lineup)
        guard review.items == fresh.items, review.days == fresh.days else { throw ProgramScheduleError.stale }
        guard let title = ProgramCopyName(name) else { throw ProgramScheduleError.invalidAction }
        let weights = try fresh.weights(applying: edits)
        let id = try copyStructure(trainingProgram(review.source), name: title.stored, into: .draft,
                                   startWeights: weights, stamp)
        try checkDraftBackup(stamp)
        return id
    }

    // Like web copyProgram, keep lasting structure and manual goals only.
    // Every source, including saved and built-in templates, uses this path.
    private func copyStructure(_ source: TrainingProgram, name: RecordKey, into destination: CopyDestination,
                               startWeights: [RecordKey: RecordValue]? = nil, _ stamp: TrainingWrite) throws -> RecordKey {
        let full = source.progress
        var fields = source.program.fields ?? [:]
        fields["name"] = .stringUnits(name)
        fields["endedAt"] = nil
        fields["deletedAt"] = nil
        fields["isTemplate"] = .bool(destination == .template)
        fields["draft"] = destination == .draft ? true : nil
        if fields["tags"]?.elements?.isEmpty == true { fields["tags"] = nil }
        let id = try insertProgram(stamp.newRow(fields))
        var days = [RecordKey: RecordKey]()
        for day in full.days {
            try Task.checkCancellation()
            var copy = day.fields ?? [:]
            copy["programId"] = .stringUnits(id)
            let row = stamp.newRow(copy)
            try insert(.days, row)
            days[day.id] = row.id
        }
        // A next program always starts a new progression. Even an empty
        // weight map drops every manual goal, including timed and reps goals.
        let manual = startWeights == nil ? full.plans.filter { $0["override"].fields != nil } : []
        let overrides = Dictionary(grouping: manual) { $0["exerciseId"] }
        let swaps = Dictionary(grouping: full.exercises.filter { $0.has("swapOf") }) { $0["swapOf"] }
        var remaining = try checkBackupRowCounts()
        let referenced = try liveLogPlanIDs()
        for ex in full.exercises where !ex.has("replacedById") && !ex.has("activeUntilWeek") {
            try Task.checkCancellation()
            guard let old = ex["dayId"].key, let day = days[old], var copy = ex.fields else { continue }
            copy["programId"] = .stringUnits(id)
            copy["dayId"] = .stringUnits(day)
            copy["activeFromWeek"] = 1
            if let weight = startWeights?[ex.id] {
                copy["startWeight"] = weight == .null ? nil : weight
            }
            // Web compares Number(key) so a legacy "02" is also week 2.
            let given = Set((swaps[ex["id"]] ?? []).compactMap { $0["activeFromWeek"].number })
            let counts = (ex["weekSetCounts"].fields ?? [:]).filter { key, _ in
                guard let text = key.string, let week = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
                else { return true }
                return !given.contains(week)
            }
            copy["weekSetCounts"] = .object(counts)
            let row = stamp.newRow(copy)
            remaining -= 1 + (1...full.weeks).reduce(0) { $0 + row.setCount(week: $1) }
            guard remaining >= 0 else { throw PhoneBackupError.tooManyRows(.space) }
            try insert(.exercises, row)
            try insertCopyPlans(for: row, weeks: full.weeks, overrides: overrides[ex["id"]] ?? [],
                                referenced: referenced, stamp)
        }
        return id
    }

    // Plan from week one without source logs or frozen weeks. Insert only:
    // an ID collision must never revive or overwrite an existing plan, or
    // attach an unrelated log to a new slot.
    private func insertCopyPlans(for exercise: RecordValue, weeks: Int, overrides: [RecordValue],
                                 referenced: Set<RecordKey>, _ stamp: TrainingWrite) throws {
        func slot(_ plan: RecordValue) throws -> RecordValue {
            guard let week = plan["week"].int, let n = plan["setNumber"].int, var fields = plan.fields
            else { throw StoreError.invalidRecord }
            fields["programId"] = exercise["programId"]
            fields["exerciseId"] = exercise["id"]
            return stamp.newRow(fields, id: SlotID.plan(exercise.id, week: week, set: n))
        }
        let manual = try overrides.map(slot)
        // Distinct source IDs can collapse onto one deterministic slot.
        // Generator cleanup would then remove both manual goals by ID.
        guard Set(manual.map(\.id)).count == manual.count else { throw StoreError.invalidRecord }
        let changes = Goals.generate(exercise: exercise, weeks: weeks, plans: manual,
                                     logs: [], frozen: [], current: 1)
        let removed = Set(changes.remove)
        let updated = Dictionary(uniqueKeysWithValues: changes.update.map { ($0.id, $0.goals) })
        for plan in manual where !removed.contains(plan.id) {
            try Task.checkCancellation()
            guard var fields = plan.fields, !referenced.contains(plan.id) else { throw StoreError.invalidRecord }
            if let goals = updated[plan.id] {
                for key in ["goalWeight", "goalReps", "goalTime"] { fields[key] = goals.fields?[key] }
            }
            try insert(.setPlans, .object(fields))
        }
        for generated in changes.create {
            try Task.checkCancellation()
            let plan = try slot(generated)
            guard !referenced.contains(plan.id) else { throw StoreError.invalidRecord }
            try insert(.setPlans, plan)
        }
    }
}

// Built-in templates live only in code. Give the source temporary IDs so
// built-in and saved templates share exactly the same copy and planning path.
private func builtIn(unit: String) -> TrainingProgram {
    var days = [RecordValue](), exercises = [RecordValue]()
    func lift(_ name: String, _ range: String = "8-12") -> RecordValue {
        PhoneMetric.weighted.exerciseInput(name: name, sets: 3, range: range, restSeconds: 90,
            unit: unit, increment: nil, progression: "double_progression", startWeight: nil,
            repsPerSide: nil, lastSet: "", notes: "")
    }
    func timed(_ name: String, _ range: String, sets: Int = 4, rest: Int64 = 60) -> RecordValue {
        PhoneMetric.time.exerciseInput(name: name, sets: sets, range: range, restSeconds: rest,
            unit: unit, increment: 0, progression: "none", startWeight: nil,
            repsPerSide: nil, lastSet: "", notes: "")
    }
    func day(_ name: String, _ values: [RecordValue], cardio notes: String? = nil) {
        var row: RecordValue.Fields = ["id": .string(name), "name": .string(name),
            "order": .integer(Int64(days.count)), "type": notes == nil ? "strength" : "cardio"]
        row["notes"] = notes.map(RecordValue.string)
        days.append(.object(row))
        for (index, value) in values.enumerated() {
            var ex = value.fields ?? [:]
            ex["dayId"] = .string(name)
            ex["id"] = .string("\(name)-\(index)")
            ex["order"] = .integer(Int64(index))
            exercises.append(.object(ex))
        }
    }
    day("strength a", [lift("dumbbell back squat"), lift("overhead press"), lift("romanian deadlift"),
        lift("lat pulldown", "10-15"), timed("plank", "30s-45s"),
        PhoneMetric.repsOnly.exerciseInput(name: "glute hyperextension", sets: 3, range: "12-20", restSeconds: 60,
            unit: unit, increment: 0, progression: "none", startWeight: nil, repsPerSide: nil, lastSet: "", notes: "")])
    day("cardio a", [timed("cardio of your choice", "20m-45m", sets: 1, rest: 0)],
        cardio: "any steady cardio: a walk, hike, run, ride or class.")
    day("strength b", [lift("bench press"), lift("hip thrust"), lift("pull-up negatives"),
        lift("abduction machine", "10-15"), lift("seated cable row"), timed("hollow body hold", "20s-30s")])
    day("cardio b", ["jumping jacks", "crunches", "bodyweight squats", "high-plank shoulder taps",
        "mountain climbers", "russian twists", "jump squats", "dumbbell thrusters", "jump rope", "high knees"]
        .map { timed($0, "45s", rest: 15) },
        cardio: "circuit: 45 seconds on, 15 off, through all ten moves. 4 rounds.")
    day("strength c", [lift("deadlift"), lift("dumbbell row", "10-15"), lift("goblet squat"),
        lift("face pull", "10-15"), lift("hammer curl", "8-12"), lift("adduction machine", "8-12")])
    return TrainingProgram(program: ["weeks": 6, "notes": ""], days: days, exercises: exercises, plans: [], logs: [])
}
