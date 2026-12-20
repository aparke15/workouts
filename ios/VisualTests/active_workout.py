"""Build the active-logger visual export. Store fixtures exist only in this disposable tree."""
import sys

from prepare import HERE, prepare, replace


def active_export(ref):
    dest = prepare(ref)
    tests = dest / "ios/WorkoutGuyUITests"
    suite = tests / "ControlsVisualTests.swift"
    # Attach the exact frame the analyzer sees, with the same assertions on both passes.
    replace(suite, """        if auditing {
            try app.performAccessibilityAudit()
            return
        }
""", "")
    replace(suite, "                activity.add(attachment)", """                activity.add(attachment)
                if auditing { try app.performAccessibilityAudit() }""")
    anchor = "let frame = XCUIScreen.main.screenshot().pngRepresentation"
    replace(suite, anchor, '''do {
                            // The iOS 27 home indicator can change on first reactivation.
                            XCUIDevice.shared.press(.home)
                            app.activate()
                            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
                            try waitForStableFrame()
                        }
                        ''' + anchor)
    # The active row now includes the disclosures. Only scroll to reach
    # actions outside the viewport. Assert both complete targets in both trees.
    tap = 'app.descendants(matching: .any)["home.title"].tap()'
    replace(suite, tap, """let skip = app.buttons["workout.skip"]
                            let bottom = app.frame.maxY - 34
                            if !skip.isHittable || skip.frame.maxY > bottom || !log.isHittable {
                                """ + tap + """
                            }""")
    action = 'try record(name + "-actions", app: app, activity: activity, auditing: auditing)'
    replace(suite, action, """XCTAssertTrue(skip.isHittable)
                            XCTAssertLessThanOrEqual(max(skip.frame.maxY, log.frame.maxY), bottom)
                            """ + action)
    with suite.open("a", encoding="utf8") as swift:
        swift.write((HERE / "ActiveWorkoutVisualTests.swift").read_text())
    fixture = tests / "ControlsFixture.swift"
    source = fixture.read_text()
    start = source.index('        tap("Start one-off workout")')
    end = source.index('        XCTAssertTrue(app.textFields["actual.reps"]', start)
    fixture.write_text(source[:start] + source[end:])
    replace(fixture, "        app.launch()", """        app.launchEnvironment["ACTIVE_SEED"] = exercise == "strength-a" ? exercise : state.rawValue
        app.launch()""")
    # Match ControlsFixture.open using the same store commands as the editor.
    # Exercise drafts, steppers, Swap and scrolling still use the real controls.
    marker = "let loaded = try await writer.command(in: shown) { tx in"
    replace(dest / "ios/WorkoutGuy/TrainingModel.swift", marker, """
            if let seed = ProcessInfo.processInfo.environment["ACTIVE_SEED"] {
                try await writer.command(in: shown) { tx in
                    let stamp = TrainingWrite(at: 1800000000000, ids: RandomIDs())
                    if seed == "strength-a" {
                        let id = try tx.beginDraft(name: DraftSource.builtInName, from: .builtIn,
                            reviewing: tx.programLineup(), stamp)
                        try tx.finishDraft(id, makeActive: true, reviewing: tx.programLineup(), stamp)
                        guard let first = try tx.trainingProgram(id).progress.days.first else {
                            throw StoreError.invalidRecord
                        }
                        try tx.startWorkout(program: id, day: first.id, week: 1, stamp)
                    } else {
                        try tx.startOneOff(name: "", stamp)
                        guard let target = try tx.trainingSnapshot().target else { throw StoreError.invalidRecord }
                        let long = seed == "long"
                        let metric: PhoneMetric = long ? .repsOnly : .weighted
                        let input = metric.exerciseInput(
                            name: long ? "Slow tempo glute bridge with controlled lowering and overhead reach" : "Press",
                            sets: 3, range: long ? "8-15" : "8-12", restSeconds: 90, unit: "kg",
                            increment: 2.5, progression: "double_progression", startWeight: long ? nil : 20,
                            repsPerSide: nil, lastSet: "", notes: "")
                        try tx.addWorkoutExercise(target, input: input, stamp)
                    }
                }
            }
            """ + marker)
    return dest


if __name__ == "__main__":
    print(active_export(sys.argv[1]))
