import WorkoutDomain

public enum StartWeightEdit: Sendable {
    case clear
    case set(Double)
}

/// The finished program, source and complete review travel together.
/// An absent edit keeps the recommendation or the source's fallback.
public struct NextProgramReview: Sendable {
    let lineup: ProgramLineup
    let finished, source: RecordKey
    public let days, items: [RecordValue]

    public static func initialWeight(_ item: RecordValue) -> Double? {
        item["rec"]["weight"].number ?? item["exercise"]["startWeight"].number
    }

    func weights(applying edits: [RecordKey: StartWeightEdit]) throws -> [RecordKey: RecordValue] {
        var weights = [RecordKey: RecordValue]()
        for item in items {
            let id = item["exercise"].id
            let weight: Double?
            switch edits[id] {
            case .clear: weight = nil
            case .set(let value): weight = value
            case nil: weight = Self.initialWeight(item)
            }
            if let weight, !(0...Double(Limits.value)).contains(weight) { throw StoreError.invalidRecord }
            weights[id] = weight.map(RecordValue.numeric) ?? .null
        }
        guard edits.keys.allSatisfy({ weights[$0] != nil }) else { throw ProgramScheduleError.stale }
        return weights
    }
}

extension StoreCommand {
    private func checkReport(_ id: RecordKey, _ review: ProgramLineup) throws -> ProgramEntry {
        try checkSetup(review)
        guard space.owner == .anonymous, space.id == ShownSpace.local.id else { throw StoreError.wrongSpace }
        guard let entry = review.schedule.entry(id), try programSchedule() == review.schedule
        else { throw ProgramScheduleError.stale }
        return entry
    }

    public func programResults(_ id: RecordKey, reviewing review: ProgramLineup) throws -> ProgramResults {
        _ = try checkReport(id, review)
        return try ProgramResults(trainingProgram(id))
    }

    public func nextProgramReview(after id: RecordKey, from source: RecordKey,
                                  reviewing review: ProgramLineup) throws -> NextProgramReview {
        guard try checkReport(id, review).status == .ended else { throw ProgramScheduleError.invalidAction }
        let finished = try trainingProgram(id)
        let shape: TrainingProgram
        if source == id {
            shape = finished
        } else {
            guard let template = review.templates.first(where: { $0.id == source }),
                  try liveRows(.programs, program: source).first == template else { throw ProgramScheduleError.stale }
            shape = try trainingProgram(source)
        }
        let history = finished.progress
        let days = Set(history.days.map(\.id))
        // Web includes archived names in matching but loadProgram excludes
        // logs of deleted exercises. Replaced exercises are already live.
        let deleted = try programRows(.exercises, program: id, includeDeleted: true).filter {
            $0.has("deletedAt") && $0.has("name") && days.contains($0["dayId"].key ?? "")
        }
        let items = Recommendations.forProgram(days: shape.progress.days, source: shape.progress.exercises,
            finished: history.exercises + deleted, logs: history.logs, history: .nextDraft)
        return NextProgramReview(lineup: review, finished: id, source: source, days: shape.progress.days, items: items)
    }
}
