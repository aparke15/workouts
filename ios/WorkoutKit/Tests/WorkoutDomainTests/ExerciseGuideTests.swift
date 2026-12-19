import Foundation
import XCTest
@testable import WorkoutDomain

final class ExerciseGuideTests: XCTestCase {
    func testEveryBuiltInHasOfflineInstructionsAndCanonicalSearch() throws {
        let entries = ExerciseLibrary.builtIn.entries
        XCTAssertEqual(entries.count, 742)
        for entry in entries {
            let guide = try XCTUnwrap(ExerciseGuide.find(entry.name), entry.name)
            XCTAssertEqual(guide.entry, entry)
            XCTAssertEqual(guide.catalogKey, ExerciseLibrary.key(entry.name))
            for section in [guide.setup, guide.steps, guide.cues, guide.mistakes] {
                XCTAssertFalse(section.isEmpty, entry.name)
            }
            let url = try XCTUnwrap(guide.demoSearchURL)
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "www.youtube.com")
            XCTAssertEqual(url.path, "/results")
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                           [URLQueryItem(name: "search_query", value: entry.name + " exercise form")])
        }
    }

    func testAliasUsesCanonicalGuideAndFreeTextNeverBecomesASearch() throws {
        let guide = try XCTUnwrap(ExerciseGuide.find("  RDL\t"))
        XCTAssertEqual(guide, ExerciseGuide.find("romanian deadlift"))
        XCTAssertEqual(guide.catalogKey, "romanian deadlift")
        XCTAssertEqual(guide.steps.count, 3)
        XCTAssertNil(ExerciseGuide.find("RDL & private notes"))
        XCTAssertNil(ExerciseGuide.find("romanian dead"))
        XCTAssertNil(ExerciseGuide.find(""))
    }
}
