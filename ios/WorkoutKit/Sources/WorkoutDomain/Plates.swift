import Foundation

public struct PlateSet: Equatable, Sendable {
    public static let pounds = PlateSet(bar: 45, plates: [45, 35, 25, 10, 5, 2.5])
    public static let kilograms = PlateSet(bar: 20, plates: [25, 20, 15, 10, 5, 2.5, 1.25])
    public let bar: Double
    public let plates: [Double]

    public init(bar: Double, plates: [Double]) {
        self.bar = bar
        self.plates = plates
    }
    public func withBar(_ type: String, unit: String) -> PlateSet {
        let weight: Double =
            switch type {
            case "none": 0
            case "ez": unit == "kg" ? 10 : 25
            case "trap": unit == "kg" ? 25 : 55
            default: bar
            }
        return PlateSet(bar: weight, plates: plates)
    }
    public struct Load: Equatable, Sendable {
        public let total: Double
        public let perSide: [Double]
    }
    public enum Result: Equatable, Sendable {
        case underBar(Double)
        case exact([Double])
        case nearest(below: Load, above: Load?)
    }
    private func cents(_ n: Double) -> Int { Int((n * 100).rounded()) }

    /// Minimum plate count in units of the GCD of all plate sizes.
    /// Reconstruct in descending size order to break ties.
    public func load(for total: Double) -> Result {
        let base = cents(bar)
        let want = cents(min(2000, total))
        if want < base { return .underBar(bar) }
        let empty = Load(total: bar, perSide: [])
        if want == base { return total > 2000 ? .nearest(below: empty, above: nil) : .exact([]) }
        let sizes = Set(plates.map(cents).filter { $0 > 0 }).sorted(by: >)
        guard let largest = sizes.first else { return .nearest(below: empty, above: nil) }
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let step = sizes.reduce(0, gcd)
        let pair = 2 * step
        let units = sizes.map { $0 / step }
        let target = Double(want - base) / Double(pair)
        let limit = Int(ceil(target)) + largest / step
        var fewest = Array(repeating: limit + 1, count: limit + 1)
        fewest[0] = 0
        for i in 1...limit {
            for u in units where u <= i { fewest[i] = min(fewest[i], fewest[i - u] + 1) }
        }
        func load(_ i: Int) -> Load {
            var remaining = i
            var side = [Double]()
            while remaining > 0 {
                let u = units.first { $0 <= remaining && fewest[remaining - $0] == fewest[remaining] - 1 }!
                side.append(Double(u * step) / 100)
                remaining -= u
            }
            return Load(total: Double(base + i * pair) / 100, perSide: side)
        }
        if total <= 2000, let exact = Int(exactly: target), fewest[exact] <= limit {
            return .exact(load(exact).perSide)
        }
        let lower = stride(from: Int(target), through: 0, by: -1).first { fewest[$0] <= limit }!
        let upper = total > 2000 ? nil : ((Int(target) + 1)...limit).first { fewest[$0] <= limit }
        return .nearest(below: load(lower), above: upper.map(load))
    }

    public func warmupRamp(work: Double, steps: [(Double, Int)] = [(0, 10), (0.5, 5), (0.7, 3), (0.85, 1)]) -> [(
        load: Load, reps: Int
    )] {
        guard cents(work) > cents(bar) else { return [] }
        var ramp = [(load: Load, reps: Int)]()
        for (share, reps) in steps {
            let target = work * share
            let candidate: Load =
                switch load(for: target) {
                case .underBar: Load(total: bar, perSide: [])
                case .nearest(let below, _): below
                case .exact(let side): Load(total: target, perSide: side)
                }
            let weight = cents(candidate.total)
            if weight < cents(work) && weight > (ramp.last.map { cents($0.load.total) } ?? -1) {
                ramp.append((Load(total: Double(weight) / 100, perSide: candidate.perSide), reps))
            }
        }
        return ramp
    }
}

extension PlateSet {
    public static func commonBars(_ unit: String) -> [Double] {
        unit == "kg" ? [20, 15, 10] : [45, 35, 15]
    }

    public static func choices(_ unit: String) -> [Double] {
        unit == "kg" ? [25, 20, 15, 10, 5, 2.5, 2, 1.5, 1.25, 1, 0.5] : [55, 45, 35, 25, 15, 10, 5, 2.5, 1.25]
    }

    /// Account settings can contain only one unit. Resolve the other
    /// independently without materializing defaults in the stored row.
    public static func configured(_ settings: RecordValue, unit: String) -> Self {
        let row = settings["plates"][unit]
        guard !settings.has("deletedAt"), settings["plates"].validPlates, let bar = row["bar"].number,
              let sizes = row["plates"].elements else { return unit == "kg" ? .kilograms : .pounds }
        return Self(bar: bar, plates: sizes.compactMap(\.number))
    }
}

public struct WarmupStep: Equatable, Sendable {
    public let load: PlateSet.Load
    public let reps: Int
}

extension TrainingProgram {
    public func warmup(for exercise: RecordValue, in day: TrainingDay, using plates: PlateSet) -> [WarmupStep] {
        guard Equipment.usesBar(exercise) else { return [] }
        let sets = day.plans.filter { $0["exerciseId"].key == exercise.id }
        guard let first = sets.first, !sets.contains(where: { plan in
            guard let log = day.logs[plan.id] else { return false }
            return log["type"] != "warmup"
        }), let work = Goals.effective(first)["weight"].number ?? lastWeight(for: exercise.id)
        else { return [] }
        return plates.warmupRamp(work: work).map { WarmupStep(load: $0.load, reps: $0.reps) }
    }
}
