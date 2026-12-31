import Foundation

/// The records a trainer reads of one client's space for the overview.
/// Rows must already be validated by kind. Plan rows come whole and
/// training rows from the last few weeks are enough.
public struct ClientRecords: Sendable {
    public var programs, states, days, exercises: [RecordValue]
    public var workouts, logs: [RecordValue]
    public var notes, replies: [RecordValue]

    public init(programs: [RecordValue] = [], states: [RecordValue] = [], days: [RecordValue] = [],
                exercises: [RecordValue] = [], workouts: [RecordValue] = [], logs: [RecordValue] = [],
                notes: [RecordValue] = [], replies: [RecordValue] = []) {
        self.programs = programs
        self.states = states
        self.days = days
        self.exercises = exercises
        self.workouts = workouts
        self.logs = logs
        self.notes = notes
        self.replies = replies
    }
}

/// Something a trainer may want to act on (ClientFlag).
public enum ClientFlag: Sendable, Equatable {
    case missed(missed: Int, planned: Int)
    case ending(type: ProgramType, name: String, weeksLeft: Int)
    case stalled([String])
    case notes(Int)

    /// How a flag reads on a client's card (flagText).
    public var text: String {
        func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        switch self {
        case .missed(let missed, _): return "missed \(plural(missed, "day")) last week"
        case .ending(_, let name, let left):
            return left == 0 ? "\(name) is in its last week, nothing queued"
                : "\(name) ends in \(plural(left, "week")), nothing queued"
        case .stalled(let lifts): return "\(plural(lifts.count, "lift")) stalled"
        case .notes(let count): return "\(plural(count, "note")) to answer"
        }
    }
}

public struct ClientSummary: Sendable, Equatable {
    public struct Active: Sendable, Equatable {
        public let name: String
        public let type: ProgramType
    }

    public struct Adherence: Sendable, Equatable {
        public let planned: Int
        public let done: Int
    }

    /// Start of the last local day with training.
    public let lastTrained: Int64?
    /// Days trained in each of the last weeks, oldest first. The last is this week.
    public let weeks: [Int]
    /// Current programs, one per type, in the workout tab's order.
    public let active: [Active]
    /// Planned days done in the last complete week. Nil when no program was current all week.
    public let lastWeek: Adherence?
    public let flags: [ClientFlag]
}

/// src/domain/clients.ts. Pure, so the calendar's rules apply: a finished
/// workout, or sets logged without one, marks a day.
public struct ClientOverviewRules: Sendable {
    public static let weeks = 4
    /// Planned days missed last week before a client is flagged.
    public static let missedDays = 2
    /// Weeks left (or fewer) for a program with nothing queued to be flagged as ending.
    public static let endingWeeks = 1
    /// How far back a client's workout note still waits for an answer.
    public static let notesDays: Int64 = 7

    public let dates: CoachingCalendar

    public init(calendar: Calendar) { dates = CoachingCalendar(calendar: calendar) }

    private static func dead(_ row: RecordValue) -> Bool { row.has("deletedAt") }

    private func byDay(_ r: ClientRecords) -> [(String, [RecordValue])] {
        dates.localDates.trainingByDay(programs: r.programs, days: r.days, exercises: r.exercises,
                                       workouts: r.workouts, logs: r.logs)
    }

    /// A program's days with something to do: live, with a live exercise that was not swapped out.
    public func plannedDays(_ r: ClientRecords, program: RecordKey) -> [RecordValue] {
        let withWork = Set(r.exercises.filter {
            $0["programId"].key == program && !Self.dead($0) && !$0.has("replacedById")
        }.compactMap { $0["dayId"].key })
        return r.days.filter { $0["programId"].key == program && !Self.dead($0) && withWork.contains($0.id) }
    }

    private func schedule(_ r: ClientRecords) -> ProgramSchedule {
        ProgramSchedule(programs: r.programs, states: r.states)
    }

    private func rawName(_ r: ClientRecords, _ id: RecordKey) -> String {
        r.programs.first { $0.id == id }?["name"].text ?? ""
    }

    /// The last complete week, over current programs already current when it began.
    public func lastWeekAdherence(_ r: ClientRecords, now: Int64) -> ClientSummary.Adherence? {
        lastWeekAdherence(r, now: now, byDay: byDay(r))
    }

    private struct Trained: Hashable {
        let day: RecordKey
        let week: Int
    }

    private func lastWeekAdherence(_ r: ClientRecords, now: Int64, byDay: [(String, [RecordValue])]) -> ClientSummary.Adherence? {
        let end = dates.startOfWeek(now)
        let start = dates.weekBefore(end)
        var inWeek = [RecordValue]()
        for (key, done) in byDay {
            guard let t = dates.dayStart(fromKey: key), t >= start, t < end else { continue }
            inWeek += done
        }
        var planned = 0, done = 0, any = false
        for entry in schedule(r).current where entry.id != SlotID.oneOffs {
            // Made current partway through (or after): not a fair week.
            if entry.stateAt >= Double(start) { continue }
            let days = plannedDays(r, program: entry.id)
            if days.isEmpty { continue }
            any = true
            let ids = Set(days.map(\.id))
            let trained = Set(inWeek.compactMap { row -> Trained? in
                guard row["programId"].key == entry.id, let day = row["dayId"].key, ids.contains(day) else { return nil }
                return Trained(day: day, week: row["week"].int ?? 0)
            })
            planned += days.count
            done += min(trained.count, days.count)
        }
        return any ? ClientSummary.Adherence(planned: planned, done: done) : nil
    }

    /// Current programs with nothing queued after them that are about to run out.
    public func endingSoon(_ r: ClientRecords) -> [ClientFlag] {
        let live = Set(r.programs.filter { !Self.dead($0) }.map(\.id))
        func counts(_ row: RecordValue) -> Bool {
            !Self.dead(row) && (row["programId"].key.map(live.contains) ?? false)
        }
        let schedule = schedule(r)
        var out = [ClientFlag]()
        for entry in schedule.current where schedule.next(after: entry.id) == nil && entry.id != SlotID.oneOffs {
            let trained = r.workouts.filter { counts($0) && $0["programId"].key == entry.id }.compactMap { $0["week"].int }
                + r.logs.filter {
                    counts($0) && $0["programId"].key == entry.id && $0["done"] == true && $0["type"] != "warmup"
                }.compactMap { $0["week"].int }
            let last = trained.max() ?? 0
            let weeks = r.programs.first { $0.id == entry.id }?["weeks"].int ?? 0
            let left = weeks - last
            if last > 0 && left <= Self.endingWeeks {
                out.append(.ending(type: entry.type, name: rawName(r, entry.id), weeksLeft: max(0, left)))
            }
        }
        return out
    }

    /// Workout notes from the last week that wait for an answer: no reply,
    /// or the note changed after the reply. A deleted program's notes do not count.
    public func notesToAnswer(_ r: ClientRecords, now: Int64) -> Int {
        let live = Set(r.programs.filter { !Self.dead($0) }.map(\.id))
        struct Slot: Hashable { let exercise: RecordKey; let week: Int }
        var answered = [Slot: Double]()
        for reply in r.replies where !Self.dead(reply) {
            guard let ex = reply["exerciseId"].key, let week = reply["week"].int else { continue }
            answered[Slot(exercise: ex, week: week)] = reply["updatedAt"].number ?? 0
        }
        let window = Double(Self.notesDays * CoachingCalendar.dayMs)
        return r.notes.filter { n in
            guard !Self.dead(n), n["text"].hasNonblankText, let program = n["programId"].key, live.contains(program),
                  let updated = n["updatedAt"].number, Double(now) - updated <= window,
                  let ex = n["exerciseId"].key, let week = n["week"].int else { return false }
            guard let at = answered[Slot(exercise: ex, week: week)] else { return true }
            return at < updated
        }.count
    }

    public func flags(_ r: ClientRecords, now: Int64, lastWeek: ClientSummary.Adherence?,
                      stalled: [String] = []) -> [ClientFlag] {
        var flags = [ClientFlag]()
        if let lastWeek, lastWeek.planned - lastWeek.done >= Self.missedDays {
            flags.append(.missed(missed: lastWeek.planned - lastWeek.done, planned: lastWeek.planned))
        }
        flags += endingSoon(r)
        if !stalled.isEmpty { flags.append(.stalled(stalled)) }
        let count = notesToAnswer(r, now: now)
        if count > 0 { flags.append(.notes(count)) }
        return flags
    }

    public func summarize(_ r: ClientRecords, now: Int64) -> ClientSummary {
        let byDay = byDay(r)
        let days = byDay.compactMap { dates.dayStart(fromKey: $0.0) }.filter { $0 <= now }
        let thisWeek = dates.startOfWeek(now)
        var weeks = Array(repeating: 0, count: Self.weeks)
        for t in days {
            // Whole weeks back, by calendar date.
            let back = Int((Double(thisWeek - dates.startOfWeek(t)) / Double(CoachingCalendar.weekMs)).rounded())
            if back >= 0 && back < Self.weeks { weeks[Self.weeks - 1 - back] += 1 }
        }
        let active = schedule(r).current.map { ClientSummary.Active(name: rawName(r, $0.id), type: $0.type) }
        let lastWeek = lastWeekAdherence(r, now: now, byDay: byDay)
        return ClientSummary(lastTrained: days.max(), weeks: weeks, active: active, lastWeek: lastWeek,
                             flags: flags(r, now: now, lastWeek: lastWeek))
    }

    /// "today", "yesterday", "3 days ago", "2 weeks ago", or a date.
    public func sinceLabel(_ day: Int64, now: Int64) -> String {
        let n = Int((Double(dates.startOfDay(now) - day) / Double(CoachingCalendar.dayMs)).rounded())
        if n <= 0 { return "today" }
        if n == 1 { return "yesterday" }
        if n < 14 { return "\(n) days ago" }
        if n < 60 { return "\(n / 7) weeks ago" }
        let formatter = DateFormatter()
        formatter.calendar = dates.calendar
        formatter.timeZone = dates.calendar.timeZone
        formatter.locale = dates.calendar.locale ?? Locale(identifier: "en_US_POSIX")
        formatter.setLocalizedDateFormatFromTemplate("MMMdyyyy")
        return formatter.string(from: dates.date(day))
    }

    /// Most flags first, then the quietest (longest since training), then by name.
    public static func sortNeedsAttention<T>(_ rows: [T], name: (T) -> String, summary: (T) -> ClientSummary?) -> [T] {
        rows.enumerated().sorted { a, b in
            let (sa, sb) = (summary(a.element), summary(b.element))
            let (fa, fb) = (sa?.flags.count ?? 0, sb?.flags.count ?? 0)
            if fa != fb { return fa > fb }
            return quieter(a, b, name: name, summary: summary)
        }.map(\.element)
    }

    /// Longest since training first, then by name. Clients with no training
    /// to show, or whose training couldn't be read, come before the rest (web
    /// Clients "quietest").
    public static func sortQuietest<T>(_ rows: [T], name: (T) -> String, summary: (T) -> ClientSummary?) -> [T] {
        rows.enumerated().sorted { quieter($0, $1, name: name, summary: summary) }.map(\.element)
    }

    private static func quieter<T>(_ a: (offset: Int, element: T), _ b: (offset: Int, element: T),
                                   name: (T) -> String, summary: (T) -> ClientSummary?) -> Bool {
        let (ta, tb) = (summary(a.element)?.lastTrained ?? 0, summary(b.element)?.lastTrained ?? 0)
        if ta != tb { return ta < tb }
        let (na, nb) = (name(a.element), name(b.element))
        if na != nb { return CoachingSpaces.byName(na, nb) }
        return a.offset < b.offset
    }
}
