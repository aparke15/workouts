"""Build an offline review gallery or check candidate PNGs against approved references."""
import argparse
import base64
from io import BytesIO
from pathlib import Path

from PIL import Image, ImageChops

NAMES = [f"controls-{state}-{mode}-{size}.png"
         for state in ("empty", "typical", "long")
         for mode in ("dark", "light")
         for size in ("default", "large", "large-actions")]


def inventory(folder, names):
    found = {p.name for p in folder.glob("*.png")}
    if found != set(names):
        raise SystemExit(f"{folder}: missing {sorted(set(names)-found)}, extra {sorted(found-set(names))}")


def read(path):
    with Image.open(path) as image:
        if image.format != "PNG" or image.size != (1170, 2532):
            raise SystemExit(f"Expected a 390 by 844 point PNG at 3x: {path}")
        return image.convert("RGB")


def difference(left, right):
    r, g, b = ImageChops.difference(left, right).split()
    mask = ImageChops.lighter(r, ImageChops.lighter(g, b)).point(lambda x: 255 if x else 0)
    return mask, mask.histogram()[255]


def picture(title, image):
    data = BytesIO()
    image.save(data, "PNG")
    encoded = base64.b64encode(data.getvalue()).decode()
    return f'<figure><figcaption>{title}</figcaption><img alt="{title}" src="data:image/png;base64,{encoded}"></figure>'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--references", type=Path)
    parser.add_argument("--gallery", type=Path)
    parser.add_argument("--before", type=Path)
    parser.add_argument("--web", type=Path)
    parser.add_argument("--navigation", action="store_true", help="Review the four tabs and timers")
    parser.add_argument("--muscles", action="store_true", help="Compare the four squat Progress captures")
    parser.add_argument("--guides", action="store_true", help="Review offline exercise guides")
    parser.add_argument("--weekly", action="store_true", help="Review weekly Progress and the selectable history")
    parser.add_argument("--body", action="store_true", help="Review private body measurements")
    parser.add_argument("--program", action="store_true", help="Review week navigation and program editing")
    parser.add_argument("--exercise", action="store_true", help="Review exercise histories and personal records")
    args = parser.parse_args()
    if sum([args.exercise, args.program, args.guides, args.body, args.weekly, args.navigation or args.muscles]) > 1:
        parser.error("Choose only one gallery")
    if args.muscles and not (args.gallery or args.references):
        parser.error("The squat fixture needs an explicit --references directory or --gallery")
    names = NAMES
    weekly_defaults = args.weekly and not (args.gallery or args.references)
    title = "Set controls review"
    note = "The empty state shows suggested values."
    if args.exercise:
        if args.references is None:
            args.references = Path(__file__).parent / "ExerciseReferences"
        names = [f"exercise-{state}-{mode}-{size}.png"
                 for mode in ("dark", "light") for size in ("default", "large")
                 for state in ("list", "squat", "volume", "hold", "rounds", "long", "warm")]
        title = "Exercise history and personal records"
        note = ("The earlier app only offered a list of sets. The new sheets cover six synthetic weeks, "
                "including timed holds, intervals and an exercise with only warm-ups.")
    if args.program:
        if args.references is None:
            args.references = Path(__file__).parent / "ProgramReferences"
        names = [f"program-{state}-{mode}-{size}.png"
                 for mode in ("dark", "light") for size in ("default", "large")
                 for state in ("current", "weeks", "future", "long", "editor", "day")]
        title = "Program editing and week navigation"
        note = ("Current and Future compare weeks 1 and 3 of a six-week plan. Long opens a 104-week plan. "
                "Before shows the old Workout screen where week selection was unavailable, "
                "the program list for Editor, and the expanded day for Day.")
    if args.body:
        if args.references is None:
            args.references = Path(__file__).parent / "BodyReferences"
        names = [f"body-{state}-{mode}-{size}.png"
                 for state in ("empty", "populated") for mode in ("dark", "light")
                 for size in ("default", "large")]
        title = "Body measurements review"
        note = "Before ends at exercise history. Populated uses seven synthetic days, including one body-fat-only day."
    if args.weekly:
        if weekly_defaults:
            args.references = Path(__file__).parent / "WeeklyReferences"
        names = [f"weekly-{state}-{mode}-{size}.png"
                 for state in ("progress", "squat", "selected", "duration") for mode in ("dark", "light")
                 for size in ("default", "large")]
        title = "Weekly Progress review"
        note = "Progress uses Press. Squat shows the muscle map. Selected shows time two weeks ago. Duration compares 1h 15m this week with 3h last week."
    if args.guides:
        names = [f"guide-{state}-{mode}-{size}-{edge}.png"
                 for state in ("typical", "long") for mode in ("dark", "light")
                 for size in ("default", "large") for edge in ("top", "end")]
        title = "Exercise guide review"
        note = "Before shows the prior exercise editor with coaching cues. After shows the new guide sheet."
        if args.references is None:
            args.references = Path(__file__).parent / "GuideReferences"
    if args.navigation or args.muscles:
        names = [f"navigation-{page}-{mode}-{size}.png"
                 for page in ("workout", "progress", "calendar", "account", "timers")
                 for mode in ("dark", "light") for size in ("default", "large")]
        if args.muscles:
            names = [n for n in names if n.startswith("navigation-progress-")]
        title = "Muscle map review" if args.muscles else "Navigation review"
        note = ("Both iPhone captures use 3 sets of dumbbell back squat. Web starts at the muscle section."
                if args.muscles else "Review Progress and the four offline tabs with their approved native references.")
        if args.references is None:
            args.references = Path(__file__).parent / "NavigationReferences"
    if args.references is None:
        args.references = Path(__file__).parent / "References"
    if args.gallery and not (args.before and args.web):
        parser.error("Gallery needs --before and --web")
    inventory(args.candidate, names)
    if args.gallery:
        inventory(args.before, names)
        inventory(args.web, names)
    elif weekly_defaults:
        inventory(args.references, [n for n in names if not n.startswith("weekly-progress-")])
    else:
        inventory(args.references, names)

    rows = []
    failures = []
    for name in names:
        candidate = read(args.candidate / name)
        reference = (args.before if args.gallery else args.references) / name
        if weekly_defaults and name.startswith("weekly-progress-"):
            reference = args.references.parent / "NavigationReferences" / name.replace("weekly-", "navigation-", 1)
        baseline = read(reference)
        mask, count = difference(baseline, candidate)
        if count:
            failures.append(name)
        if args.gallery:
            images = [("Web", read(args.web / name)), ("iPhone before", baseline),
                      ("iPhone after", candidate), ("Changed pixels", mask)]
            rows.append(f'<section><h2>{name.split("-", 1)[1][:-4].replace("-", " ").title()} &middot; {count:,} changed pixels</h2>'
                        + '<div>' + ''.join(picture(*pair) for pair in images) + '</div></section>')
    if args.gallery:
        args.gallery.write_text("""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>REVIEW_TITLE</title><style>
body{font:16px system-ui;color:#fafafa;background:#141414;margin:2vw}
h2{font-size:18px}section{padding:1rem 0;border-top:1px solid #555;break-inside:avoid}
div{display:grid;grid-template-columns:repeat(4,minmax(275px,1fr));gap:12px;overflow:auto}
figure{margin:0}figcaption{margin-bottom:.6em;color:#ccc}img{width:100%;display:block}
</style><h1>REVIEW_TITLE</h1>
<p>390 &times; 844 at 3&times;. White marks changed pixels between native builds.
Large uses 165% root text on web and Accessibility 1 on iPhone.
REVIEW_NOTE Native acceptance requires separate approval.</p>
""".replace("REVIEW_TITLE", title).replace("REVIEW_NOTE", note) + "".join(rows) + "</html>", encoding="utf8")
        print("Review gallery written. Run without --gallery for the reference check.")
    elif failures:
        raise SystemExit("Snapshot differences require review: " + ", ".join(failures))
    else:
        print(f"All {len(names)} native snapshots matched.")


if __name__ == "__main__":
    main()
