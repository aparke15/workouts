"""Theme captures (#123): prepare a disposable export, collect, check or build a gallery.

python3 -B ios/VisualTests/theme.py prepare HEAD
python3 -B ios/VisualTests/theme.py collect EXPORTED_ATTACHMENTS NEW_DIRECTORY
python3 -B ios/VisualTests/theme.py check CANDIDATE [--references DIR]
python3 -B ios/VisualTests/theme.py gallery CANDIDATE --web WEB --out FILE.html
"""
import argparse
import json
import re
import shutil
import sys
from pathlib import Path

from prepare import HERE, export_tree, replace

STATES = ("list", "light", "system", "editor", "warning", "account")
NAMES = [f"theme-{state}-{size}.png" for size in ("default", "large") for state in STATES]
CUSTOM = '{"base":"#0b1220","ink":"#e8eefc","accent":"#ffaa00"}'


def prepare_theme(ref):
    dest = export_tree(ref, "theme")
    tests = dest / "ios/WorkoutGuyUITests"
    shutil.copyfile(HERE / "ThemeVisualTests.swift", tests / "ThemeVisualTests.swift")
    root = dest / "ios/WorkoutGuy/WorkoutGuyApp.swift"
    replace(root, "checkingLaunch = TrainingDebug.checkOfflineLaunch()", """
        UIView.setAnimationsEnabled(false)
        checkingLaunch = TrainingDebug.checkOfflineLaunch()""")
    # No preferredColorScheme here: the theme under test chooses the appearance.
    replace(root, ".environment(model)", """.environment(model)
            .scrollIndicators(.hidden)
            .transaction { $0.disablesAnimations = true }""")
    # Match the Files review’s large-type Preferences position.
    account = dest / "ios/WorkoutGuy/AccountView.swift"
    replace(account, "ScrollView {", "ScrollViewReader { reader in ScrollView {")
    replace(account, "preferencesCard.padding(.horizontal)", 'preferencesCard.padding(.horizontal).id("preferences")')
    replace(account, ".task(id: model.historyRevision)", """
            .onChange(of: preferences, initial: true) {
                guard preferences != nil, size.isAccessibilitySize,
                      ProcessInfo.processInfo.environment["THEME_SCREEN"] == "account" else { return }
                reader.scrollTo("preferences", anchor: .top)
            }
        }
        .task(id: model.historyRevision)""")
    marker = "let loaded = try await writer.command(in: shown) { tx in"
    replace(dest / "ios/WorkoutGuy/TrainingModel.swift", marker, """
            if let fixture = ProcessInfo.processInfo.environment["THEME_FIXTURE"], fixture != "default" {
                try await writer.command(in: shown) { tx in
                    let colors = fixture == "custom" ? ##",\"customTheme\":%s"## : ""
                    let row = #"{"id":"settings","theme":"\\#(fixture)","createdAt":1800000000000,"updatedAt":1800000000000"#
                        + colors + "}"
                    _ = try tx.put(.accountSettings, payload: row)
                }
            }
            """.replace("%s", CUSTOM) + marker)
    return dest


def collect(source, output):
    output.mkdir()
    for case in json.loads((source / "manifest.json").read_text()):
        for attachment in case["attachments"]:
            name = attachment["suggestedHumanReadableName"].split("_")[0].removesuffix(".png")
            if not re.fullmatch(r"theme-[a-z]+-(default|large)", name):
                continue
            original = source / attachment["exportedFileName"]
            original.resolve().relative_to(source.resolve())
            with original.open("rb") as image, (output / (name + ".png")).open("xb") as copy:
                shutil.copyfileobj(image, copy)
    found = sorted(p.name for p in output.glob("*.png"))
    if found != sorted(NAMES):
        raise SystemExit(f"Expected {len(NAMES)} theme captures, found {found}")


def compare(candidate, references):
    from gallery import difference, inventory, read
    inventory(candidate, NAMES)
    inventory(references, NAMES)
    failures = [n for n in NAMES if difference(read(references / n), read(candidate / n))[1]]
    if failures:
        raise SystemExit(f"Changed: {', '.join(failures)}")
    print(f"All {len(NAMES)} theme captures match {references}")


def gallery(candidate, web, out):
    from gallery import inventory, picture, read
    inventory(candidate, NAMES)
    inventory(web, NAMES)
    rows = [f'<section><h2>{n[6:-4].replace("-", " ").title()}</h2><div>'
            + picture("Web", read(web / n)) + picture("iPhone", read(candidate / n)) + "</div></section>"
            for n in NAMES]
    out.write_text("""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Themes review</title>
<style>body{font:15px system-ui;margin:16px;background:#111;color:#eee}div{display:flex;gap:12px;flex-wrap:wrap}
figure{margin:0}img{width:260px;border:1px solid #444}</style>
<h1>Themes review</h1><p>List opens on Midnight (the default), Light on Paper, System under the pinned light
appearance, Editor and Account on a synthetic custom theme, Warning on unreadable gray colors.</p>"""
                   + "".join(rows), encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("prepare").add_argument("ref")
    c = sub.add_parser("collect")
    c.add_argument("source", type=Path)
    c.add_argument("output", type=Path)
    k = sub.add_parser("check")
    k.add_argument("candidate", type=Path)
    k.add_argument("--references", type=Path, default=HERE / "ThemeReferences")
    g = sub.add_parser("gallery")
    g.add_argument("candidate", type=Path)
    g.add_argument("--web", type=Path, required=True)
    g.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "prepare":
        print(prepare_theme(args.ref))
    elif args.command == "collect":
        collect(args.source, args.output)
    elif args.command == "check":
        compare(args.candidate, args.references)
    else:
        gallery(args.candidate, args.web, args.out)


if __name__ == "__main__":
    sys.exit(main())
