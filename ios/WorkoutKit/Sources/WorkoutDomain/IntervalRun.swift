import Foundation

/// Local stopwatch state. A timer is a prescription and can be shared.
/// A run belongs to its caller and never mutates that prescription.
public struct IntervalRun: Codable, Equatable, Sendable {
    public enum Action: Sendable {
        case pause, resume, skip(index: Int), end, addRound, subtractRound
    }
    public struct Reading: Sendable {
        public let index: Int
        public let phase: IntervalTimer.Phase
        public let left, remaining: Int
        public let elapsed: Double
        public let completed, finished, paused: Bool
        public let seconds, emomRounds: Int
    }

    private var anchor: Int64
    private var accumulatedMs: Int64 = 0
    public private(set) var paused = false
    public private(set) var ended = false
    public private(set) var rounds = 0
    private var finishedAt: Int64?
    public var stopped: Bool { ended || finishedAt != nil }

    // The first tick at or beyond the end stops the web runner. Persist
    // that observation, even if it came well after the planned end.
    public mutating func observeFinish(_ timer: IntervalTimer, at now: Int64) -> Bool {
        guard !stopped, reading(timer, at: now).completed else { return false }
        finishedAt = now
        return true
    }

    public init(at milliseconds: Int64) { anchor = milliseconds }

    public func reading(_ timer: IntervalTimer, at now: Int64) -> Reading {
        // Convert before subtracting so extreme clock jumps cannot overflow.
        // Only the phase position clamps to the timeline.
        let deltaMs = paused || ended ? 0 : max(0, Double(finishedAt ?? now) - Double(anchor))
        let elapsed = (Double(accumulatedMs) + deltaMs) / 1000
        let p = timer.position(at: elapsed)
        let lead = timer.phases.first?.kind == "ready" ? timer.phases[0].seconds : 0
        let finishedPhases = p.done ? timer.phases.count : p.index
        let emom = timer.phases.prefix(finishedPhases).count { $0.kind == "emom" }
        return Reading(index: p.index, phase: timer.phases[p.index],
                       left: Int(ceil(p.left - 1e-9)), remaining: Int(ceil(p.remaining - 1e-9)),
                       elapsed: elapsed, completed: p.done, finished: p.done || ended, paused: paused,
                       seconds: Int(max(0, elapsed - Double(lead)).rounded()), emomRounds: emom)
    }

    /// Reject a stale skip instead of skipping the phase that just started.
    @discardableResult
    public mutating func apply(_ action: Action, timer: IntervalTimer, at now: Int64) -> Bool {
        let p = reading(timer, at: now)
        guard !p.finished else { return false }
        switch action {
        case .addRound, .subtractRound:
            guard timer.phases.contains(where: { $0.kind == "amrap" }) else { return false }
            if case .addRound = action {
                guard rounds < Limits.value else { return false }
                rounds += 1
            } else {
                guard rounds > 0 else { return false }
                rounds -= 1
            }
            return true
        case .pause:
            guard !paused else { return false }
            paused = true
        case .resume:
            guard paused else { return false }
            paused = false
        case .end:
            ended = true
            paused = false
        case .skip(let index):
            guard p.index == index else { return false }
            if index + 1 < timer.phases.count {
                accumulatedMs = Int64(timer.phases.prefix(index + 1).reduce(0) { $0 + $1.seconds }) * 1000
                anchor = now
                return true
            }
            ended = true
            paused = false
        }
        accumulatedMs = Int64((p.elapsed * 1000).rounded())
        anchor = now
        return true
    }
}

/// Sample only the current phase and second. Silence the first observation
/// on return from suspension or relaunch, including a finish while away.
public struct IntervalCues: Sendable {
    public enum Cue: Equatable, Sendable { case work, rest, count(Int), finish }
    private var index = -1
    private var left = -1
    private var finished = false
    public init() {}

    public mutating func observe(_ p: IntervalRun.Reading, silent: Bool = false) -> [Cue] {
        // A paused skip changes the display, not the heard phase. On a
        // silent relaunch establish a baseline if we have none yet.
        if p.paused && index >= 0 { return [] }
        defer {
            index = p.index
            left = p.left
            finished = p.finished
        }
        guard !silent, !p.paused, !finished else { return [] }
        if p.finished { return p.completed ? [.finish] : [] }
        var cues: [Cue] = []
        if p.index != index && p.phase.kind != "ready" {
            cues.append(p.phase.kind == "rest" ? .rest : .work)
        }
        if (1...3).contains(p.left), p.index != index || p.left != left {
            cues.append(.count(p.left))
        }
        return cues
    }
}

/// Each interval metric has exactly one shape on the wire.
public enum IntervalActual: Codable, Equatable, Sendable {
    case time(seconds: Double)
    case tabata(lowest: Double)
    case emom(rounds: Double)
    case amrap(rounds: Double, extraReps: Double)

    public init(defaults timer: IntervalTimer) {
        switch timer.resultKind {
        case "amrap": self = .amrap(rounds: 0, extraReps: 0)
        case "emom": self = .emom(rounds: Double(timer.emomRounds))
        case "tabata": self = .tabata(lowest: 0)
        default: self = .time(seconds: Double(timer.seconds))
        }
    }

    /// Live entry and later corrections use the same result shape. Extra
    /// reps belong to an AMRAP round count, never to a Tabata or an EMOM.
    public init?(timer: IntervalTimer, rounds: Double?, reps: Double?, seconds: Double?) {
        switch timer.resultKind {
        case "amrap":
            guard let rounds, let reps else { return nil }
            self = .amrap(rounds: rounds, extraReps: reps)
        case "emom":
            guard let rounds else { return nil }
            self = .emom(rounds: rounds)
        case "tabata":
            guard let reps else { return nil }
            self = .tabata(lowest: reps)
        default:
            guard let seconds else { return nil }
            self = .time(seconds: seconds)
        }
        guard validAmounts else { return nil }
    }

    public var kind: String {
        switch self {
        case .amrap: "amrap"
        case .emom: "emom"
        case .tabata: "tabata"
        case .time: "time"
        }
    }

    public var fields: RecordValue.Fields {
        switch self {
        case .amrap(let rounds, let extra): ["actualRounds": .numeric(rounds), "actualReps": .numeric(extra)]
        case .emom(let rounds): ["actualRounds": .numeric(rounds)]
        case .tabata(let reps): ["actualReps": .numeric(reps)]
        case .time(let seconds): ["actualTime": .numeric(seconds)]
        }
    }

    var validAmounts: Bool {
        fields.values.allSatisfy {
            guard let n = $0.number else { return false }
            return n.isFinite && (0...Double(Limits.value)).contains(n)
        }
    }

    public func isValid(for timer: IntervalTimer) -> Bool {
        kind == timer.resultKind && validAmounts
    }

    public func filling(from run: IntervalRun, at reading: IntervalRun.Reading) -> Self {
        switch self {
        case .amrap(_, let extra): .amrap(rounds: Double(run.rounds), extraReps: extra)
        case .emom: .emom(rounds: Double(reading.emomRounds))
        case .time: .time(seconds: Double(reading.seconds))
        case .tabata: self
        }
    }
}
