import XCTest

final class HomeTests: XCTestCase {
    @MainActor
    func testLaunchWithoutHTTPRequests() {
        let app = XCUIApplication()
        app.launchArguments = ["-checkOfflineLaunch"]
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Network guard active")
        XCTAssertTrue(title.isHittable)
    }

    @MainActor
    func testLaunchShowsHome() {
        let app = XCUIApplication()
        app.launchEnvironment["WORKOUT_TEST_ID"] = UUID().uuidString
        app.launch()
        let title = app.staticTexts["home.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(title.isHittable)
        XCTAssertEqual(title.label, "workout guy")
    }
}
