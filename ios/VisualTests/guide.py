"""Build a disposable exercise guide overlay from a local commit."""
import sys

from prepare import HERE, export_tree, replace

BASE = "64f521b7d710961b2f272e27a2abc647ec6c7072"


def prepare_guide(ref):
    before = ref == "before"
    dest = export_tree(BASE if before else ref, "guide")
    visual = dest / "ios/WorkoutGuyUITests/GuideVisualTests.swift"
    source = (HERE / visual.name).read_text(encoding="utf8")
    visual.write_text(source.replace("#if GUIDE_BASELINE", "#if true" if before else "#if false"),
                      encoding="utf8")
    root = dest / "ios/WorkoutGuy/WorkoutGuyApp.swift"
    replace(root, "checkingLaunch = TrainingDebug.checkOfflineLaunch()", """
        UIView.setAnimationsEnabled(false)
        checkingLaunch = TrainingDebug.checkOfflineLaunch()""")
    replace(root, ".environment(model)", """.environment(model)
            .preferredColorScheme(ProcessInfo.processInfo.environment["GUIDE_MODE"] == "light" ? .light : .dark)
            .scrollIndicators(.hidden)
            .transaction { $0.disablesAnimations = true }""")
    if not before:
        # Accessibility audits resize and re-present the sheet. Re-apply
        # the requested edge in that process only, including after resize.
        guide = dest / "ios/WorkoutGuy/ExerciseGuideView.swift"
        replace(guide, "    let guide: ExerciseGuide", """    let guide: ExerciseGuide
    private static var atEnd = false""")
        replace(guide, "            List {", "            ScrollViewReader { scroll in List {")
        replace(guide, '.accessibilityIdentifier("guide.name")', """.accessibilityIdentifier("guide.name")
                        .onTapGesture {
                            Self.atEnd = true
                            scroll.scrollTo("guide.end", anchor: .bottom)
                        }""")
        replace(guide, '.accessibilityIdentifier("guide.notice")',
                '.accessibilityIdentifier("guide.notice").id("guide.end")')
        replace(guide, ".scrollContentBackground(.hidden)", """.scrollContentBackground(.hidden)
            .onAppear {
                if Self.atEnd { scroll.scrollTo("guide.end", anchor: .bottom) }
            }
            }""")
    return dest


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: python3 ios/VisualTests/guide.py before|HEAD|<integrated commit>")
    print(prepare_guide(sys.argv[1]))
