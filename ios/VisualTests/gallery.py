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


def inventory(folder):
    found = {p.name for p in folder.glob("*.png")}
    if found != set(NAMES):
        raise SystemExit(f"{folder}: missing {sorted(set(NAMES)-found)}, extra {sorted(found-set(NAMES))}")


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
    parser.add_argument("--references", type=Path, default=Path(__file__).parent / "References")
    parser.add_argument("--gallery", type=Path)
    parser.add_argument("--before", type=Path)
    parser.add_argument("--web", type=Path)
    args = parser.parse_args()
    if args.gallery and not (args.before and args.web):
        parser.error("Gallery needs --before and --web")
    inventory(args.candidate)
    if args.gallery:
        inventory(args.before)
        inventory(args.web)
    else:
        inventory(args.references)

    rows = []
    failures = []
    for name in NAMES:
        candidate = read(args.candidate / name)
        baseline = read((args.before if args.gallery else args.references) / name)
        mask, count = difference(baseline, candidate)
        if count:
            failures.append(name)
        if args.gallery:
            images = [("Web", read(args.web / name)), ("iPhone before", baseline),
                      ("iPhone after", candidate), ("Changed pixels", mask)]
            rows.append(f'<section><h2>{name[9:-4].replace("-", " ").title()} &middot; {count:,} changed pixels</h2>'
                        + '<div>' + ''.join(picture(*pair) for pair in images) + '</div></section>')
    if args.gallery:
        args.gallery.write_text("""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Set controls review</title><style>
body{font:16px system-ui;color:#fafafa;background:#141414;margin:2vw}
h2{font-size:18px}section{padding:1rem 0;border-top:1px solid #555;break-inside:avoid}
div{display:grid;grid-template-columns:repeat(4,minmax(275px,1fr));gap:12px;overflow:auto}
figure{margin:0}figcaption{margin-bottom:.6em;color:#ccc}img{width:100%;display:block}
</style><h1>Set controls review</h1>
<p>390 &times; 844 at 3&times;. White marks changed pixels between native builds.
Large uses 165% root text on web and Accessibility 1 on iPhone.
The empty state shows suggested values. Native acceptance requires separate approval.</p>
""" + "".join(rows) + "</html>", encoding="utf8")
        print("Review gallery written. Run without --gallery for the reference check.")
    elif failures:
        raise SystemExit("Snapshot differences require review: " + ", ".join(failures))
    else:
        print(f"All {len(NAMES)} native snapshots matched.")


if __name__ == "__main__":
    main()
