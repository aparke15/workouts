import Foundation

// Rules for correcting finished training and changing an exercise after it
// was planned. Store commands bind these to reviewed rows (#121 item 3).

/// A set count change applies to one week, or to that week and every later week.
public enum SetScope: String, Sendable, CaseIterable {
    case week, future
}

public enum SetCounts {
    /// Web `repo.changeSetCount`. Clamp each affected week to 0...Limits.sets, then
    /// drop every entry equal to the default count, including untouched weeks.
    public static func changed(_ exercise: RecordValue, week: Int, delta: Int, scope: SetScope,
                               weeks: Int) -> RecordValue {
        var counts = exercise["weekSetCounts"].fields ?? [:]
        let last = scope == .week ? min(week, weeks) : weeks
        if week >= 1, week <= last {
            for w in week...last {
                let next = min(Limits.sets, max(0, exercise.setCount(week: w) + delta))
                counts[RecordKey(String(w))] = .integer(Int64(next))
            }
        }
        let fallback = exercise["defaultSets"].number
        for (key, value) in counts where fallback != nil && value.number == fallback {
            counts[key] = nil
        }
        return .object(counts)
    }
}

/// The actuals of a completed set, as the phone can enter them.
public enum SetCorrection: Sendable, Equatable {
    case weighted(weight: Double, reps: Int)
    case repsOnly(Double)
    case time(Double)
    case interval(IntervalActual)

    public var metric: PhoneMetric {
        switch self {
        case .weighted: .weighted
        case .repsOnly: .repsOnly
        case .time: .time
        case .interval: .interval
        }
    }

    /// Same bounds as logging and backup validation.
    public var isValid: Bool {
        let limit = Double(Limits.value)
        switch self {
        case .weighted(let weight, let reps):
            return weight.isFinite && weight >= 0 && weight <= limit && reps >= 0 && reps <= Limits.value
        case .repsOnly(let value), .time(let value):
            return value.isFinite && value >= 0 && value <= limit
        case .interval(let actual): return actual.validAmounts
        }
    }

    public var fields: RecordValue.Fields {
        switch self {
        case .weighted(let weight, let reps): ["actualWeight": .numeric(weight), "actualReps": .integer(Int64(reps))]
        case .repsOnly(let reps): ["actualReps": .numeric(reps)]
        case .time(let seconds): ["actualTime": .numeric(seconds)]
        case .interval(let actual): actual.fields
        }
    }

    static let actualKeys: [RecordKey] = ["actualWeight", "actualReps", "actualTime", "actualRounds"]

    /// The stored actuals of a log, when they fit the metric. A skip has none.
    public init?(log: RecordValue, metric: PhoneMetric, timer: IntervalTimer? = nil) {
        switch metric {
        case .weighted:
            guard let weight = log["actualWeight"].number, let reps = log["actualReps"].int else { return nil }
            self = .weighted(weight: weight, reps: reps)
        case .repsOnly:
            guard let reps = log["actualReps"].number else { return nil }
            self = .repsOnly(reps)
        case .time:
            guard let seconds = log["actualTime"].number else { return nil }
            self = .time(seconds)
        case .interval:
            guard let timer else { return nil }
            // A historical AMRAP may omit zero extra reps.
            let reps = log["actualReps"].number ?? (timer.resultKind == "amrap" ? 0 : nil)
            guard let actual = IntervalActual(timer: timer, rounds: log["actualRounds"].number,
                                              reps: reps, seconds: log["actualTime"].number) else { return nil }
            self = .interval(actual)
        }
    }

    /// Web `repo.logSet` over an existing log. Every actual and the type are
    /// rewritten together, a skip becomes done and the log keeps its date and ID.
    public static func corrected(_ log: RecordValue, with actual: SetCorrection, type: String?) -> RecordValue.Fields? {
        guard var fields = log.fields else { return nil }
        for key in actualKeys { fields[key] = nil }
        fields.merge(actual.fields) { _, new in new }
        fields["type"] = type.map(RecordValue.string)
        fields["done"] = .bool(true)
        return fields
    }
}

public enum PerSideChoice {
    /// The explicit choice stored on an exercise. Weight applies only to weighted
    /// exercises. A timer has no sides.
    public static func stored(metric: String, weight: Bool, amount: Bool) -> RecordValue? {
        switch metric {
        case "weight_reps": RecordValue.object(["weight": .bool(weight), "amount": .bool(amount)])
        case "reps_only", "time": RecordValue.object(["amount": .bool(amount)])
        default: nil
        }
    }

    /// Until someone chooses, the sides come from a guess based on the name.
    public static func isGuessed(_ exercise: RecordValue) -> Bool { exercise["perSide"] == .null }
}

/// Web `notes.earlierNote`: the last note on the same exercise, or the same
/// history key in another live program. Never this week or a later week of it.
public struct EarlierNote: Sendable, Equatable {
    public let text: String
    public let week: Int
    public let at: Double
    /// Set only for a note from another program.
    public let programName: String?

    public static func find(exercise: RecordValue, week: Int, exercises: [RecordValue], notes: [RecordValue],
                            programs: [RecordValue]) -> EarlierNote? {
        guard let name = exercise["name"].text else { return nil }
        let key = RepsHistory.key(name, metric: exercise["metric"].text ?? "")
        let same = Set(exercises.compactMap { row -> RecordKey? in
            guard let other = row["name"].text,
                  RepsHistory.key(other, metric: row["metric"].text ?? "") == key else { return nil }
            return row.id
        })
        var byProgram = [RecordKey: RecordValue]()
        for row in programs where byProgram[row.id] == nil { byProgram[row.id] = row }
        let candidates = notes.filter { note in
            guard note["deletedAt"] == .null, let text = note["text"].text, !webTrimmed(text).isEmpty,
                  let owner = note["exerciseId"].key, same.contains(owner) else { return false }
            if owner == exercise.id, (note["week"].int ?? 0) >= week { return false }
            guard let program = note["programId"].key.flatMap({ byProgram[$0] }) else { return false }
            return program["deletedAt"] == .null
        }
        // Newest edit first, then the later week. Keep the first of equal rows.
        var best: RecordValue?
        for note in candidates {
            guard let current = best else { best = note; continue }
            let a = note["updatedAt"].number ?? 0, b = current["updatedAt"].number ?? 0
            if a > b || (a == b && (note["week"].int ?? 0) > (current["week"].int ?? 0)) { best = note }
        }
        guard let last = best, let text = last["text"].text else { return nil }
        let program = last["programId"].key.flatMap { byProgram[$0] }
        return EarlierNote(text: text, week: last["week"].int ?? 0, at: last["updatedAt"].number ?? 0,
                           programName: last["programId"] == exercise["programId"] ? nil : program?["name"].text)
    }
}

/// Web `history.quickFills`: the newest result and the best result if it differs.
public struct HistoryFill: Sendable, Equatable {
    public enum Kind: String, Sendable { case last, best }
    public let kind: Kind
    public let weight: Double?
    public let reps: Double?
    public let time: Double?
    /// The conventions the source session was logged with. A total load must
    /// never fill a per-side set silently, or the reverse.
    public let weightPerSide: Bool
    public let repsPerSide: Bool

    public init(kind: Kind, weight: Double?, reps: Double?, time: Double?, weightPerSide: Bool = false,
                repsPerSide: Bool = false) {
        self.kind = kind
        self.weight = weight
        self.reps = reps
        self.time = time
        self.weightPerSide = weightPerSide
        self.repsPerSide = repsPerSide
    }

    init(_ kind: Kind, weight: Double? = nil, reps: Double? = nil, time: Double? = nil,
         from session: RepsHistory.Session) {
        self.init(kind: kind, weight: weight, reps: reps, time: time, weightPerSide: session.weightPerSide,
                  repsPerSide: session.perSide)
    }

    /// Whether this fill can be applied to the exercise without changing what
    /// the numbers mean. Otherwise show it with its convention and let the person type.
    public func transfers(to exercise: RecordValue) -> Bool {
        let sides = Equipment.perSide(of: exercise)
        let reps = sides["amount"] == true
        if weight != nil, weightPerSide != (sides["weight"] == true) { return false }
        if self.reps != nil || time != nil, repsPerSide != reps { return false }
        return true
    }

    /// Only offer the last work weight as a one-tap swap. An older best,
    /// another logging method or a different counting convention needs review.
    public static func lastSwap(_ name: String, replacing planned: RecordValue,
                                histories: [RepsHistory]) -> HistoryFill? {
        guard planned.phoneMetric == .weighted, let unit = planned["progression"]["unit"].text,
              let past = DoneBefore.exact(histories, name: name, metric: "weight_reps"),
              past.metric == "weight_reps", past.sessions.first?.metric == "weight_reps",
              let last = fills(past, unit: unit).first, last.kind == .last,
              let weight = last.weight, weight > 0, weight <= Double(Limits.value),
              last.transfers(to: Swaps.differentExercise(planned, name: name, startWeight: nil))
        else { return nil }
        return last
    }

    public static func fills(_ history: RepsHistory, unit: String) -> [HistoryFill] {
        guard let newest = history.sessions.first else { return [] }
        switch history.metric {
        case "weight_reps":
            var out = [HistoryFill]()
            // Use the same rounded loads and earliest tie winner shown in the chart.
            if let last = newest.top {
                out.append(HistoryFill(.last, weight: weightIn(last.weight, from: history.unit, to: unit),
                                       reps: last.reps, from: newest))
            }
            if let source = history.record(.top)?.session, let heaviest = source.top, heaviest != newest.top {
                out.append(HistoryFill(.best, weight: weightIn(heaviest.weight, from: history.unit, to: unit),
                                       reps: heaviest.reps, from: source))
            }
            return out
        case "reps_only":
            var out = [HistoryFill]()
            if let last = newest.mostReps { out.append(HistoryFill(.last, reps: last, from: newest)) }
            if let best = history.best, best != newest.mostReps,
               let source = history.sessions.first(where: { $0.mostReps == best }) {
                out.append(HistoryFill(.best, reps: best, from: source))
            }
            return out
        case "time":
            var out = [HistoryFill]()
            if let last = newest.longest { out.append(HistoryFill(.last, time: last, from: newest)) }
            if let best = history.longest, best != newest.longest,
               let source = history.sessions.first(where: { $0.longest == best }) {
                out.append(HistoryFill(.best, time: best, from: source))
            }
            return out
        default:
            return []
        }
    }

    /// Web `history.weightIn`: kilograms round to 0.5, pounds to whole numbers.
    public static func weightIn(_ weight: Double, from: String, to: String) -> Double {
        if from == to { return weight }
        let converted = to == "kg" ? weight * 0.45359237 : weight / 0.45359237
        return to == "kg" ? (converted * 2).rounded() / 2 : converted.rounded()
    }
}

/// Web `history.searchHistories` for names done before.
public enum DoneBefore {
    public static func search(_ histories: [RepsHistory], query: String, limit: Int = 3) -> [RepsHistory] {
        let q = webTrimmed(query).lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let matches = histories.filter { history in
            q.isEmpty || history.name.lowercased().contains(q) || (history.id.string ?? "").contains(q)
        }
        // Stable: equal dates keep their order.
        let ordered = matches.enumerated().sorted { a, b in
            let x = a.element.sessions.first?.date ?? 0, y = b.element.sessions.first?.date ?? 0
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
        return Array(ordered.prefix(max(0, limit)))
    }

    /// What the add form offers for typed text: up to three names, however they were logged. None
    /// once the text is one of them, logged this way.
    public static func names(_ histories: [RepsHistory], typed: String, metric: String) -> [RepsHistory] {
        guard !webTrimmed(typed).isEmpty, exact(histories, name: typed, metric: metric) == nil else { return [] }
        return search(histories, query: typed).filter { ExerciseLibrary.key($0.name) != ExerciseLibrary.key(typed) }
    }

    /// Web `historyFor`: the history with the same key for this name and metric.
    public static func exact(_ histories: [RepsHistory], name: String, metric: String) -> RepsHistory? {
        guard !webTrimmed(name).isEmpty else { return nil }
        let key = RepsHistory.key(name, metric: metric)
        return histories.first { $0.id == key }
    }
}

func webTrimmed(_ value: String) -> String {
    let scalars = value.unicodeScalars
    guard let start = scalars.firstIndex(where: { !isWebWhitespace($0.value) }),
          let end = scalars.lastIndex(where: { !isWebWhitespace($0.value) }) else { return "" }
    return String(scalars[start...end])
}
