import Foundation

// The shared exercise library: what other people suggested and an admin approved, plus this
// account's own suggestions waiting for review (web src/domain/library.ts and howto.ts). Everything
// here came from a server or a text field, so it is checked before it is kept or shown.

/// Written instructions that came with a shared exercise. Plain text, never links.
public struct HowTo: Equatable, Sendable {
    public enum Section: String, CaseIterable, Sendable {
        case setup, steps, cues, mistakes

        public var limit: Int {
            switch self {
            case .setup, .mistakes: 3
            case .steps: 5
            case .cues: 4
            }
        }
    }

    public static let lineLimit = 120
    public static let totalLimit = 1200

    private let lines: [Section: [String]]
    public subscript(_ section: Section) -> [String] { lines[section] ?? [] }

    /// Web `parseHowTo`: nil when empty, or when anything in it is outside the limits.
    public init?(_ raw: RecordValue) {
        guard raw.fields != nil else { return nil }
        var lines = Dictionary(uniqueKeysWithValues: Section.allCases.map { ($0, [String]()) })
        for section in Section.allCases where raw.has(section.rawValue) {
            guard let items = raw[section.rawValue].elements, items.count <= section.limit else { return nil }
            var clean = [String]()
            for item in items {
                guard let text = item.text.map(webTrimmed), !text.isEmpty, text.utf16.count <= Self.lineLimit,
                      !Self.hasControl(text), !Self.hasLink(text) else { return nil }
                clean.append(text)
            }
            lines[section] = clean
        }
        let total = lines.values.joined().reduce(0) { $0 + $1.utf16.count }
        guard (1...Self.totalLimit).contains(total) else { return nil }
        self.lines = lines
    }

    public var recordValue: RecordValue {
        .object(Dictionary(uniqueKeysWithValues: Section.allCases.map { (RecordKey($0.rawValue), .strings(self[$0])) }))
    }

    static func hasControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
    }

    /// "://" anywhere, or "www." at the start of a word.
    static func hasLink(_ text: String) -> Bool {
        let bytes = Array(text.utf8).map { (65...90).contains($0) ? $0 + 32 : $0 }
        func at(_ i: Int, _ token: StaticString) -> Bool {
            token.withUTF8Buffer { t in i + t.count <= bytes.count && t.indices.allSatisfy { bytes[i + $0] == t[$0] } }
        }
        func word(_ b: UInt8) -> Bool { (97...122).contains(b) || (48...57).contains(b) || b == 95 }
        return bytes.indices.contains { i in at(i, "://") || (at(i, "www.") && (i == 0 || !word(bytes[i - 1]))) }
    }
}

/// The how-to being written on the new-exercise form, one line of text per instruction.
public struct HowToDraft: Equatable, Sendable {
    public enum Problem: Equatable, Sendable {
        case tooManyLines(HowTo.Section), longLine, notPlainText, link, tooLong
    }

    private var text = [HowTo.Section: String]()

    public init() {}

    public subscript(_ section: HowTo.Section) -> String {
        get { text[section] ?? "" }
        set { text[section] = newValue }
    }

    public func lines(_ section: HowTo.Section) -> [String] {
        self[section].unicodeScalars.split(separator: "\n", omittingEmptySubsequences: true)
            .map { webTrimmed(String($0)) }.filter { !$0.isEmpty }
    }

    private var all: [String] { HowTo.Section.allCases.flatMap(lines) }
    public var total: Int { all.reduce(0) { $0 + $1.utf16.count } }

    /// Web `parseHowToDraft`, with the same order of complaints.
    public var problem: Problem? {
        let all = all
        if all.isEmpty { return nil }
        if let over = HowTo.Section.allCases.first(where: { lines($0).count > $0.limit }) { return .tooManyLines(over) }
        if all.contains(where: { $0.utf16.count > HowTo.lineLimit }) { return .longLine }
        if all.contains(where: HowTo.hasControl) { return .notPlainText }
        if all.contains(where: HowTo.hasLink) { return .link }
        return total > HowTo.totalLimit ? .tooLong : nil
    }

    /// Nil when nothing was written, or when it can't be shared as it is.
    public var howTo: HowTo? {
        HowTo(.object(Dictionary(uniqueKeysWithValues: HowTo.Section.allCases.map {
            (RecordKey($0.rawValue), .strings(lines($0)))
        })))
    }
}

/// An exercise's muscles, and how many of them are main ones.
public struct MusclePick: Equatable, Sendable {
    public private(set) var muscles = [String]()
    public private(set) var mains = 1

    public init() {}

    public var main: [String] { Array(muscles.prefix(mains)) }
    public var isFull: Bool { muscles.count >= SharedLibrary.maxMuscles }

    /// Web `pickMuscles`: the main ones that are left stay main.
    public mutating func toggle(_ muscle: String) {
        let next: [String]
        if muscles.contains(muscle) {
            next = muscles.filter { $0 != muscle }
        } else {
            guard !isFull else { return }
            next = muscles + [muscle]
        }
        let kept = main.filter(next.contains)
        muscles = kept + next.filter { !kept.contains($0) }
        mains = max(kept.count, 1)
    }

    /// Web `pickMains`: main ones go first, and there is always at least one.
    public mutating func toggleMain(_ muscle: String) {
        guard muscles.contains(muscle) else { return }
        let next = main.contains(muscle) ? main.filter { $0 != muscle } : main + [muscle]
        guard !next.isEmpty else { return }
        muscles = next + muscles.filter { !next.contains($0) }
        mains = next.count
    }
}

/// Where a library entry that isn't built in came from.
public struct SharedOrigin: Equatable, Sendable {
    public let id: String
    /// Suggested by this account and not approved yet. Nobody else sees it.
    public let pending: Bool
    public let mine: Bool
    public let howTo: HowTo?
}

/// What someone chose to share. It never holds a set, a note or who they are.
public struct LibrarySuggestion: Equatable, Sendable {
    public let entry: LibraryEntry
    public var key: String { ExerciseLibrary.key(entry.name) }

    /// Nil when the server wouldn't take it. A bad how-to is left out and the rest is kept, as on web.
    public init?(_ raw: RecordValue) {
        guard var fields = raw.fields else { return nil }
        fields["id"] = "outbox"
        fields["status"] = "pending"
        guard let entry = SharedLibrary.parse(.object(fields)) else { return nil }
        self.entry = entry
    }

    public init?(name: String, metric: String, pick: MusclePick = MusclePick(), equipment: [String] = [],
                 howTo: HowTo? = nil) {
        var fields: RecordValue.Fields = [
            "name": .string(name), "metric": .string(metric), "muscles": .strings(pick.muscles),
            "mains": .integer(Int64(pick.mains)), "equipment": .strings(equipment),
        ]
        if let howTo { fields["howto"] = howTo.recordValue }
        self.init(.object(fields))
    }

    public var recordValue: RecordValue { .object(SharedLibrary.fields(entry)) }

    /// How it shows here until the server's list has it.
    public var local: LibraryEntry {
        SharedLibrary.entry(entry, from: SharedOrigin(id: "local:" + key, pending: true, mine: true,
                                                      howTo: entry.shared?.howTo))
    }
}

public enum SharedLibrary {
    public static let muscles = [
        "chest", "shoulders", "front delts", "side delts", "rear delts", "biceps", "triceps", "forearms", "traps",
        "upper back", "lats", "lower back", "abs", "obliques", "glutes", "quads", "hamstrings", "adductors",
        "abductors", "calves", "cardio",
    ]
    public static let equipment = [
        "barbell", "dumbbell", "kettlebell", "cable", "machine", "bodyweight", "band", "bench", "pull-up bar",
        "cardio machine", "other",
    ]
    public static let maxName = 60, maxMuscles = 6, maxEquipment = 4
    static let metrics = ["weight_reps", "reps_only", "time"]

    /// Trimmed, with single spaces, the way the server stores it.
    public static func tidy(_ name: String) -> String {
        name.unicodeScalars.split { isWebWhitespace($0.value) }.map { String($0) }.joined(separator: " ")
    }

    /// Letters in any language, digits, spaces and a little punctuation.
    public static func isValidName(_ name: String) -> Bool {
        let tidied = tidy(name)
        guard (2...maxName).contains(tidied.utf16.count) else { return false }
        return tidied.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: true
            default: " '()/&.,+-".unicodeScalars.contains(scalar)
            }
        }
    }

    /// Web `parseSharedEntry`: one row of the server's list, or nil if it can't be trusted.
    public static func parse(_ raw: RecordValue) -> LibraryEntry? {
        guard let id = raw["id"].text, id.utf16.count <= 100,
              let name = raw["name"].text, isValidName(name),
              let metric = raw["metric"].text, metrics.contains(metric),
              let status = raw["status"].text, ["approved", "pending"].contains(status),
              let given = raw["muscles"].elements, given.count <= maxMuscles,
              let gear = raw["equipment"].elements, gear.count <= maxEquipment else { return nil }
        let used = gear.compactMap(\.text).filter(equipment.contains)
        guard used.count == gear.count else { return nil }
        // A muscle this version doesn't know was added by a newer one: keep the entry without it.
        func known(_ list: some Sequence<RecordValue>) -> [String] { list.compactMap(\.text).filter(muscles.contains) }
        var first = 1
        if let n = raw["mains"].number, n >= 0, n.isFinite, n == n.rounded() { first = Int(min(n, Double(given.count))) }
        let mains = given.isEmpty ? 1 : known(given.prefix(first)).count
        let howTo = HowTo(raw["howto"])
        return LibraryEntry(name: tidy(name), metric: metric, muscles: known(given), mains: mains, equipment: used,
                            cues: howTo?[.cues] ?? [],
                            shared: SharedOrigin(id: id, pending: status == "pending", mine: raw["mine"] == true, howTo: howTo))
    }

    static func entry(_ entry: LibraryEntry, from origin: SharedOrigin) -> LibraryEntry {
        LibraryEntry(name: entry.name, metric: entry.metric, muscles: entry.muscles, mains: entry.mains,
                     equipment: entry.equipment, cues: entry.cues, shared: origin)
    }

    static func fields(_ entry: LibraryEntry) -> RecordValue.Fields {
        var fields: RecordValue.Fields = [
            "name": .string(entry.name), "metric": .string(entry.metric), "muscles": .strings(entry.muscles),
            "mains": .integer(Int64(entry.mains)), "equipment": .strings(entry.equipment),
        ]
        if let howTo = entry.shared?.howTo { fields["howto"] = howTo.recordValue }
        return fields
    }

    /// The saved form of a shared entry. `parse` reads it back. Nil for a built-in one.
    public static func recordValue(_ entry: LibraryEntry) -> RecordValue? {
        guard let origin = entry.shared else { return nil }
        var fields = fields(entry)
        fields["id"] = .string(origin.id)
        fields["status"] = origin.pending ? "pending" : "approved"
        fields["mine"] = .bool(origin.mine)
        return .object(fields)
    }

    /// Web `storeShared`: the server's list, plus suggestions it doesn't have yet.
    public static func combine(_ list: [LibraryEntry], waiting: [LibrarySuggestion]) -> [LibraryEntry] {
        let have = Set(list.map { ExerciseLibrary.key($0.name) })
        return list + waiting.filter { !have.contains($0.key) }.map(\.local)
    }
}
