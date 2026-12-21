"""Seed a synthetic template or a long scratch program in a disposable app export."""
import shutil
import sys

from navigation import prepare_navigation
from prepare import HERE, replace


def prepare_program(ref):
    dest = prepare_navigation(ref)
    tests = dest / "ios/WorkoutGuyUITests/ProgramEditingVisualTests.swift"
    shutil.copyfile(HERE / tests.name, tests)
    available = (dest / "ios/WorkoutGuy/ProgramWeekPicker.swift").exists()
    replace(tests, "#if PROGRAM_EDITING", "#if true" if available else "#if false")
    marker = "let loaded = try await writer.command(in: shown) { tx in"
    replace(dest / "ios/WorkoutGuy/TrainingModel.swift", marker, """
            if let fixture = ProcessInfo.processInfo.environment["PROGRAM_FIXTURE"] {
                try await writer.command(in: shown) { tx in
                    let long = fixture == "long"
                    let source: DraftSource = long ? .scratch(weeks: 104, type: .strength) : .builtIn
                    let id = try tx.beginDraft(name: long ? "Two years" : DraftSource.builtInName,
                        from: source, reviewing: tx.programLineup(), TrainingWrite(at: 1800000000000, ids: RandomIDs()))
                    try tx.finishDraft(id, makeActive: true, reviewing: tx.programLineup(),
                        TrainingWrite(at: 1800000000001, ids: RandomIDs()))
                }
            }
            """ + marker)
    return dest


if __name__ == "__main__":
    print(prepare_program(sys.argv[1]))
