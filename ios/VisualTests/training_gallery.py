"""Compare offline training captures against references or build a local, self-contained review page."""
import argparse
import base64
import hashlib
import json
import re
from io import BytesIO
from pathlib import Path

from gallery import difference, inventory, read

HERE = Path(__file__).resolve().parent
GROUPS = [
    ("exercise", "Exercise history", [
        ("list", "Exercise list",
         "Search by name or alias, then narrow the results by exercise type or date."),
        ("squat", "Estimated one-rep max",
         "Back squat over six weeks. Select a point or use the arrows to step through sessions."),
        ("volume", "Training volume",
         "The same squat sessions, with weight multiplied by reps across the work sets."),
        ("hold", "Timed holds",
         "The longest Plank in each session is shown in seconds."),
        ("rounds", "Rounds and extra reps",
         "Extra reps stay with the rounds they completed in that session."),
        ("long", "Long exercise names",
         "A reps-only movement with a longer title. Check the line wrapping at both text sizes."),
        ("warm", "Warm-ups only",
         "Warm-ups appear in sessions and contribute no personal records."),
    ]),
    ("correction", "Workout corrections", [
        ("set", "Correct a running set",
         "Row, week 1. Change the weight, reps or set type, or clear the result."),
        ("history", "Correct a finished set",
         "The first set was logged and the other two skipped. Open the same result after finishing early."),
        ("interval", "Correct an interval",
         "Morning circuit with four rounds and two extra reps. Editing the result keeps the original timer."),
        ("swap", "Swap with the last weight",
         "Week 2 of Lat pulldown. Swap to pull-up negatives at the previous 30 kg, or choose another weight."),
        ("settings", "Change an exercise",
         "Three sets of Row. Review set count, side conventions and permanent replacement."),
        ("notice", "Add one set",
         "Four sets for this week. The iPhone also offers Undo for five seconds."),
    ]),
    ("files", "Files and settings", [
        ("account", "Preferences",
         "Select a unit for future weigh-ins and new exercises. Existing exercises keep their original units."),
        ("chosen", "Calendar marks",
         "Kilograms and the flame emoji are selected. You can also choose a color or enter another emoji."),
        ("calendar-emoji", "Calendar with an emoji",
         "One workout on January 15, marked with the selected flame."),
        ("calendar-color", "Calendar with a dot",
         "The same workout with the blue dot selected."),
        ("review", "Spreadsheet import",
         "The web has imported this two-week workbook. The iPhone shows the same two tabs before you save."),
    ]),
    ("theme", "Themes", [
        ("list", "Dark themes",
         "Midnight is the default. Choose a built-in theme or create one of your own."),
        ("light", "Light themes",
         "Paper and the other light themes."),
        ("system", "Follow the phone",
         "System follows the device appearance. This comparison uses a phone in light mode."),
        ("editor", "Custom colors",
         "A navy background with a custom amber accent and a live preview."),
        ("warning", "Contrast warning",
         "The editor explains why this combination is hard to read."),
        ("account", "Account with a custom theme",
         "How the custom palette looks across Account."),
    ]),
]


def matrix(preferences_only=False):
    groups = [("files", "Account preferences", [
        ("preferences", "Countdown and Workout layout",
         "Account now lets you select the 10-second countdown and Combined view. The previous build only showed the defaults."),
    ])] if preferences_only else GROUPS
    for prefix, section, states in groups:
        modes = ("auto",) if prefix == "theme" else ("dark", "light")
        for mode in modes:
            for size in ("default", "large"):
                suffix = size if mode == "auto" else f"{mode}-{size}"
                for index, (state, title, detail) in enumerate(states, 1):
                    key = f"{prefix}-{state}-{suffix}"
                    # The earlier app has no chooser, corrections or workbook preview.
                    before = None
                    if prefix == "exercise" or preferences_only:
                        before = key
                    elif prefix == "files" and state != "review":
                        old = "calendar" if state.startswith("calendar") else "account"
                        before = f"files-{old}-{suffix}"
                    yield dict(section=section, key=key, state=state, title=title, detail=detail,
                               mode=mode, size=size, num=index), before


def check(candidate, references, preferences_only=False):
    """Fail on missing, extra or changed renders. Never write to the reference directory."""
    names = [row["key"] + ".png" for row, _ in matrix(preferences_only)]
    inventory(candidate, names)
    inventory(references, names)
    failures = []
    for name in names:
        actual, expected = read(candidate / name), read(references / name)
        if actual.tobytes() != expected.tobytes():
            _, count = difference(expected, actual)
            failures.append(f"{name} ({count} changed pixels)")
    if failures:
        raise SystemExit("Review changes before approving references:\n" + "\n".join(failures))
    print(f"{len(names)} matching native renders")


def review(candidate, before, web, revision, output, preferences_only=False):
    if not re.fullmatch("[0-9a-f]{7,40}", revision):
        raise ValueError("Expected the Git revision under review")
    comparisons = list(matrix(preferences_only))
    names = [row["key"] + ".png" for row, _ in comparisons]
    for folder in (candidate, web):
        inventory(folder, names)
    inventory(before, {name + ".png" for _, name in comparisons if name})

    bank, urls, rows, records = {}, [], [], {}

    def encode(raw):
        digest = hashlib.sha256(raw).hexdigest()
        if digest not in bank:
            bank[digest] = len(urls)
            urls.append("data:image/png;base64," + base64.b64encode(raw).decode())
        return bank[digest], digest

    for row, prior in comparisons:
        key = row["key"]
        slots, hashes = [], {}
        for role, folder, name in (("before", before, prior), ("after", candidate, key), ("web", web, key)):
            if name is None:
                slots.append(None)
                continue
            path = folder / (name + ".png")
            frame = read(path)
            if role == "before":
                baseline = frame
            elif role == "after":
                rendered = frame
            slot, hashes[role] = encode(path.read_bytes())
            slots.append(slot)
        changed = mask_slot = None
        if prior:
            mask, changed = difference(baseline, rendered)
            out = BytesIO()
            mask.convert("1").save(out, "PNG")
            mask_slot, _ = encode(out.getvalue())
        records[key] = hashes
        rows.append(dict(row, source=revision[:8], photos=[*slots, mask_slot], changed=changed))

    fingerprint = hashlib.sha256(json.dumps(records, sort_keys=True).encode()).hexdigest()[:14]
    template = (HERE / "training_review.html").read_text(encoding="utf8")
    page = template.replace("BUILD_SHA", fingerprint).replace(
        "CAPTURE_ROWS", json.dumps(rows, separators=(",", ":")).replace("<", r"\u003c")
    ).replace("CAPTURE_BANK", json.dumps(urls, separators=(",", ":")))
    output.write_text(page, encoding="utf8")
    manifest = output.with_name(output.stem + "-inventory.json")
    manifest.write_text(json.dumps(records, indent=2) + "\n", encoding="utf8")
    print(f"{len(rows)} comparisons, {len(urls)} unique images. Wrote {output} and {manifest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    gate = sub.add_parser("check")
    gate.add_argument("candidate", type=Path)
    gate.add_argument("--references", type=Path)
    gate.add_argument("--preferences", action="store_true", help="Check the four Account preferences only")
    build = sub.add_parser("review")
    for arg in ("candidate", "before", "web", "output"):
        build.add_argument(arg, type=Path)
    build.add_argument("--revision", required=True)
    build.add_argument("--preferences", action="store_true", help="Compare the four Account preference captures only")
    args = parser.parse_args()
    if args.action == "check":
        folder = HERE / "TrainingReferences"
        if args.preferences:
            folder = folder / "preferences"
        check(args.candidate, args.references or folder, args.preferences)
    else:
        review(args.candidate, args.before, args.web, args.revision, args.output, args.preferences)
