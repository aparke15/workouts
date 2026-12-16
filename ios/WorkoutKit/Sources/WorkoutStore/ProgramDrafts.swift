import Foundation
import WorkoutDomain

public enum DraftSource: Sendable, Equatable {
    case scratch(weeks: Int, type: ProgramType)
    case builtIn
    case template(RecordKey)

    public static let builtInName = "strength + cardio, 5 days"
}

extension StoreCommand {
    private func checkSetup(_ review: ProgramLineup) throws {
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
            id = try copyTemplate(builtIn(unit: plateSettings().unit), name: name, stamp)
        case .template(let key):
            guard let row = review.templates.first(where: { $0.id == key }),
                  try liveRows(.programs, program: key).first == row else { throw ProgramScheduleError.invalidAction }
            id = try copyTemplate(trainingProgram(key), name: name, stamp)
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

    // A saved template contributes its lasting structure and manual goals.
    // Never copy its state, history, temporary swaps or generated goals.
    private func copyTemplate(_ source: TrainingProgram, name: String, _ stamp: TrainingWrite) throws -> RecordKey {
        let full = source.progress
        let id = try createProgram(name: name, weeks: full.weeks, draft: true, stamp)
        var fields = source.program.fields ?? [:]
        fields["name"] = .string(name)
        fields["endedAt"] = nil
        fields["isTemplate"] = false
        fields["draft"] = true
        if fields["tags"]?.elements?.isEmpty == true { fields["tags"] = nil }
        try write(.programs, stamp.newRow(fields, id: id))
        var days = [RecordKey: RecordKey]()
        for day in full.days {
            var copy = day.fields ?? [:]
            copy["programId"] = .stringUnits(id)
            let row = stamp.newRow(copy)
            try insert(.days, row)
            days[day.id] = row.id
        }
        let overrides = Dictionary(grouping: full.plans.filter { $0["override"].fields != nil }) { $0["exerciseId"] }
        let swaps = Dictionary(grouping: full.exercises.filter { $0.has("swapOf") }) { $0["swapOf"] }
        var remaining = try checkBackupRowCounts()
        for ex in full.exercises where !ex.has("replacedById") && !ex.has("activeUntilWeek") {
            try Task.checkCancellation()
            guard let old = ex["dayId"].key, let day = days[old], var copy = ex.fields else { continue }
            copy["programId"] = .stringUnits(id)
            copy["dayId"] = .stringUnits(day)
            copy["activeFromWeek"] = 1
            var counts = ex["weekSetCounts"].fields ?? [:]
            for swap in swaps[ex["id"]] ?? [] {
                if let week = swap["activeFromWeek"].int { counts[String(week)] = nil }
            }
            copy["weekSetCounts"] = .object(counts)
            let row = stamp.newRow(copy)
            remaining -= 1 + (1...full.weeks).reduce(0) { $0 + row.setCount(week: $1) }
            guard remaining >= 0 else { throw PhoneBackupError.tooManyRows(.space) }
            try insert(.exercises, row)
            for goal in overrides[ex["id"]] ?? [] {
                guard let week = goal["week"].int, week <= full.weeks, let n = goal["setNumber"].int,
                      n <= row.setCount(week: week), var slot = goal.fields else { continue }
                slot["programId"] = .stringUnits(id)
                slot["exerciseId"] = row["id"]
                try insert(.setPlans, stamp.newRow(slot, id: SlotID.plan(row.id, week: week, set: n)))
            }
        }
        try regenerate(id, stamp)
        return id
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
