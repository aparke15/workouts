import XCTest

// Throwaway probe, never merged. Traces "Invalid frame dimension" to its caller.
@MainActor
final class ZFrameProbeTests: XCTestCase {
    private let app = XCUIApplication()
    private let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "probe").path

    private func launch(_ tag: String, _ env: [String: String] = [:]) {
        app.launchEnvironment = ["WORKOUT_TEST_ID": UUID().uuidString, "DYLD_INSERT_LIBRARIES": folder + "/hook.dylib",
                                 "PROBE_TRACE": folder + "/trace-\(tag).txt"].merging(env) { $1 }
        app.launchArguments = ["-checkOfflineLaunch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.staticTexts["home.title"].waitForExistence(timeout: 30))
        mark(tag, "launched")
    }
    private func mark(_ tag: String, _ step: String) {
        sleep(1)
        let url = URL(filePath: folder + "/trace-\(tag).txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + "STEP done: \(step)\n").write(to: url, atomically: false, encoding: .utf8)
    }
    private func tap(_ id: String) {
        let b = app.buttons[id].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 10), id); b.tap()
    }

    func testTimerEditorTwiceWithAndWithoutTheBar() {
        for (tag, env) in [("bar1", [:]), ("nobar1", ["PROBE_NOBAR": "1"]), ("bar2", [:]), ("nobar2", ["PROBE_NOBAR": "1"])] {
            launch(tag, env)
            tap("workout.timers"); mark(tag, "timers")
            tap("timers.Build a HIIT timer"); mark(tag, "editor")
            app.terminate()
        }
    }
    func testProgramAndTabs() {
        launch("tabs")
        for t in ["progress", "calendar", "account", "workout"] { tap("tab.\(t)"); mark("tabs", t) }
        app.terminate()
        launch("program")
        tap("workout.newProgram"); mark("program", "newProgram")
        let f = app.textFields["Program name"].firstMatch
        XCTAssertTrue(f.waitForExistence(timeout: 8)); f.tap(); mark("program", "keyboard")
        f.typeText("Timing"); tap("Next: edit program"); mark("program", "draft")
        app.terminate()
    }
}
