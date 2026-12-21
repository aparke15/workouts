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
                    _ = try tx.addExercise(program: program, day: day, input: [
                        "name": "Row", "metric": "weight_reps", "defaultSets": 3, "repRange": "8-12",
                        "startWeight": 20, "restSeconds": 0,
                        "progression": ["type": "double_progression", "unit": "kg", "increment": .numeric(2.5)],
                    ], at(3))
                    if fixture != "program" {
                        try tx.startWorkout(program: program, day: day, week: 1, at(10))
                        let plan = try tx.trainingSnapshot().workout?.next?.id
                        if let plan { try tx.logSet(plan: plan, weight: 20, reps: 12, at(20)) }
                        if fixture == "finished" { _ = try tx.finishWorkout(at(30), skippingOpen: true) }
                    }
                }
            }
            """ + marker)
    return dest


if __name__ == "__main__":
    print(prepare_correction(sys.argv[1]))
