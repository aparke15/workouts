import Foundation

/// The same round steps as Chart.tsx. Bound the number of iterations
/// independently of floating-point addition, including tiny imported values.
public struct ExerciseScale: Sendable {
    public let ticks: [Double]
    public var lower: Double { ticks[0] }
    public var upper: Double { ticks[ticks.count - 1] }

    public init(low: Double, high: Double) {
        var start = low
        var end = high
        if start == end {
            let padding = start == 0 ? 1 : abs(start) * 0.1
            start -= padding
            end += padding
        }
        let raw = (end - start) / 3
        guard raw.isFinite, raw > 0 else { ticks = [0, 1]; return }
        let magnitude = pow(10.0, floor(log10(raw)))
        let step = ([1.0, 2, 2.5, 5, 10].first { $0 * magnitude >= raw } ?? 10) * magnitude
        guard step.isFinite, step > 0 else { ticks = [start, end]; return }
        let first = floor(start / step) * step
        var values = [Double]()
        for index in 0...5 {
            let next = first + Double(index) * step
            let rounded = step >= 0.001 ? (next * 1000).rounded() / 1000 : next
            if let last = values.last, last >= rounded { continue }
            values.append(rounded)
            if rounded >= end { break }
        }
        ticks = values.count > 1 ? values : [start, end]
    }

    public func position(_ value: Double) -> Double {
        max(0, min(1, (upper - value) / (upper - lower)))
    }
}
