"""Seed synthetic workout corrections in a disposable app export, never a working checkout."""
import shutil
import sys

from navigation import prepare_navigation
from prepare import HERE, replace


def prepare_correction(ref):
    dest = prepare_navigation(ref)
    tests = dest / "ios/WorkoutGuyUITests/WorkoutCorrectionVisualTests.swift"
    shutil.copyfile(HERE / tests.name, tests)
    # Hold the Undo bar for the whole capture instead of five seconds.
    replace(dest / "ios/WorkoutGuy/WorkoutCorrectionViews.swift",
            "try? await Task.sleep(for: .seconds(receipt == nil ? 3 : 5))",
            "try? await Task.sleep(for: .seconds(600))")
    # Reveal the changed day at a stable boundary on both passes. A kinetic
    # swipe can leave the last goal or the next action under the tab bar.
    home = dest / "ios/WorkoutGuy/ProgramView.swift"
    replace(home, "programContainer(combined: combined) {", "ScrollViewReader { reader in programContainer(combined: combined) {")
    replace(home, "            OneOffButton()\n        }\n        .onChange(of: browsing)", '            OneOffButton().id("dayEnd")\n        }\n        .onChange(of: browsing)')
    replace(home, ".onChange(of: browsing)", """
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
            if model.corrections.notice != nil { reader.scrollTo("dayEnd", anchor: .bottom) }
        }
        .onChange(of: model.corrections.notice) {
            if model.corrections.notice != nil { reader.scrollTo("dayEnd", anchor: .bottom) }
        }
        }
        .onChange(of: browsing)""")
    # The underlying list is visible through the translucent top edge
    # of the correction sheet. Settle it on the disclosure after expanding.
    logger = dest / "ios/WorkoutGuy/WorkoutView.swift"
    replace(logger, "List {\n            sessionHeader", "ScrollViewReader { reader in List {\n            sessionHeader")
    replace(logger, '.accessibilityIdentifier("workout.order")', '.id("order").accessibilityIdentifier("workout.order")')
    replace(logger, ".contentMargins(.top, 4, for: .scrollContent)", """
        .contentMargins(.top, 4, for: .scrollContent)
        .onChange(of: showOrder) { if showOrder { reader.scrollTo("order", anchor: .top) } }
        }""")
    marker = "let loaded = try await writer.command(in: shown) { tx in"
    replace(dest / "ios/WorkoutGuy/TrainingModel.swift", marker, """
            if let fixture = ProcessInfo.processInfo.environment["CORRECTION_FIXTURE"] {
                try await writer.command(in: shown) { tx in
                    func at(_ offset: Int64) -> TrainingWrite {
                        TrainingWrite(at: 1799999000000 + offset, ids: RandomIDs())
                    }
                    let program = try tx.createProgram(name: "Timing", weeks: 6, at(0))
                    try tx.activate(program, at(1))
                    let day = try tx.addDay(program: program, name: "Pull", at(2))
                    let exercise: RecordValue = fixture == "interval" ? PhoneMetric.interval.exerciseInput(
                        name: "Morning circuit", sets: 3, range: "", restSeconds: 0, unit: "kg",
                        increment: nil, progression: "double_progression", startWeight: nil, repsPerSide: nil,
                        lastSet: "", notes: "", timer: [
                            "repeat": 1, "restBetween": 0, "blocks": .array([["kind": "amrap", "time": 480]]),
                        ]) : [
                        "name": fixture == "swap" ? "Lat pulldown" : "Row",
                        "metric": "weight_reps", "defaultSets": 3, "repRange": "8-12",
                        "startWeight": 20, "restSeconds": 0,
                        "progression": ["type": "double_progression", "unit": "kg", "increment": .numeric(2.5)],
                    ]
                    let exerciseID = try tx.addExercise(program: program, day: day, input: exercise, at(3))
                    if fixture != "program" {
                        try tx.startWorkout(program: program, day: day, week: 1, at(10))
                        if fixture == "swap", let target = try tx.trainingSnapshot().target {
                            try tx.quickSwap(target, exercise: exerciseID, name: "pull-up negatives",
                                             startWeight: 30, at(15))
                        }
                        let view = try tx.trainingSnapshot()
                        if let plan = view.workout?.next?.id, let target = view.target {
                            if fixture == "interval" {
                                try tx.logSet(target: target, plan: plan, interval: .amrap(rounds: 4, extraReps: 2), at(20))
                            } else { try tx.logSet(plan: plan, weight: fixture == "swap" ? 30 : 20, reps: 12, at(20)) }
                        }
                        if fixture == "finished" || fixture == "swap" {
                            _ = try tx.finishWorkout(at(30), skippingOpen: true)
                        }
                        if fixture == "swap" { try tx.startWorkout(program: program, day: day, week: 2, at(40)) }
                    }
                }
            }
            """ + marker)
    return dest


if __name__ == "__main__":
    print(prepare_correction(sys.argv[1]))
