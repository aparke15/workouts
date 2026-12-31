import Foundation
import WorkoutDomain
import WorkoutStore

extension ExerciseMeasure {
    var label: String {
        switch self {
        case .estimatedMax: "Est. 1RM"
        case .top: "Top set"
        case .volume: "Volume"
        case .reps: "Most reps"
        case .time: "Longest"
        case .rounds: "Rounds"
        }
    }

    var recordLabel: String {
        switch self {
        case .top: "Heaviest"
        case .estimatedMax: "Best estimated 1RM"
        case .rounds: "Most rounds"
        case .volume: "Most volume"
        default: label
        }
    }
}

enum HistoryText {
    static func metric(_ metric: String) -> String {
        switch PhoneMetric(rawValue: metric) {
        case .weighted: "Weight and reps"
        case .repsOnly: "Reps only"
        case .time: "Timed"
        case .interval: "Interval"
        case nil: "Other"
        }
    }

    static func sessionCount(_ count: Int) -> String {
        "\(count) session\(count == 1 ? "" : "s")"
    }

    static func date(_ ms: Double, zone: TimeZone, year: Bool = true) -> String {
        var format = Date.FormatStyle().month(.abbreviated).day()
        if year { format = format.year() }
        format.timeZone = zone
        return Date(timeIntervalSince1970: ms / 1000).formatted(format)
    }

    static func number(_ value: Double) -> String { RecordValue.numeric(value).formatted }

    private static func amount(_ count: Double, _ noun: String) -> String {
        "\(number(count)) \(noun)\(count == 1 ? "" : "s")"
    }

    static func value(_ point: ExercisePoint, unit: String) -> String {
        let amountSide = point.session.perSide ? " per side" : ""
        let loadUnit = unit + (point.session.weightPerSide ? " per side" : "")
        switch point.measure {
        case .top:
            return "\(number(point.value)) \(loadUnit) × \(number(point.extra ?? 0))\(amountSide)"
        case .estimatedMax, .volume:
            return "\(number(point.value.rounded())) \(loadUnit)"
        case .reps:
            return amount(point.value, "rep") + amountSide
        case .time:
            return amount(point.value, "second") + amountSide
        case .rounds:
            return amount(point.value, "round") + (point.extra.map { " + " + amount($0, "rep") } ?? "")
        }
    }

    static func highlight(_ history: RepsHistory) -> String? {
        let order: [ExerciseMeasure] = switch PhoneMetric(rawValue: history.metric) {
        case .weighted: [.top, .reps]
        case .repsOnly: [.reps]
        case .time: [.time]
        default: [.rounds, .reps, .time]
        }
        for kind in order {
            if let point = history.record(kind) {
                return (kind == .top ? "Top · " : "Best · ") + value(point, unit: history.unit)
            }
        }
        return nil
    }

    /// "Last · 40 kg × 8 · Dec 3 · Best 45 kg × 6": one line for a name done
    /// before (web `noteText`).
    static func note(_ history: RepsHistory, zone: TimeZone = .current) -> String? {
        guard let last = history.sessions.first else { return nil }
        var text = latest(last, unit: history.unit) + " · " + date(last.date, zone: zone, year: false)
        if history.metric == "weight_reps", let best = history.record(.top),
           best.value != last.top?.weight || best.extra != last.top?.reps {
            text += " · Best \(value(best, unit: history.unit))"
        }
        return text
    }

    static func latest(_ session: RepsHistory.Session, unit: String) -> String {
        if session.workCount == 0 { return "Warm-ups only" }
        let side = session.perSide ? " per side" : ""
        if let top = session.top {
            let weight = number(top.weight) + " " + unit + (session.weightPerSide ? " per side" : "")
            return "Last · \(weight) × \(number(top.reps))\(side)"
        }
        if let rounds = session.mostRounds {
            return "Last · " + amount(rounds.rounds, "round") + (rounds.extra.map { " + " + amount($0, "rep") } ?? "")
        }
        if let reps = session.mostReps { return "Last · " + amount(reps, "rep") + side }
        if let seconds = session.longest { return "Last · " + amount(seconds, "second") + side }
        return "Last · " + amount(Double(session.workCount), "set")
    }

    /// Raw session rows keep the actual unit entered. The chart and records
    /// use the common unit shown on the latest exercise for comparability.
    static func result(_ log: RecordValue, session: RepsHistory.Session) -> String {
        let side = session.perSide ? " per side" : ""
        let type = log["type"].text.map { " · " + SetChoice.named($0).title } ?? ""
        if session.metric == "interval" { return log.intervalResult + type }
        if session.metric == "time" {
            return (log["actualTime"].number.map { amount($0, "second") + side } ?? "Done") + type
        }
        let reps = log["actualReps"].number.map { amount($0, "rep") + side } ?? "Done"
        guard session.metric == "weight_reps", let weight = log["actualWeight"].number else { return reps + type }
        let suffix = session.weightPerSide ? " per side" : ""
        return "\(number(weight)) \(session.sourceUnit)\(suffix) × \(reps)\(type)"
    }
}
