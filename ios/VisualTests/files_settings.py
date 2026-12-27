"""Prepare the file formats and settings overlay, or collect its captures.

    python3 -B ios/VisualTests/files_settings.py REF [--preferences]
    python3 -B ios/VisualTests/files_settings.py collect EXPORTED_ATTACHMENTS NEW_DIRECTORY
"""
import json
import re
import shutil
import sys
from pathlib import Path

from navigation import prepare_navigation
from prepare import HERE, replace


def prepare_files(ref, preferences_only=False):
    dest = prepare_navigation(ref)
    tests = dest / "ios/WorkoutGuyUITests/FilesSettingsVisualTests.swift"
    source = (HERE / tests.name).read_text(encoding="utf8")
    account = dest / "ios/WorkoutGuy/AccountView.swift"
    available = account.exists()
    if preferences_only and not available:
        raise ValueError("Expected the Account preferences screen")
    read_only = available and "elsewhere(preferences)" in account.read_text(encoding="utf8")
    for gate, enabled in (("FILES_SETTINGS", available), ("PREFERENCES_ONLY", preferences_only),
                          ("READ_ONLY_PREFERENCES", read_only)):
        if "#if " + gate not in source:
            raise ValueError(f"Expected {gate} gates")
        source = source.replace(gate, "true" if enabled else "false")
    tests.write_text(source, encoding="utf8")
    if available:
        # Position the real scroll views at section boundaries. Kinetic
        # swipes leave different rows half under the tab bar at large sizes.
        replace(account, "ScrollView {", "ScrollViewReader { reader in ScrollView {")
        replace(account, "preferencesCard.padding(.horizontal)", """
            preferencesCard.padding(.horizontal).id("preferences")
        """)
        replace(account, "units(preferences)", 'units(preferences).id("units")')
        if preferences_only:
            first = "elsewhere(preferences)" if read_only else "countdown(preferences)"
            replace(account, first, first + '.id("choices")')
            # Follow the choices as the accessibility audit reflows Dynamic Type.
            # At large sizes align the card's bottom just above the fixed tabs.
            replace(account, ".task(id: model.historyRevision)", """
            .onScrollGeometryChange(for: CGSize.self) { $0.contentSize } action: { _, _ in
                guard preferences != nil else { return }
                if size.isAccessibilitySize {
                    reader.scrollTo("preferences", anchor: .bottom)
                } else {
                    reader.scrollTo("choices", anchor: .top)
                }
            }
        }
        .task(id: model.historyRevision)""")
            return dest
        replace(account, ".task(id: model.historyRevision)", """
            .onChange(of: preferences, initial: true) {
                guard preferences != nil else { return }
                switch ProcessInfo.processInfo.environment["FILES_SCREEN"] {
                case "account" where size.isAccessibilitySize:
                    reader.scrollTo("preferences", anchor: .top)
                case "chosen":
                    reader.scrollTo("units", anchor: .top)
                default: break
                }
            }
        }
        .task(id: model.historyRevision)""")
        review = dest / "ios/WorkoutGuy/ProgramFilesView.swift"
        # Fit the workbook details, prioritizing the tab heading on smaller
        # viewports. Follow the section through changes in Dynamic Type.
        replace(review, "ScrollView {", "ScrollViewReader { reader in ScrollView {")
        replace(review, "@State private var review:", "@Environment(\\.dynamicTypeSize) private var size\n    @State private var review:")
        replace(review, "        }\n        if let sheetTabs {\n            reviewCard", '        }.id("counts")\n        if let sheetTabs {\n            reviewCard')
        replace(review, "ProgramSheetTabs(tabs: sheetTabs)\n            }", """
                ProgramSheetTabs(tabs: sheetTabs)
            }.id("workbook")""")
        replace(review, ".background(theme.base)\n                    }\n                } else {", """
                    .background(theme.base)
                    .defaultScrollAnchor(.bottom)
                    .onScrollGeometryChange(for: CGSize.self) { $0.contentSize } action: { _, _ in
                        reader.scrollTo(size.isAccessibilitySize ? "workbook" : "counts", anchor: .top)
                    }
                    }
                    }
                } else {""")
    return dest


def collect(source, output):
    # collect.py keeps the established prefixes. This harness has its own.
    output.mkdir()
    for case in json.loads((source / "manifest.json").read_text()):
        for attachment in case["attachments"]:
            name = attachment["suggestedHumanReadableName"].split("_")[0].removesuffix(".png")
            if not re.fullmatch(r"files-[a-z-]+", name):
                continue
            original = source / attachment["exportedFileName"]
            original.resolve().relative_to(source.resolve())
            with original.open("rb") as image, (output / (name + ".png")).open("xb") as copy:
                shutil.copyfileobj(image, copy)
    if not any(output.glob("*.png")):
        raise SystemExit("No capture attachments found")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "collect":
        collect(Path(sys.argv[2]), Path(sys.argv[3]))
    elif len(sys.argv) == 2:
        print(prepare_files(sys.argv[1]))
    elif len(sys.argv) == 3 and sys.argv[2] == "--preferences":
        print(prepare_files(sys.argv[1], preferences_only=True))
    else:
        raise SystemExit(__doc__)
