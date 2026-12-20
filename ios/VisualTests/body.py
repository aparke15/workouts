"""Seed only the disposable visual export, on the same local account in both revisions."""
import json
import sys
from navigation import prepare_navigation
from prepare import HERE, replace

BASE = "aa8b7c67058d46546caa0f24b56a33174211f7e0"


def prepare_body(ref):
    before = ref == "before"
    dest = prepare_navigation(BASE if before else ref)
    test = dest / "ios/WorkoutGuyUITests/BodyVisualTests.swift"
    source = (HERE / test.name).read_text(encoding="utf8")
    test.write_text(source.replace("#if BODY_SECTION", "#if false" if before else "#if true"), encoding="utf8")
    app = dest / "ios/WorkoutGuy"
    rows = []
    for entry in json.loads((HERE / "body.json").read_text()):
        row = dict(entry, id="w-" + entry["date"], createdAt=1800000000000, updatedAt=1800000000000)
        rows.append('                    _ = try tx.put(.bodyEntries, payload: #"' + json.dumps(row) + '"#)')
    target = "let loaded = try await writer.command(in: shown) { tx in"
    replace(app / "TrainingModel.swift", target, """
            if ProcessInfo.processInfo.environment["BODY_HISTORY"] == "populated" {
                try await writer.command(in: shown) { tx in
""" + "\n".join(rows) + """
                }
            }
            """ + target)
    section = "exercise-history" if before else "body-measurements"
    anchor = '.padding().id("' + section + '")'
    # Keep the empty journal at the bottom as Dynamic Type resizes the
    # muscle list above. A populated candidate has room for a top anchor.
    screen = app / "HistoryView.swift"
    replace(screen, "    let tab: WorkoutTab",
            "    let tab: WorkoutTab\n    @Environment(\\.dynamicTypeSize) private var captureSize")
    bottom = '}.padding().id("exercise-history")\n            }'
    replace(screen, bottom, bottom + """
            .defaultScrollAnchor(ProcessInfo.processInfo.environment["BODY_HISTORY"] == "empty" ? .bottom : nil, for: .sizeChanges)""")
    replace(screen, anchor, anchor + """
                    .task(id: captureSize) {
                        if ProcessInfo.processInfo.environment["BODY_HISTORY"] == "populated" {
                            await Task.yield()
                            reader.scrollTo("SECTION", anchor: .top)
                        }
                    }
                    .onAppear {
                        if ProcessInfo.processInfo.environment["BODY_HISTORY"] == "empty" {
                            reader.scrollTo("exercise-history", anchor: .bottom)
                        }
                    }""".replace("SECTION", section))
    return dest


if __name__ == "__main__":
    print(prepare_body(sys.argv[1]))
