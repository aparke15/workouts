import Foundation
import WorkoutDomain
import WorkoutStore

extension SetChoice {
    var title: String {
        switch self {
        case .planned: "As planned"
        case .normal: "Normal"
        case .warmup: "Warm-up"
        case .drop: "Drop set"
        case .failure: "To failure"
        case .amrap: "AMRAP"
        }
    }

    var hint: String {
        switch self {
        case .planned, .normal: ""
        case .warmup: "Logged, but excluded from work totals and progression."
        case .drop: "Lighter, with no rest before it. Counts as work, without a goal check."
        case .failure: "Go as far as you can."
        case .amrap: "As many reps as possible. Goal reps are the minimum."
        }
    }

    static func named(_ type: String?) -> Self {
        type.flatMap(Self.init(rawValue:)) ?? .normal
    }
}

extension TrainingDay {
    func title(_ exercise: RecordValue) -> String {
        [labels[exercise.id], exercise["name"].text].compactMap { $0 }.joined(separator: " · ")
    }
}

extension RecordValue {
    var unit: String { self["progression"]["unit"].text ?? "" }
    var formatted: String { number?.formatted(.number.precision(.fractionLength(0...4))) ?? "–" }

    private var repsLabel: String {
        phoneMetric == .repsOnly && Equipment.perSide(of: self)["amount"] == true ? "reps / side" : "reps"
    }

    func duration(_ seconds: RecordValue) -> String {
        let side = Equipment.perSide(of: self)["amount"] == true ? " per side" : ""
        return "\(seconds.formatted) \(seconds.number == 1 ? "second" : "seconds")\(side)"
    }

    func summary(for exercise: RecordValue, type: String? = nil) -> String {
        if exercise.phoneMetric == .interval, let timer = IntervalTimer(exercise["timer"]) {
            return "Set \(self["setNumber"].formatted) · \(timer.describe(exercise["timer"]))"
        }
        let goal = Goals.effective(self)
        let manual = Goals.overridden(self) ? " · Manual" : ""
        if exercise.phoneMetric == .time {
            return "Set \(self["setNumber"].formatted) · \(exercise.duration(goal["time"]))\(manual)"
        }
        let reps = (goal["reps"].number == nil ? "?" : goal["reps"].formatted) + (type == "amrap" ? "+" : "")
        let values = exercise.phoneMetric == .weighted && goal["weight"].number != nil
            ? "\(goal["weight"].formatted) \(exercise.unit) × \(reps)" : "\(reps) \(exercise.repsLabel)"
        return "Set \(self["setNumber"].formatted) · \(values)\(manual)"
    }

    func plannedSummary(for exercise: RecordValue, in plans: [RecordValue]) -> String {
        let type = SetRules.plannedType(exercise, plan: self, plans: plans)
        return summary(for: exercise, type: type) + (type.map { " · " + SetChoice.named($0).title } ?? "")
    }

    var intervalResult: String {
        var parts = [String]()
        if has("actualRounds") { parts.append("\(self["actualRounds"].formatted) rounds") }
        if has("actualReps") { parts.append("\(self["actualReps"].formatted) reps") }
        if has("actualTime") { parts.append("\(self["actualTime"].formatted) seconds") }
        return parts.isEmpty ? "Done" : parts.joined(separator: " + ")
    }

    func actualSummary(for exercise: RecordValue) -> String {
        if exercise.phoneMetric == .interval { return intervalResult + " logged" }
        if exercise.phoneMetric == .time {
            return "\(exercise.duration(self["actualTime"])) logged"
        }
        let reps = self["actualReps"].formatted
        if exercise.phoneMetric == .weighted, self["actualWeight"].number != nil {
            return "\(self["actualWeight"].formatted) \(exercise.unit) × \(reps) logged"
        }
        return "\(reps) \(exercise.repsLabel) logged"
    }
}
