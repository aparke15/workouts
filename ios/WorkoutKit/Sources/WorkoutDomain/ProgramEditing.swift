/// One pass over visible plans for all the chips in the week picker.
/// A week without work is never checked off, even if it has notes.
extension ProgramProgress {
    public var completedWeeks: Set<Int> {
        let dayIDs = Set(days.map(\.id))
        let exerciseIDs = Set(exercises.filter { dayIDs.contains($0["dayId"].key ?? "") }.map(\.id))
        let logged = Set(logs.map { $0["setPlanId"] })
        var planned = Set<Int>(), unfinished = Set<Int>()
        for plan in plans {
            guard let week = plan["week"].int, week > 0, week <= weeks,
                  exerciseIDs.contains(plan["exerciseId"].key ?? "") else { continue }
            planned.insert(week)
            if !logged.contains(plan["id"]) { unfinished.insert(week) }
        }
        return planned.subtracting(unfinished)
    }
}

/// A browsing choice belongs to one program and never changes its training week.
public struct WeekSelection: Equatable, Sendable {
    public let program: RecordKey
    public let week: Int

    public init?(_ week: Int, in source: TrainingProgram) {
        guard week > 0, week <= source.progress.weeks, week != source.progress.currentWeek else { return nil }
        program = source.program.id
        self.week = week
    }

    public func applies(to source: TrainingProgram) -> Bool {
        program == source.program.id && week <= source.progress.weeks && week != source.progress.currentWeek
    }
}

public enum ProgramTags {
    /// Same whitespace, order and exact UTF-16 identity as domain/tags.ts.
    public static func clean(_ input: [String]) -> [RecordKey] {
        var result = [RecordKey]()
        for text in input {
            let spaced = text.lowercased().unicodeScalars.split { isWebWhitespace($0.value) }
                .map(String.init).joined(separator: " ")
            var units = Array(spaced.utf16.prefix(Limits.tag))
            if units.last == 32 { units.removeLast() }
            let key = RecordKey(utf16: units)
            if !units.isEmpty && !result.contains(key) { result.append(key) }
            if result.count == Limits.tags { break }
        }
        return result
    }
}

/// Cycles always keep the length chosen on the first repeat. A single-week
/// extension carries the final week's recipe instead of the entire cycle.
public enum ProgramLength: Sendable, Equatable {
    case weeks(Int)
    case addCycles(Int)

    public func total(from weeks: Int, cycle: Int) -> Int? {
        guard (1...Limits.weeks).contains(weeks), (1...Limits.weeks).contains(cycle) else { return nil }
        switch self {
        case .weeks(let total):
            return (1...Limits.weeks).contains(total) ? total : nil
        case .addCycles(let count):
            guard count > 0, count <= (Limits.weeks - weeks) / cycle else { return nil }
            return weeks + count * cycle
        }
    }

    package func extending(_ recipe: RecordValue, from weeks: Int, through end: Int, cycle: Int) -> RecordValue {
        guard end > weeks, var counts = recipe.fields else { return recipe }
        let offset: Int
        switch self {
        case .weeks: offset = 1
        case .addCycles: offset = cycle
        }
        for week in (weeks + 1)...end {
            if let count = counts[String(week - offset)] { counts[String(week)] = count }
        }
        return .object(counts)
    }
}
