import Foundation
import XCTest

@testable import WorkoutDomain

/// The web's answers, written by `pnpm ios:library` (scripts/ios-library/shared.ts).
final class SharedLibraryTests: XCTestCase {
    private func cases() throws -> RecordValue {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "shared-library", withExtension: "json"))
        let value = try RecordValue(json: Data(contentsOf: url))
        XCTAssertEqual(value["format"].text, "workout-guy/ios-shared-library-cases@1")
        return value
    }

    private func rows(_ value: RecordValue) throws -> [RecordValue] {
        let rows = try XCTUnwrap(value.elements)
        XCTAssertFalse(rows.isEmpty)
        return rows
    }

    private func library(_ cases: RecordValue) throws -> ExerciseLibrary {
        ExerciseLibrary.builtIn.merging(try rows(cases["list"]).compactMap(SharedLibrary.parse))
    }

    private func names(_ value: RecordValue) -> [String] { value.elements?.compactMap(\.text) ?? [] }

    func testSharedRowsAreCheckedLikeWeb() throws {
        for item in try rows(cases()["parse"]) {
            let raw = item["raw"], expected = item["entry"], entry = SharedLibrary.parse(raw)
            guard expected != .null else {
                XCTAssertNil(entry, "\(raw["name"])")
                continue
            }
            let name = try XCTUnwrap(expected["name"].text)
            let got = try XCTUnwrap(entry, name)
            // RecordKey compares spelling by code unit. Swift strings wouldn't.
            XCTAssertEqual(RecordKey(got.name), expected["name"].key)
            XCTAssertEqual(got.metric, expected["metric"].text, name)
            XCTAssertEqual(got.muscles, names(expected["muscles"]), name)
            XCTAssertEqual(got.mains, expected["mains"].int, name)
            XCTAssertEqual(got.equipment, names(expected["equipment"]), name)
            XCTAssertEqual(got.shared?.id, expected["id"].text, name)
            XCTAssertEqual(got.pending, expected["status"] == "pending", name)
            XCTAssertEqual(got.shared?.mine, expected["mine"] == true, name)
            XCTAssertEqual(got.shared?.howTo?.recordValue ?? .null, expected["howto"], name)
            XCTAssertEqual(got.cues, names(expected["howto"]["cues"]), name)
            // Nothing else a row carries is kept, and the saved form reads back the same.
            XCTAssertTrue(got.aliases.isEmpty && got.related.isEmpty && !got.stretch && !got.curated, name)
            let saved = try XCTUnwrap(SharedLibrary.parse(XCTUnwrap(SharedLibrary.recordValue(got))), name)
            XCTAssertEqual(saved.shared, got.shared, name)
            XCTAssertEqual(saved.mainMuscles, got.mainMuscles, name)
            XCTAssertEqual(SharedLibrary.recordValue(saved)?.selecting(["name", "metric", "muscles", "equipment"]),
                           SharedLibrary.recordValue(got)?.selecting(["name", "metric", "muscles", "equipment"]), name)
        }
    }

    func testNamesAndHowToDraftsAreCheckedLikeWeb() throws {
        let cases = try cases()
        for item in try rows(cases["names"]) {
            let row = try XCTUnwrap(item.elements), name = try XCTUnwrap(row[0].text)
            XCTAssertEqual(RecordKey(SharedLibrary.tidy(name)), row[1].key, name)
            XCTAssertEqual(SharedLibrary.isValidName(name), row[2] == true, name)
        }
        for item in try rows(cases["drafts"]) {
            var draft = HowToDraft()
            for section in HowTo.Section.allCases { draft[section] = item["draft"][section.rawValue].text ?? "" }
            XCTAssertEqual(draft.total, item["total"].int)
            XCTAssertEqual(draft.howTo?.recordValue ?? .null, item["howto"])
            let problem: String? = switch draft.problem {
            case .tooManyLines(let section):
                ["setup": "set up", "steps": "do it"][section.rawValue, default: section.rawValue]
                    + ": at most \(section.limit) lines"
            case .longLine: "each line must be 120 characters or fewer"
            case .notPlainText: "plain text only"
            case .link: "no links in how-tos"
            case .tooLong: "at most 1200 characters in all"
            case nil: nil
            }
            XCTAssertEqual(problem, item["error"].text)
        }
    }

    func testPickingMusclesMatchesWeb() throws {
        var pick = MusclePick()
        for step in try rows(cases()["picks"]) {
            let muscle = try XCTUnwrap(step["muscle"].text)
            if step["main"] == true { pick.toggleMain(muscle) } else { pick.toggle(muscle) }
            XCTAssertEqual(pick.muscles, names(step["muscles"]), muscle)
            XCTAssertEqual(pick.mains, step["mains"].int, muscle)
        }
        for muscle in SharedLibrary.muscles { pick.toggle(muscle) }
        XCTAssertEqual(pick.muscles.count, SharedLibrary.maxMuscles)
        XCTAssertTrue(pick.isFull)
    }

    func testMergedSearchFindAndSwapsMatchWeb() throws {
        let cases = try cases(), library = try library(cases)
        let added = library.entries.dropFirst(ExerciseLibrary.builtIn.entries.count)
        XCTAssertEqual(Array(library.entries.prefix(ExerciseLibrary.builtIn.entries.count)), ExerciseLibrary.builtIn.entries)
        XCTAssertEqual(added.map(\.name), try rows(cases["merged"]).map { $0["name"].text })
        XCTAssertEqual(added.map { $0.shared?.id }, try rows(cases["merged"]).map { $0["id"].text })
        for pair in try rows(cases["find"]) {
            let typed = try XCTUnwrap(pair.elements?[0].text)
            XCTAssertEqual(library.find(typed)?.name, pair.elements?[1].text, typed)
        }
        for c in try rows(cases["search"]) {
            let query = try XCTUnwrap(c["query"].text)
            XCTAssertEqual(library.search(query, metric: c["metric"].text, limit: try XCTUnwrap(c["limit"].int)).map(\.name),
                           names(c["names"]), "\(query) · \(c["metric"].text ?? "any")")
        }
        for c in try rows(cases["swaps"]) {
            let name = try XCTUnwrap(c["name"].text)
            XCTAssertEqual(library.similar(to: name, limit: try XCTUnwrap(c["limit"].int)).map(\.name), names(c["names"]), name)
        }
    }

    func testMusclesAndNamesDoneBeforeMatchWeb() throws {
        let cases = try cases(), library = try library(cases), training = cases["training"]
        let programs = try rows(training["programs"]), exercises = try rows(training["exercises"])
        let live = Dictionary(uniqueKeysWithValues: programs.map { ($0.id, $0) })
        let winners = RepsHistory.completedLogs(try rows(training["logs"]), programs: Set(live.keys))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let muscles = MuscleHistory(dates: LocalDates(calendar: calendar), exercises: exercises, completed: winners,
                                    library: library)
        let now = Date(timeIntervalSince1970: try XCTUnwrap(training["date"].number) / 1000)
        let week = muscles[muscles.start(at: now)], expected = cases["muscles"]
        XCTAssertEqual(week.sets, expected["sets"].int)
        XCTAssertEqual(week.unknownNames, names(expected["unknown"]["names"]))
        XCTAssertEqual(week.ranked, try rows(expected["muscles"]).map { $0["muscle"].text })
        for row in try rows(expected["muscles"]) {
            let muscle = try XCTUnwrap(row["muscle"].text)
            XCTAssertEqual(week[muscle].sets, row["sets"].number, muscle)
            XCTAssertEqual(Set(week[muscle].exercises), Set(names(row["exercises"])), muscle)
        }

        let histories = RepsHistory.histories(live: live, exercises: exercises, winners: winners)
        for c in try rows(cases["done"]) {
            let typed = try XCTUnwrap(c["typed"].text), metric = try XCTUnwrap(c["metric"].text)
            let label = "\(typed) · \(metric)"
            let done = DoneBefore.names(histories, typed: typed, metric: metric)
            XCTAssertEqual(DoneBefore.exact(histories, name: typed, metric: metric)?.name, c["known"].text, label)
            XCTAssertEqual(done.map { [$0.name, $0.metric] }, c["done"].elements?.map(names), label)
            XCTAssertEqual(library.match(typed).without(done.map(\.name)).suggestions.map(\.name),
                           names(c["suggestions"]), label)
        }
    }

    func testReportLinkMatchesWeb() throws {
        let reports = try rows(cases()["reports"])
        XCTAssertGreaterThan(reports.count, 5)
        for c in reports {
            let url: URL? = if c["raw"] == .null { ProblemReport.url() } else {
                SharedLibrary.parse(c["raw"]).flatMap { $0.canReport ? ProblemReport.url(about: $0) : nil }
            }
            XCTAssertEqual(url?.absoluteString, c["url"].text, c["raw"]["name"].text ?? "no exercise")
        }
        XCTAssertEqual(ExerciseLibrary.builtIn.find("bench press")?.canReport, false)
    }

    func testSharedHowToHasNoDemoOrSearch() throws {
        let library = try library(cases())
        let guide = try XCTUnwrap(ExerciseGuide.find("SYNTHETIC corner  twist", in: library))
        XCTAssertEqual(guide.setup, ["Wedge the bar in a corner."])
        XCTAssertEqual(guide.steps.count, 2)
        XCTAssertEqual(guide.cues, ["long arms"])
        XCTAssertEqual(guide.mistakes, ["Rounding your back."])
        XCTAssertNil(guide.demoSearchURL, "text a person wrote never goes to an external search")
        XCTAssertNil(guide.catalogKey)
        XCTAssertNil(ExerciseGuide.find("Synthetic sled row", in: library), "no how-to was written")
        XCTAssertNil(ExerciseGuide.find("Synthetic corner twist"))
        XCTAssertNotNil(ExerciseGuide.find("rdl", in: library)?.demoSearchURL)
        XCTAssertEqual(library.guidance(for: ["name": "Synthetic corner twist", "metric": "weight_reps"]),
                       .cues(exercise: "Synthetic corner twist", lines: ["long arms"]))
    }

    func testSuggestionsHoldOnlyWhatIsShared() throws {
        var draft = HowToDraft()
        draft[.steps] = "Go."
        var pick = MusclePick()
        pick.toggle("chest")
        let item = try XCTUnwrap(LibrarySuggestion(name: "  My   lift ", metric: "reps_only", pick: pick,
                                                   equipment: ["band"], howTo: draft.howTo))
        XCTAssertEqual(Set(try XCTUnwrap(item.recordValue.fields).keys),
                       ["name", "metric", "muscles", "mains", "equipment", "howto"])
        XCTAssertEqual(item.recordValue["name"], "My lift")
        XCTAssertEqual(LibrarySuggestion(item.recordValue)?.recordValue, item.recordValue)
        XCTAssertTrue(item.local.pending)
        XCTAssertEqual(item.local.shared?.id, "local:my lift")
        XCTAssertNil(LibrarySuggestion(name: "x", metric: "time"))
        XCTAssertNil(LibrarySuggestion(name: "A timer", metric: "interval"))

        // Suggestions the server doesn't have yet stay beside its list.
        let other = try XCTUnwrap(LibrarySuggestion(name: "Other lift", metric: "time"))
        let server = try XCTUnwrap(SharedLibrary.parse(["id": "1", "name": "MY LIFT", "metric": "time", "status": "approved",
                                                        "muscles": .array([]), "equipment": .array([])]))
        XCTAssertEqual(SharedLibrary.combine([server], waiting: [item, other]).map(\.name), ["MY LIFT", "Other lift"])
    }
}
