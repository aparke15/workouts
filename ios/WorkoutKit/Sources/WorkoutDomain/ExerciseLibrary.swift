import Foundation

// The exercise library built into the phone: the web's built-in catalog (src/domain/library.ts)
// and each exercise's coaching cues (src/data/howtos/howtos.json), read from one bundled file.
// `pnpm ios:library` writes that file and the cases ExerciseLibraryTests checks these rules
// against. An exercise in a program is still any text. The library only suggests names.

/// How hard a jump, hop, bound or throw lands.
public enum PlyometricIntensity: String, Decodable, Sendable {
    case low, medium, high
}

/// What a new exercise starts with (web library.ts `startFor`).
public struct ExerciseStart: Equatable, Sendable {
    public let range: String
    public let rest: String
    public let progression: String

    /// A jump gets few reps, a long rest and no added weight. A timed one keeps the usual time range.
    public init(metric: PhoneMetric, plyometric: PlyometricIntensity? = nil) {
        let usual = metric == .time ? "30s-45s" : metric == .weighted ? "8-12" : "8-15"
        guard let plyometric, metric != .interval else {
            range = usual
            rest = "90"
            progression = "double_progression"
            return
        }
        let (reps, seconds): (String, String) = switch plyometric {
        case .low: ("10-15", "60")
        case .medium: ("4-6", "120")
        case .high: ("2-3", "180")
        }
        range = metric == .time ? usual : reps
        rest = seconds
        progression = "none"
    }
}

/// One exercise from the built-in catalog or the shared library.
public struct LibraryEntry: Decodable, Equatable, Identifiable, Sendable {
    public let name: String
    /// Other names for the same exercise.
    public let aliases: [String]
    /// Search hints for variations that are logged apart.
    public let related: [String]
    public let metric: String
    /// The muscles it works, main ones first.
    public let muscles: [String]
    public let stretch: Bool
    /// Set for a jump, hop, bound or throw.
    public let plyometric: PlyometricIntensity?
    /// How many of `muscles` are main ones.
    public let mains: Int
    public let equipment: [String]
    /// Hand-written on the web: wins ties in search and swaps.
    public let curated: Bool
    /// Short reminders for doing it well.
    public let cues: [String]
    /// Where the name falls among all names in alphabetical order.
    public let rank: Int
    /// Set for an entry from the shared library, nil for a built-in one.
    public let shared: SharedOrigin?

    public var id: String { name }

    public init(name: String, aliases: [String] = [], related: [String] = [], metric: String = "weight_reps",
                muscles: [String] = [], stretch: Bool = false, plyometric: PlyometricIntensity? = nil,
                mains: Int = 1, equipment: [String] = [], curated: Bool = false,
                cues: [String] = [], rank: Int = 0, shared: SharedOrigin? = nil) {
        self.name = name
        self.aliases = aliases
        self.related = related
        self.metric = metric
        self.muscles = muscles
        self.stretch = stretch
        self.plyometric = plyometric
        self.mains = mains
        self.equipment = equipment
        self.curated = curated
        self.cues = cues
        self.rank = rank
        self.shared = shared
    }

    private enum CodingKeys: String, CodingKey {
        case name, aliases, related, metric, muscles, stretch, plyometric, mains, equipment, curated, cues, rank
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            name: c.decode(String.self, forKey: .name),
            aliases: c.decodeIfPresent([String].self, forKey: .aliases) ?? [],
            related: c.decodeIfPresent([String].self, forKey: .related) ?? [],
            metric: c.decode(String.self, forKey: .metric),
            muscles: c.decode([String].self, forKey: .muscles),
            stretch: c.decodeIfPresent(Bool.self, forKey: .stretch) ?? false,
            plyometric: c.decodeIfPresent(PlyometricIntensity.self, forKey: .plyometric),
            mains: c.decodeIfPresent(Int.self, forKey: .mains) ?? 1,
            equipment: c.decode([String].self, forKey: .equipment),
            curated: c.decodeIfPresent(Bool.self, forKey: .curated) ?? false,
            cues: c.decodeIfPresent([String].self, forKey: .cues) ?? [],
            rank: c.decode(Int.self, forKey: .rank))
    }

    /// Suggested by this account and not approved yet.
    public var pending: Bool { shared?.pending == true }

    public var mainMuscles: [String] { Array(muscles.prefix(max(mains, 0))) }

    /// "quads, glutes, adductors · dumbbell, kettlebell": what it works and what it needs.
    public var summary: String {
        [muscles.prefix(3).joined(separator: ", "), equipment.prefix(2).joined(separator: ", ")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The cues as starting exercise notes: one per line, within the notes limit.
    public var cuesAsNotes: String {
        let text = cues.joined(separator: "\n")
        guard text.utf16.count > Limits.exerciseNote else { return text }
        // Counted as the web counts. Never end on half of a character.
        let units = text.utf16
        var end = units.index(units.startIndex, offsetBy: Limits.exerciseNote)
        while end.samePosition(in: text.unicodeScalars) == nil { end = units.index(before: end) }
        return String(text[..<end])
    }
}

/// What a typed exercise name is in the library, and what to offer under the field.
public struct LibraryMatch: Equatable, Sendable {
    /// The catalog exercise with this name or alias.
    public let entry: LibraryEntry?
    /// The proper name was typed, not an alias. Nothing else is suggested then.
    public let exact: Bool
    public let suggestions: [LibraryEntry]

    /// Without suggestions already offered as names done before.
    public func without(_ names: [String]) -> LibraryMatch {
        let done = Set(names.map(ExerciseLibrary.key))
        return LibraryMatch(entry: entry, exact: exact,
                            suggestions: suggestions.filter { !done.contains(ExerciseLibrary.key($0.name)) })
    }
}

/// What to show for an exercise while logging it.
public enum ExerciseGuidance: Equatable, Sendable {
    /// The notes written on the exercise. They always come first.
    case notes(String)
    /// General cues for the catalog exercise with this name.
    case cues(exercise: String, lines: [String])
}

public struct ExerciseLibrary: Sendable {
    public static let format = "workout-guy/ios-exercise-library@1"

    /// The catalog shipped in the app. Empty if the file can't be read: any name can still be typed.
    public static let builtIn: ExerciseLibrary = {
        guard let url = Bundle.module.url(forResource: "exercise-library", withExtension: "json"),
              let data = try? Data(contentsOf: url), let library = try? ExerciseLibrary(json: data)
        else { return ExerciseLibrary(entries: []) }
        return library
    }()

    public let entries: [LibraryEntry]

    /// A name as it is matched: its key, the key with hyphens as spaces between two spaces, and its words.
    private struct Name: Sendable {
        let key, spaced: String
        let words: [String]

        init(_ text: String) {
            key = ExerciseLibrary.key(text)
            spaced = ExerciseLibrary.spaced(key)
            words = key.split { $0 == " " || $0 == "-" }.map(String.init)
        }
    }

    /// Per entry: its name, then its aliases, then its related names.
    private let names: [[Name]]
    private let byName, byAlias: [String: Int]

    public init(entries: [LibraryEntry]) {
        self.entries = entries
        names = entries.map { x in ([x.name] + x.aliases + x.related).map(Name.init) }
        var byName = [String: Int](), byAlias = [String: Int]()
        for (i, x) in entries.enumerated() {
            let k = Self.key(x.name)
            if byName[k] == nil { byName[k] = i }
            for a in x.aliases.map(Self.key) where byAlias[a] == nil { byAlias[a] = i }
        }
        self.byName = byName
        self.byAlias = byAlias
    }

    /// This library with shared entries after its own, one per name (web `mergeLibrary`). A name or
    /// alias here wins over a shared entry, and an approved shared entry over a pending one.
    public func merging(_ shared: [LibraryEntry]) -> ExerciseLibrary {
        shared.isEmpty ? self : ExerciseLibrary(self, adding: shared.filter { !$0.pending } + shared.filter(\.pending))
    }

    private init(_ base: ExerciseLibrary, adding shared: [LibraryEntry]) {
        var entries = base.entries, names = base.names, byName = base.byName
        for x in shared {
            let name = Name(x.name)
            guard byName[name.key] == nil, base.byAlias[name.key] == nil else { continue }
            byName[name.key] = entries.count
            entries.append(x)
            names.append([name])
        }
        self.entries = entries
        self.names = names
        self.byName = byName
        byAlias = base.byAlias
    }

    public init(json data: Data) throws {
        struct File: Decodable {
            let format: String
            let entries: [LibraryEntry]
        }
        let file = try JSONDecoder().decode(File.self, from: data)
        guard file.format == Self.format else { throw DomainError("not an exercise library this version reads") }
        self.init(entries: file.entries)
    }

    /// Same exercise, whatever the capitalization or spacing.
    public static func key(_ name: String) -> String {
        name.lowercased().unicodeScalars.split { isWebWhitespace($0.value) }
            .map { String($0) }.joined(separator: " ")
    }

    private static func spaced(_ key: String) -> String {
        " " + key.replacingOccurrences(of: "-", with: " ") + " "
    }

    private func index(of name: String) -> Int? {
        let k = Self.key(name)
        guard !k.isEmpty else { return nil }
        return byName[k] ?? byAlias[k]
    }

    /// The entry with this exact name or alias.
    public func find(_ name: String) -> LibraryEntry? {
        index(of: name).map { entries[$0] }
    }

    // The ranks are English alphabetical order, so names they don't cover are compared the same way.
    private func alphabetical(_ a: Int, _ b: Int) -> Bool {
        let x = entries[a], y = entries[b]
        if x.shared == nil, y.shared == nil { return x.rank < y.rank }
        let order = x.name.compare(y.name, locale: Self.english)
        return order == .orderedSame ? a < b : order == .orderedAscending
    }

    private static let english = Locale(identifier: "en_US")

    /// Entries matching what's typed, best first: exact name or alias, then whole words ("row" finds
    /// "barbell row"), then names starting with it, then a word starting with it, then anywhere.
    /// Each typed word must appear. An alias or related match ranks just behind the same kind of
    /// name match. `metric` keeps only exercises logged that way.
    public func search(_ query: String, metric: String? = nil, limit: Int = 6) -> [LibraryEntry] {
        let q = Self.key(query)
        guard !q.isEmpty, limit > 0 else { return [] }
        let words = q.split(separator: " ").map(String.init)
        let whole = Self.spaced(q)
        var scored = [(score: Int, index: Int)]()
        for (i, x) in entries.enumerated() where metric == nil || x.metric == metric {
            var best = Int.max
            for n in names[i] where words.allSatisfy({ word in n.key.contains(word) }) {
                let kind: Int
                if n.key == q {
                    kind = 0
                } else if n.spaced.contains(whole) {
                    kind = 1
                } else if n.key.hasPrefix(q) {
                    kind = 2
                } else if n.words.contains(where: { word in word.hasPrefix(words[0]) }) {
                    kind = 3
                } else {
                    kind = 4
                }
                best = min(best, kind * 2 + (n.key == names[i][0].key ? 0 : 1))
            }
            if best < Int.max { scored.append((best, i)) }
        }
        return scored.sorted { a, b in
            let x = entries[a.index], y = entries[b.index]
            if a.score != b.score { return a.score < b.score }
            if x.curated != y.curated { return x.curated }
            if x.name.utf16.count != y.name.utf16.count { return x.name.utf16.count < y.name.utf16.count }
            return alphabetical(a.index, b.index)
        }.prefix(limit).map { entries[$0.index] }
    }

    /// What a name field shows for `typed`: the entry it names, and up to `limit` suggestions
    /// logged as `metric`. Typing an alias ("rdl") still offers the proper name until it's picked.
    public func match(_ typed: String, metric: String? = nil, limit: Int = 5) -> LibraryMatch {
        let entry = find(typed)
        let exact = entry.map { Self.key($0.name) == Self.key(typed) } ?? false
        return LibraryMatch(entry: entry, exact: exact,
                            suggestions: exact ? [] : search(typed, metric: metric, limit: limit))
    }

    // By muscle group, so "shoulders" and "side delts" match. Cardio is itself.
    static func groups(_ muscles: [String]) -> [String] {
        var out = [String]()
        for m in muscles {
            let parts = m == "shoulders" ? ["front delts", "side delts", "rear delts"] : [m]
            for g in parts where !out.contains(g) { out.append(g) }
        }
        return out
    }

    /// Exercises that could stand in for `name`: logged the same way, working one of its main
    /// muscles, jumps only for jumps, ranked by how many main muscles they have in common, then how
    /// many muscles and pieces of equipment they share. Common exercises come first among equals.
    public func similar(to name: String, limit: Int = 5) -> [LibraryEntry] {
        guard let own = index(of: name), !entries[own].muscles.isEmpty else { return [] }
        let me = entries[own]
        let main = Self.groups(me.mainMuscles), all = Self.groups(me.muscles)
        var scored = [(share: Double, overlap: Int, index: Int)]()
        for (i, x) in entries.enumerated() where i != own && x.metric == me.metric
            && (x.plyometric == nil) == (me.plyometric == nil) {
            let theirs = Self.groups(x.muscles)
            guard theirs.contains(where: { main.contains($0) }) else { continue }
            let mains = Self.groups(x.mainMuscles)
            let share = Double(mains.filter { main.contains($0) }.count) / Double(max(mains.count, main.count))
            let overlap = (x.curated ? 2 : 0) + theirs.filter { all.contains($0) }.count * 2
                + x.equipment.filter { me.equipment.contains($0) }.count
            scored.append((share, overlap, i))
        }
        return scored.sorted { a, b in
            if a.share != b.share { return a.share > b.share }
            if a.overlap != b.overlap { return a.overlap > b.overlap }
            return alphabetical(a.index, b.index)
        }.prefix(max(limit, 0)).map { entries[$0.index] }
    }

    /// "Swap for today" suggestions for an exercise logged as `metric`.
    public func swaps(for name: String, metric: String, limit: Int = 5) -> [LibraryEntry] {
        Array(similar(to: name).filter { $0.metric == metric }.prefix(max(limit, 0)))
    }

    /// The exercise's own notes if it has any. Otherwise the cues of the catalog exercise it is named
    /// after, by name or alias. A timer has neither.
    public func guidance(for exercise: RecordValue) -> ExerciseGuidance? {
        if let notes = exercise["notes"].text?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            return .notes(notes)
        }
        guard exercise["metric"] != "interval", let name = exercise["name"].text,
              let entry = find(name), !entry.cues.isEmpty else { return nil }
        return .cues(exercise: entry.name, lines: entry.cues)
    }
}
