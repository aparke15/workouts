import Foundation
import XCTest

@testable import WorkoutDomain

// The web's answers, written by `pnpm ios:library` from src/domain/library.ts.
private struct LibraryCases: Decodable {
    struct Search: Decodable {
        let query: String
        let metric: String?
        let limit: Int
        let names: [String]
    }
    struct Swap: Decodable {
        let name, metric: String
        let names: [String]
    }
    let format: String
    let entries, curated: Int
    let keys: [[String]]
    let find: [[String?]]
    let search: [Search]
    let swaps: [Swap]
    let notes: [[String]]

    static func load() throws -> LibraryCases {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "library-search", withExtension: "json"))
        return try JSONDecoder().decode(LibraryCases.self, from: Data(contentsOf: url))
    }
}

final class ExerciseLibraryTests: XCTestCase {
    private let library = ExerciseLibrary.builtIn

    private func names(_ entries: [LibraryEntry]) -> [String] { entries.map(\.name) }

    func testBundledCatalogIsTheWebCatalog() throws {
        let cases = try LibraryCases.load()
        XCTAssertEqual(cases.format, "workout-guy/ios-library-cases@1")
        XCTAssertEqual(library.entries.count, cases.entries)
        XCTAssertGreaterThan(cases.entries, 500)
        XCTAssertEqual(library.entries.filter(\.curated).count, cases.curated)
        XCTAssertEqual(Set(library.entries.map { ExerciseLibrary.key($0.name) }).count, cases.entries)
        XCTAssertEqual(Set(library.entries.map(\.rank)).count, cases.entries)
        for entry in library.entries {
            XCTAssertFalse(entry.cues.isEmpty, entry.name)
            XCTAssertFalse(entry.muscles.isEmpty, entry.name)
            XCTAssertTrue(["weight_reps", "reps_only", "time"].contains(entry.metric), entry.name)
            XCTAssertTrue((1...entry.muscles.count).contains(entry.mains), entry.name)
            XCTAssertLessThanOrEqual(entry.cuesAsNotes.utf16.count, Limits.exerciseNote, entry.name)
        }
    }

    func testKeysAndExactNamesMatchWeb() throws {
        let cases = try LibraryCases.load()
        XCTAssertGreaterThan(cases.keys.count, 50)
        for pair in cases.keys {
            XCTAssertEqual(ExerciseLibrary.key(pair[0]), pair[1], pair[0])
        }
        XCTAssertGreaterThan(cases.find.count, 100)
        XCTAssertTrue(cases.find.contains { $0[1] == nil })
        for pair in cases.find {
            let typed = try XCTUnwrap(pair[0])
            XCTAssertEqual(library.find(typed)?.name, pair[1], typed)
        }
    }

    func testSearchMatchesWeb() throws {
        let cases = try LibraryCases.load()
        XCTAssertGreaterThan(cases.search.count, 400)
        var filtered = 0, empty = 0, full = 0
        for c in cases.search {
            let found = names(library.search(c.query, metric: c.metric, limit: c.limit))
            XCTAssertEqual(found, c.names, "\(c.query) · \(c.metric ?? "any") · \(c.limit)")
            if c.metric != nil { filtered += 1 }
            if c.names.isEmpty { empty += 1 }
            if c.names.count == c.limit { full += 1 }
        }
        // The cases include filtered searches, misses and lists cut at the limit.
        XCTAssertGreaterThan(filtered, 100)
        XCTAssertGreaterThan(empty, 10)
        XCTAssertGreaterThan(full, 100)
    }

    func testSwapSuggestionsMatchWeb() throws {
        let cases = try LibraryCases.load()
        XCTAssertGreaterThan(cases.swaps.count, 100)
        for c in cases.swaps {
            XCTAssertEqual(names(library.swaps(for: c.name, metric: c.metric)), c.names, "\(c.name) · \(c.metric)")
        }
        XCTAssertTrue(cases.swaps.contains { $0.names.isEmpty })
        XCTAssertTrue(cases.swaps.contains { $0.names.count == 5 })
    }

    func testJumpsAreOnlySwappedForJumps() {
        XCTAssertEqual(library.find("depth jump")?.plyometric, .high)
        XCTAssertNil(library.find("back squat")?.plyometric)
        for entry in library.entries {
            for other in library.similar(to: entry.name) {
                XCTAssertEqual(entry.plyometric == nil, other.plyometric == nil, "\(entry.name) → \(other.name)")
            }
        }
    }

    func testNewExerciseStarts() {
        func start(_ metric: PhoneMetric, _ intensity: PlyometricIntensity?) -> [String] {
            let s = ExerciseStart(metric: metric, plyometric: intensity)
            return [s.range, s.rest, s.progression]
        }
        XCTAssertEqual(start(.weighted, nil), ["8-12", "90", "double_progression"])
        XCTAssertEqual(start(.repsOnly, nil), ["8-15", "90", "double_progression"])
        XCTAssertEqual(start(.time, nil), ["30s-45s", "90", "double_progression"])
        XCTAssertEqual(start(.repsOnly, .low), ["10-15", "60", "none"])
        XCTAssertEqual(start(.repsOnly, .medium), ["4-6", "120", "none"])
        XCTAssertEqual(start(.weighted, .high), ["2-3", "180", "none"])
        XCTAssertEqual(start(.time, .low), ["30s-45s", "60", "none"])
        XCTAssertEqual(start(.interval, .high), ["8-15", "90", "double_progression"])
    }

    func testCuesAsNotesMatchWeb() throws {
        let cases = try LibraryCases.load()
        XCTAssertGreaterThan(cases.notes.count, 10)
        for pair in cases.notes {
            XCTAssertEqual(library.find(pair[0])?.cuesAsNotes, pair[1], pair[0])
        }
        // Longer than any real how-to: cut at the notes limit, never inside a character.
        let long = LibraryEntry(name: "synthetic", cues: [String(repeating: "a", count: 1998), "😀 after"])
        XCTAssertEqual(long.cuesAsNotes, String(repeating: "a", count: 1998) + "\n")
        let exact = LibraryEntry(name: "synthetic", cues: [String(repeating: "b", count: 1997), "é!x"])
        XCTAssertEqual(exact.cuesAsNotes, String(repeating: "b", count: 1997) + "\né!")
        XCTAssertEqual(LibraryEntry(name: "synthetic").cuesAsNotes, "")
    }

    // A small made-up catalog shows each ranking rule on its own.
    private func synthetic() throws -> ExerciseLibrary {
        try ExerciseLibrary(json: Data("""
            {"format":"workout-guy/ios-exercise-library@1","entries":[
              {"name":"cable row","aliases":["low row"],"related":["seated row"],"metric":"weight_reps",
               "muscles":["upper back","lats","biceps"],"mains":2,"equipment":["cable"],"curated":true,
               "cues":["chest tall","pull to your ribs"],"rank":1},
              {"name":"row","metric":"weight_reps","muscles":["upper back"],"equipment":["barbell"],"cues":["flat back"],"rank":4},
              {"name":"rowing sprint","metric":"time","muscles":["cardio"],"equipment":["cardio machine"],"cues":[],"rank":5},
              {"name":"arrow press","metric":"weight_reps","muscles":["shoulders"],"equipment":["dumbbell"],"cues":[],"rank":0},
              {"name":"t-bar row","metric":"weight_reps","muscles":["lats","upper back"],"equipment":["barbell"],"cues":[],"rank":6},
              {"name":"high pull","aliases":["Low  ROW"],"metric":"weight_reps","muscles":["side delts"],"equipment":["barbell"],"cues":[],"rank":3},
              {"name":"band row","metric":"weight_reps","muscles":["upper back"],"equipment":["band"],"cues":[],"rank":2}
            ]}
            """.utf8))
    }

    func testRankingRulesOnSyntheticCatalog() throws {
        let small = try synthetic()
        // Exact name, then whole words (hand-written first, then shorter names, then an alias),
        // then a name starting with it, then anywhere.
        XCTAssertEqual(names(small.search("ROW", limit: 10)),
                       ["row", "cable row", "band row", "t-bar row", "high pull", "rowing sprint", "arrow press"])
        XCTAssertEqual(names(small.search("row", limit: 2)), ["row", "cable row"])
        XCTAssertEqual(names(small.search("row", metric: "time")), ["rowing sprint"])
        // Every word must appear, in any order. Hyphens match spaces only as whole words.
        XCTAssertEqual(names(small.search("row cable")), ["cable row"])
        XCTAssertEqual(names(small.search("t bar")), ["t-bar row"])
        XCTAssertEqual(names(small.search("row zzz")), [])
        XCTAssertEqual(names(small.search("   ")), [])
        XCTAssertEqual(names(small.search("row", limit: 0)), [])
        // An alias or related name ranks just behind the same kind of name match.
        XCTAssertEqual(names(small.search("low row")), ["cable row", "high pull"])
        XCTAssertEqual(names(small.search("seated")), ["cable row"])
        // A name wins over an alias, and the first entry wins a shared alias. Related names don't count.
        XCTAssertEqual(small.find(" Row ")?.name, "row")
        XCTAssertEqual(small.find("low row")?.name, "cable row")
        XCTAssertNil(small.find("seated row"))
        XCTAssertNil(small.find(""))
        // Similar: same metric and a main muscle in common. "shoulders" counts as each delt.
        XCTAssertEqual(names(small.similar(to: "cable row")), ["t-bar row", "band row", "row"])
        XCTAssertEqual(names(small.similar(to: "LOW ROW", limit: 1)), ["t-bar row"])
        XCTAssertEqual(names(small.similar(to: "arrow press")), ["high pull"])
        XCTAssertEqual(names(small.similar(to: "rowing sprint")), [])
        XCTAssertEqual(names(small.similar(to: "not in it")), [])
        XCTAssertEqual(names(small.swaps(for: "cable row", metric: "time")), [])
        XCTAssertEqual(small.entries[0].summary, "upper back, lats, biceps · cable")
        XCTAssertEqual(small.entries[0].cuesAsNotes, "chest tall\npull to your ribs")
        XCTAssertEqual(small.entries[1].mains, 1)
        XCTAssertEqual(small.entries[0].mainMuscles, ["upper back", "lats"])
    }

    func testNameFieldKeepsFreeTextAndOffersProperNames() throws {
        // An alias still offers the proper name. Once that is typed or picked, nothing more is offered.
        let alias = library.match("RDL", metric: "weight_reps")
        XCTAssertEqual(alias.entry?.name, "romanian deadlift")
        XCTAssertFalse(alias.exact)
        XCTAssertEqual(names(alias.suggestions), ["romanian deadlift"])
        let picked = library.match("  Romanian   Deadlift ", metric: "weight_reps")
        XCTAssertEqual(picked.entry?.name, "romanian deadlift")
        XCTAssertTrue(picked.exact)
        XCTAssertEqual(picked.suggestions, [])
        // A partly typed name: up to five suggestions, all logged the way the form logs.
        let typing = library.match("squat", metric: "weight_reps")
        XCTAssertEqual(typing.entry?.name, "back squat")
        XCTAssertFalse(typing.exact)
        XCTAssertEqual(typing.suggestions.count, 5)
        XCTAssertTrue(typing.suggestions.allSatisfy { $0.metric == "weight_reps" })
        XCTAssertEqual(names(typing.suggestions), names(library.search("squat", metric: "weight_reps", limit: 5)))
        XCTAssertEqual(library.match("squat", limit: 2).suggestions.count, 2)
        // The add form searches however each is logged. A swap keeps to the planned exercise's metric.
        XCTAssertEqual(library.match("plan").suggestions.first { $0.name == "plank" }?.metric, "time")
        XCTAssertFalse(names(library.match("plan", metric: "weight_reps").suggestions).contains("plank"))
        // A custom name, or nothing typed: no entry and nothing offered. The text is left alone.
        for custom in ["Zorb press 9000", "", "   "] {
            let none = library.match(custom, metric: "weight_reps")
            XCTAssertNil(none.entry, custom)
            XCTAssertFalse(none.exact, custom)
            XCTAssertEqual(none.suggestions, [], custom)
        }
        // A name logged another way is still recognized, though the form offers nothing else.
        let plank = library.match("plank", metric: "weight_reps")
        XCTAssertEqual(plank.entry?.metric, "time")
        XCTAssertTrue(plank.exact)

        // A file from another version is refused, and the app falls back to typing any name.
        XCTAssertThrowsError(try ExerciseLibrary(json: Data(#"{"format":"other@1","entries":[]}"#.utf8)))
        XCTAssertThrowsError(try ExerciseLibrary(json: Data("not json".utf8)))
        let empty = ExerciseLibrary(entries: [])
        XCTAssertEqual(empty.match("bench press"), LibraryMatch(entry: nil, exact: false, suggestions: []))
        XCTAssertEqual(empty.swaps(for: "bench press", metric: "weight_reps"), [])
    }

    func testGuidancePrefersTheExercisesOwnNotes() throws {
        let cues = try XCTUnwrap(library.find("lat pulldown")?.cues)
        XCTAssertFalse(cues.isEmpty)
        // No notes: the catalog's cues, by name or alias, whatever the capitals.
        XCTAssertEqual(library.guidance(for: ["name": "Lat  Pulldown", "metric": "weight_reps"]),
                       .cues(exercise: "lat pulldown", lines: cues))
        XCTAssertEqual(library.guidance(for: ["name": "Pulldown", "metric": "weight_reps", "notes": "  \n "]),
                       .cues(exercise: "lat pulldown", lines: cues))
        // Notes on the exercise come first and are shown as written, apart from outer space.
        XCTAssertEqual(library.guidance(for: ["name": "lat pulldown", "metric": "weight_reps", "notes": " Elbows in\nSlow down \n"]),
                       .notes("Elbows in\nSlow down"))
        XCTAssertEqual(library.guidance(for: ["name": "My own lift", "metric": "weight_reps", "notes": "Brace"]),
                       .notes("Brace"))
        // A custom name without notes, a related name and a timer have nothing to show.
        XCTAssertNil(library.guidance(for: ["name": "My own lift", "metric": "weight_reps"]))
        XCTAssertNil(library.guidance(for: ["name": "curl", "metric": "weight_reps"]))
        XCTAssertNil(library.guidance(for: ["name": "plank", "metric": "interval"]))
        XCTAssertNil(library.guidance(for: ["metric": "weight_reps"]))
        XCTAssertEqual(library.guidance(for: ["name": "plank", "metric": "interval", "notes": "Breathe"]), .notes("Breathe"))
    }
}
