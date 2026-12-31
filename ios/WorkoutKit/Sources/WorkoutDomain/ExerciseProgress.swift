import Foundation

/// A chart and a record derive their values from the same session summary.
/// The extra count breaks ties for top sets and AMRAP rounds only.
public enum ExerciseMeasure: String, CaseIterable, Sendable {
    case top, estimatedMax, reps, time, rounds, volume

    public func value(in session: RepsHistory.Session) -> Double? {
        switch self {
        case .top: session.top?.weight
        case .estimatedMax: session.estimatedMax
        case .reps: session.mostReps
        case .time: session.longest
        case .rounds: session.mostRounds?.rounds
        case .volume: session.volume > 0 ? session.volume : nil
        }
    }

    public func extra(in session: RepsHistory.Session) -> Double? {
        switch self {
        case .top: session.top?.reps
        case .rounds: session.mostRounds?.extra
        default: nil
        }
    }
}

public struct ExercisePoint: Identifiable, Sendable {
    public let measure: ExerciseMeasure
    public let value: Double
    public let session: RepsHistory.Session
    /// Two programs, or even two exercises in a day, can share a timestamp.
    public var id: RecordKey { session.id }
    public var extra: Double? { measure.extra(in: session) }
}

extension RepsHistory {
    public static func activity(_ histories: [Self], at now: Int64, dates: LocalDates)
        -> (last: Double?, days: Int) {
        let since = Double(now) - 28 * 86_400_000
        var days = Set<String>()
        var latest: Double?
        for history in histories {
            for session in history.sessions {
                for log in session.logs where log["type"] != "warmup" {
                    guard let time = log["date"].number else { continue }
                    latest = max(time, latest ?? time)
                    if time >= since, let ms = Int64(exactly: time.rounded(.towardZero)) {
                        days.insert(dates.dayKey(ms))
                    }
                }
            }
        }
        return (latest, days.count)
    }

    /// Oldest first on the line. A missing measurement isn't a zero.
    public func points(_ measure: ExerciseMeasure) -> [ExercisePoint] {
        sessions.reversed().compactMap { session in
            measure.value(in: session).map { ExercisePoint(measure: measure, value: $0, session: session) }
        }
    }

    public var measures: [ExerciseMeasure] {
        let preferred: [ExerciseMeasure] = switch PhoneMetric(rawValue: metric) {
        case .time: [.time]
        case .repsOnly: [.reps]
        case .interval: [.rounds, .reps, .time]
        default: [.estimatedMax, .top, .volume, .reps]
        }
        // A renamed or repurposed lift can have older sessions logged a different way.
        let choices = mixed ? preferred + ExerciseMeasure.allCases.filter { !preferred.contains($0) } : preferred
        return choices.filter { measure in sessions.contains { measure.value(in: $0) != nil } }
    }

    public func record(_ measure: ExerciseMeasure) -> ExercisePoint? {
        var best: ExercisePoint?
        for session in sessions.reversed() {
            guard let value = measure.value(in: session) else { continue }
            // Equal performances retain the date the record was first earned.
            if let best, (value, measure.extra(in: session) ?? 0) <= (best.value, best.extra ?? 0) { continue }
            best = ExercisePoint(measure: measure, value: value, session: session)
        }
        return best
    }

    public var records: [ExercisePoint] {
        ExerciseMeasure.allCases.compactMap { measure in
            // Longer intervals aren't necessarily better. Duration is still charted.
            measure == .time && metric == "interval" ? nil : record(measure)
        }
    }

    /// Only compare an actual with records of the same kind already earned
    /// on earlier days. In particular, AMRAP extra reps are not a reps PR. Nor are more reps of a
    /// jump or throw, or the 1RM estimated from them: they're done for quality.
    public func achievements(for log: RecordValue, exercise: RecordValue) -> [ExerciseMeasure] {
        guard log["done"] == true, !log.has("deletedAt"), log["type"] != "warmup" else { return [] }
        let reps = log["actualReps"].number ?? 0
        let jump = exercise["name"].text.flatMap(ExerciseLibrary.builtIn.find)?.plyometric != nil
        func beats(_ kind: ExerciseMeasure, _ value: Double?) -> Bool {
            guard let value, let previous = record(kind) else { return false }
            return value > previous.value
        }
        switch exercise.phoneMetric {
        case .weighted:
            guard let weight = log["actualWeight"].number, let from = exercise["progression"]["unit"].text else { return [] }
            let load = Load(weight: Self.converted(weight, from: from, to: unit), reps: reps)
            var result = [ExerciseMeasure]()
            if beats(.top, load.weight) { result.append(.top) }
            if !jump, beats(.estimatedMax, load.estimatedMax) { result.append(.estimatedMax) }
            return result
        case .repsOnly: return !jump && beats(.reps, reps) ? [.reps] : []
        case .time: return beats(.time, log["actualTime"].number) ? [.time] : []
        case .interval:
            guard let rounds = log["actualRounds"].number else { return beats(.reps, reps) ? [.reps] : [] }
            guard let previous = record(.rounds) else { return [] }
            return (rounds, reps) > (previous.value, previous.extra ?? 0) ? [.rounds] : []
        case nil: return []
        }
    }

    /// Search the displayed name and its library key. Related exercises
    /// (unlike explicit aliases) must never lend each other their records.
    public static func search(_ histories: [Self], query: String, metric: PhoneMetric? = nil,
                              since: Double? = nil) -> [Self] {
        let q = ExerciseLibrary.key(query)
        let alias = q.isEmpty ? nil : ExerciseLibrary.builtIn.find(q)
        let aliasKey = alias.map { RecordKey(ExerciseLibrary.key($0.name)) }
        let result = histories.compactMap { history -> Self? in
            guard q.isEmpty || ExerciseLibrary.key(history.name).contains(q)
                    || history.id.string?.contains(q) == true
                    || (aliasKey == history.id && history.sessions.contains { $0.metric == alias?.metric })
            else { return nil }
            guard metric != nil || since != nil else { return history }
            let rows = history.sessions.filter { session in
                (metric == nil || metric?.rawValue == session.metric) && (since.map { session.date >= $0 } ?? true)
            }
            guard !rows.isEmpty else { return nil }
            return Self(id: history.id, name: history.name, unit: history.unit,
                        metric: metric?.rawValue ?? history.metric, sessions: rows,
                        includesRepsOnly: rows.contains { $0.metric == "reps_only" },
                        mixed: metric == nil && history.mixed)
        }
        // The input already has the library's recency order. Only a metric
        // filter can hide the newest session while keeping an older one.
        guard metric != nil else { return result }
        return result.sorted { ($0.sessions[0].date, $0.id) > ($1.sessions[0].date, $1.id) }
    }
}
