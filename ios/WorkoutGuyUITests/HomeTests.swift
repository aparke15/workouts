import XCTest

final class HomeTests: XCTestCase {
    @MainActor
    func testLaunchShowsHome() {
        let app = XCUIApplication()
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(title.isHittable)
        XCTAssertEqual(title.label, "workout guy")
    }
}
