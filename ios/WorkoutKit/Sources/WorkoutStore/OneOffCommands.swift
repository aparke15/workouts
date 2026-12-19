import Foundation
import WorkoutDomain

extension StoreCommand {
    private func oneOffExercises(_ progress: ProgramProgress, day: RecordKey) -> [RecordValue] {
        progress.exercises.filter {
            $0["dayId"].key == day && !$0.has("replacedById") && $0.setCount(week: 1) > 0
        }.sorted { ($0["order"].number ?? 0) < ($1["order"].number ?? 0) }
    }

    public func pastOneOffs() throws -> [RecordValue] {
        let id = SlotID.oneOffs
        guard let row = try record(.programs, id: id.requireString()), row.deletedAt == nil else { return [] }
        let progress = try trainingProgram(id).progress
        let ended = try Dictionary(liveRows(.workouts, program: id).map { ($0["dayId"], $0["endedAt"]) },
                                   uniquingKeysWith: { _, last in last })
        let past = progress.days.compactMap { day -> RecordValue? in
            let source = oneOffExercises(progress, day: day.id)
            guard source.allSatisfy({ $0.phoneMetric != nil }) else { return nil }
            let names = source.map { $0["name"] }
            guard !names.isEmpty else { return nil }
            return ["dayId": day["id"], "name": day["name"], "exercises": .array(names),
                    "at": ended[day["id"]] ?? day["createdAt"]]
        }
        return Array(past.sorted { ($0["at"].number ?? 0) > ($1["at"].number ?? 0) }.prefix(5))
    }

    @discardableResult
    public func startOneOff(name: String, from: RecordKey? = nil, _ stamp: TrainingWrite) throws -> RecordKey {
        try makeOneOff(name: name, from: from, template: nil, weights: [:], stamp)
    }

    func makeOneOff(name: String, from: RecordKey?, template: BuiltinTemplate.Day?,
                    weights: [RecordKey: Double], _ stamp: TrainingWrite) throws -> RecordKey {
        guard try !hasStandaloneRun else { throw ProgramScheduleError.stale }
        guard try session() == nil else { throw StoreError.invalidRecord }
        let id = SlotID.oneOffs
        if let stored = try record(.programs, id: id.requireString()) {
            if stored.deletedAt != nil {
                let program = try RecordValue(json: Data(stored.payload.utf8))
                try revise(.programs, program, stamp) { $0["deletedAt"] = nil }
            }
        } else {
            try insert(.programs, stamp.newRow(["name": "one-off", "weeks": 1, "isTemplate": false,
                                                "notes": ""], id: id))
        }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let program = try editable(id)
        let progress = program.progress
        let prior = progress.days.first { $0.id == from }
        let day = try insertDay(in: program, name: title.isEmpty ? "workout" : title,
                                type: template.map { .string($0.type) } ?? prior?.fields?["type"],
                                notes: template?.notes.map(RecordValue.string) ?? prior?.fields?["notes"], stamp)
        if let template {
            var copies = Set<RecordKey>()
            for move in template.exercises(day: day, unit: try plateSettings().unit, weights: weights, stamp) {
                var fields = move.fields ?? [:]
                fields["programId"] = .stringUnits(id)
                let row = stamp.newRow(fields)
                try insert(.exercises, row)
                copies.insert(row.id)
            }
            try regenerate(id, stamp, creatingFor: copies)
        } else if let from {
            let source = oneOffExercises(progress, day: from)
            guard !source.isEmpty else { throw StoreError.invalidRecord }
            guard source.allSatisfy({ $0.phoneMetric != nil }) else { throw WorkoutInputError.unsupportedMetric }
            var groups = [RecordKey: RecordValue]()
            var copies = Set<RecordKey>()
            for (order, ex) in source.enumerated() {
                var copy: RecordValue.Fields = [
                    "programId": .stringUnits(id), "dayId": .stringUnits(day), "order": .integer(Int64(order)),
                    "activeFromWeek": 1, "weekSetCounts": [:], "defaultSets": .integer(Int64(ex.setCount(week: 1))),
                ]
                for key in ["name", "metric", "repRange", "progression", "restSeconds", "startWeight",
                            "timer", "perSide", "bar", "lastSet", "notes"] {
                    copy[key] = ex.fields?[key]
                }
                // A repeat copies even legacy load fields. Only weighted
                // exercises replace the saved starting load from actuals.
                if ex["metric"] == "weight_reps",
                   let weight = progress.logs.filter({
                       $0["exerciseId"] == ex["id"] && $0["done"] == true && $0["type"] != "warmup"
                   }).compactMap({ $0["actualWeight"].number }).max() {
                    copy["startWeight"] = .numeric(weight)
                }
                if let group = ex["supersetId"].key {
                    if groups[group] == nil { groups[group] = .string(stamp.ids.nextID()) }
                    copy["supersetId"] = groups[group]
                }
                let row = stamp.newRow(copy)
                try insert(.exercises, row)
                copies.insert(row.id)
            }
            try regenerate(id, stamp, creatingFor: copies)
        }
        let session = try WorkoutSession(programId: id.requireString(), dayId: day.requireString(),
                                         week: 1, startedAt: stamp.at, revision: version)
        try setActiveSession(JSONEncoder().encode(session))
        return day
    }

    @discardableResult
    public func addWorkoutExercise(_ target: WorkoutTarget, input: RecordValue, _ stamp: TrainingWrite) throws -> RecordKey {
        let session = try checkedSession(target)
        guard input.phoneMetric != nil else { throw WorkoutInputError.unsupportedMetric }
        let full = try workoutProgram(session)
        let id = full.program.id
        let result = try insertExercise(full.progress, program: id, day: RecordKey(session.dayId), input: input,
                                        week: session.week, onlyThisWeek: id != SlotID.oneOffs, stamp)
        try changedStructure(session, stamp, creatingFor: result)
        return result
    }

    public func linkOneOff(_ target: WorkoutTarget, exercise: RecordKey, next: RecordKey,
                           link: Bool, _ stamp: TrainingWrite) throws {
        let session = try checkedSession(target)
        let full = try workoutProgram(session)
        guard full.program.id == SlotID.oneOffs else { throw StoreError.invalidRecord }
        try linkToNext(in: session.day(in: full), exercise: exercise, next: next, link: link, stamp)
        try changedStructure(session, stamp)
    }
}
