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
    # Scroll after the asynchronous account read has produced a real
    # chart. Scrolling to the placeholder can leave the chart offscreen.
    screen = app / "HistoryView.swift"
    if before:
        target = '}.padding().id("exercise-history")'
        replace(screen, target, target + """
                .onAppear { reader.scrollTo("exercise-history", anchor: .bottom) }""")
    else:
        bottom = '}.padding().id("exercise-history")\n            }'
        replace(screen, bottom, bottom + """
            .defaultScrollAnchor(ProcessInfo.processInfo.environment["BODY_HISTORY"] == "empty" ? .bottom : nil, for: .sizeChanges)""")
        target = 'BodyMeasurementsView { reader.scrollTo("body.notice", anchor: .center) }'
        replace(screen, target, """BodyMeasurementsView(revealNotice: {}, position: { populated in
                    if populated { reader.scrollTo("body-measurements", anchor: .top) }
                    else { reader.scrollTo("exercise-history", anchor: .bottom) }
                })""")
        journal = app / "BodyMeasurementsView.swift"
        replace(journal, "    let revealNotice: () -> Void",
                "    let revealNotice: () -> Void\n    let position: (Bool) -> Void")
        replace(journal, 'BodyTrendChart(points: trend.chartPoints, unit: unit)', """
                BodyTrendChart(points: trend.chartPoints, unit: unit)
                    .task(id: size) {
                        await Task.yield()
                        position(true)
                    }""")
        empty = '.accessibilityIdentifier("body.empty")'
        replace(journal, empty, empty + '.onAppear { position(false) }')
    return dest


if __name__ == "__main__":
    print(prepare_body(sys.argv[1]))
