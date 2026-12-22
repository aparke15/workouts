import Foundation

/// The values on the weekly check-in sheet (src/domain/checkIns.ts). A
/// check-in is the client's own account record. A trainer sees it only
/// while the client shares check-ins with them.
public struct CheckInValues: Sendable, Equatable {
    public var sleep: Int?
    public var soreness: Int?
    public var energy: Int?
    public var text: String

    public init(sleep: Int? = nil, soreness: Int? = nil, energy: Int? = nil, text: String = "") {
        self.sleep = sleep
        self.soreness = soreness
        self.energy = energy
        self.text = text
    }

    public subscript(field: CheckInField) -> Int? {
        get {
            switch field {
            case .sleep: sleep
            case .soreness: soreness
            case .energy: energy
            }
        }
        set {
            let value = newValue.flatMap { CheckIns.ratings.contains($0) ? $0 : nil }
            switch field {
            case .sleep: sleep = value
            case .soreness: soreness = value
            case .energy: energy = value
            }
        }
    }
}

public enum CheckInField: String, CaseIterable, Sendable {
    case sleep, soreness, energy

    /// The words at each end of the scale, in the sheet's order.
    public var low: String {
        switch self {
        case .sleep: "poor"
        case .soreness: "none"
        case .energy: "low"
        }
    }

    public var high: String {
        switch self {
        case .sleep: "great"
        case .soreness: "very sore"
        case .energy: "high"
        }
    }
}

/// A shared or own check-in as read, with the week it belongs to.
public struct CheckInReading: Sendable, Equatable {
    public let row: RecordValue
    public let thisWeek: Bool
    public var values: CheckInValues { CheckIns.values(of: row) }
}

public enum CheckIns {
    public static let ratings = 1...5

    public static func values(of row: RecordValue) -> CheckInValues {
        func rating(_ key: String) -> Int? { row[key].int.flatMap { ratings.contains($0) ? $0 : nil } }
        return CheckInValues(sleep: rating("sleep"), soreness: rating("soreness"), energy: rating("energy"),
                             text: row["text"].text ?? "")
    }

    /// Whether there is anything to keep: a rating, or some text.
    public static func hasAnything(_ v: CheckInValues) -> Bool {
        v.sleep != nil || v.soreness != nil || v.energy != nil || !JSNumber.webTrimmed(v.text).isEmpty
    }

    /// "sleep 4 · soreness 2 · energy 3": the ratings given, in order.
    public static func ratingsLine(_ v: CheckInValues) -> String {
        CheckInField.allCases.compactMap { f in v[f].map { "\(f.rawValue) \($0)" } }.joined(separator: " · ")
    }

    /// What the card says: the ratings, else the trimmed text.
    public static func summary(_ v: CheckInValues) -> String {
        let line = ratingsLine(v)
        return line.isEmpty ? JSNumber.webTrimmed(v.text) : line
    }

    /// This week's check-in, else last week's (marked so), else none.
    /// Deletion markers and empty rows never count.
    public static func latest(_ rows: [RecordValue], now: Int64, calendar: CoachingCalendar) -> CheckInReading? {
        let live = rows.filter { !$0.has("deletedAt") && hasAnything(values(of: $0)) }
        let thisWeek = calendar.weekStartKey(now)
        if let mine = live.first(where: { $0["weekStart"].text == thisWeek }) {
            return CheckInReading(row: mine, thisWeek: true)
        }
        guard let previous = calendar.previousWeekKey(thisWeek),
              let last = live.first(where: { $0["weekStart"].text == previous }) else { return nil }
        return CheckInReading(row: last, thisWeek: false)
    }

    /// The row setCheckIn would store for `weekStart`: a new or replaced
    /// record, a deletion marker when nothing is left, or nil for no change.
    /// The record is replaced whole like the web put, so a live check-in
    /// never keeps a field this sheet does not own.
    public static func write(_ v: CheckInValues, weekStart: String, existing: RecordValue?, at: Int64) -> RecordValue? {
        let trimmed = RecordKey(utf16: Array(JSNumber.webTrimmed(v.text).utf16.prefix(Limits.checkIn)))
        var kept = v
        kept.text = trimmed.string ?? ""
        let live = existing.map { !$0.has("deletedAt") } ?? false
        guard hasAnything(kept) else {
            guard live, var fields = existing?.fields else { return nil }
            fields["deletedAt"] = .integer(at)
            fields["updatedAt"] = .integer(at)
            return .object(fields)
        }
        if live, let existing, values(of: existing) == kept, existing["weekStart"].text == weekStart {
            return nil
        }
        var fields: RecordValue.Fields = [
            "id": .string(SlotID.checkIn(weekStart)), "weekStart": .string(weekStart),
            "createdAt": existing?.fields?["createdAt"] ?? .integer(at), "updatedAt": .integer(at),
        ]
        for f in CheckInField.allCases { if let r = kept[f] { fields[f.rawValue] = .integer(Int64(r)) } }
        if !trimmed.units.isEmpty { fields["text"] = .stringUnits(trimmed) }
        return .object(fields)
    }
}
