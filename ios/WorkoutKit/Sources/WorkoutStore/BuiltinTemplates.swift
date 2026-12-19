import Foundation
import WorkoutDomain

extension StoreCommand {
    /// Same scope and version as the destination picker. Don't silently use
    /// a different unit or transfer suggestions after a concurrent edit.
    public func templateRecommendations(for template: BuiltinTemplate, reviewing review: ProgramLineup) throws
        -> [RecordKey: RecordValue] {
        try checkSetup(review)
        try checkBackupReady()
        let lifts = template.lifts
        guard !lifts.isEmpty else { return [:] }
        let unit = try plateSettings().unit
        let programs = Set(try programRowsForLineup(.programs).map(\.id))
        var byLift = [RecordKey: [RecordValue]]()
        let required = Dictionary(uniqueKeysWithValues: lifts.map { ($0.id, Equipment.perSide(of: $0.move)["weight"] == true) })
        var keys = [RecordKey: RecordKey]()
        for exercise in try historyRows(.exercises) where exercise.phoneMetric == .weighted &&
            exercise["progression"]["unit"].text == unit {
            let key = BuiltinTemplate.liftKey(exercise)
            if required[key] == (Equipment.perSide(of: exercise)["weight"] == true) {
                keys[exercise.id] = key
            }
        }
        // Choose the winning log before filtering out skips. Archived
        // exercises still contribute, deleted programs and logs do not.
        let logs = try RepsHistory.completedLogs(historyRows(.setLogs), programs: programs)
        for log in logs where log.has("actualWeight") {
            if let exercise = log["exerciseId"].key, let key = keys[exercise] {
                byLift[key, default: []].append(log)
            }
        }
        var result = [RecordKey: RecordValue]()
        for lift in lifts {
            let own = byLift[lift.id] ?? []
            // Weeks are relative to one program. Each one-off has its own exercise.
            guard let last = own.max(by: { ($0["date"].number ?? 0) < ($1["date"].number ?? 0) }) else { continue }
            let field = last["programId"].key == SlotID.oneOffs ? "exerciseId" : "programId"
            let progression = BuiltinTemplate.progression(lift.move, unit: unit)
            result[lift.id] = Recommendations.startWeight(logs: own.filter { $0[field] == last[field] },
                range: RepRange(lift.move["repRange"].text ?? ""), increment: progression["increment"].number ?? 0)
        }
        return result
    }

    @discardableResult
    public func startWorkoutTemplate(_ id: String, reviewing review: ProgramLineup, _ stamp: TrainingWrite) throws -> RecordKey {
        guard let workout = BuiltinTemplate.workouts.first(where: { $0.id == id }),
              let day = workout.days.first else { throw StoreError.invalidRecord }
        let recommendations = try templateRecommendations(for: workout, reviewing: review)
        let weights = recommendations.compactMapValues { rec -> Double? in
            guard rec["kind"] == "bump" || rec["kind"] == "repeat" else { return nil }
            return rec["weight"].number
        }
        let result = try makeOneOff(name: day.name, from: nil, template: day, weights: weights, stamp)
        try checkDraftBackup(stamp)
        return result
    }

    func builtinProgram(_ id: String, weights: [RecordKey: Double], _ stamp: TrainingWrite) throws -> TrainingProgram {
        try checkBackupReady()
        guard let template = BuiltinTemplate.programs.first(where: { $0.id == id }), let weeks = template.weeks,
              Set(weights.keys).isSubset(of: Set(template.lifts.map(\.id))),
              weights.values.allSatisfy({ (0...Double(Limits.value)).contains($0) }) else {
            throw StoreError.invalidRecord
        }
        let unit = try plateSettings().unit
        var program: RecordValue.Fields = ["weeks": .integer(Int64(weeks)), "notes": ""]
        if template.type != .strength { program["type"] = .string(template.type.rawValue) }
        var days = [RecordValue](), exercises = [RecordValue]()
        for (index, day) in template.days.enumerated() {
            // Temporary IDs are replaced by copyStructure just as for a saved template.
            let key = RecordKey("day-\(index)")
            var fields: RecordValue.Fields = ["id": .stringUnits(key), "order": .integer(Int64(index)),
                "name": .string(day.name), "type": .string(day.type)]
            fields["notes"] = day.notes.map(RecordValue.string)
            days.append(.object(fields))
            exercises += day.exercises(day: key, unit: unit, weights: weights, stamp)
        }
        return TrainingProgram(program: .object(program), days: days, exercises: exercises, plans: [], logs: [])
    }
}

extension BuiltinTemplate.Day {
    func exercises(day: RecordKey, unit: String, weights: [RecordKey: Double], _ stamp: TrainingWrite) -> [RecordValue] {
        var result = [RecordValue]()
        for group in groups {
            let link: RecordValue? = group.count > 1 ? .string(stamp.ids.nextID()) : nil
            for move in group {
                var fields = move.fields ?? [:]
                fields["id"] = .string("\(day.string ?? "")-\(result.count)")
                fields["dayId"] = .stringUnits(day)
                fields["order"] = .integer(Int64(result.count))
                fields["weekSetCounts"] = [:]
                fields["activeFromWeek"] = 1
                fields["supersetWithNext"] = nil
                fields["supersetId"] = link
                fields["progression"] = BuiltinTemplate.progression(move, unit: unit)
                if move.phoneMetric == .weighted, let weight = weights[BuiltinTemplate.liftKey(move)], weight > 0 {
                    fields["startWeight"] = .numeric(weight)
                }
                result.append(.object(fields))
            }
        }
        return result
    }
}
