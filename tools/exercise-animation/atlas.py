"""Unroll each anatomical region around its vertical axis, seam at the back."""

import json
import math

from PIL import Image, ImageDraw

SIZE = 1024
# Top and bottom landmarks in BodyMap coordinates and model metres.
CHARTS = {
    "trunk": (24, 106, 1.62, 0.88),
    "arm": (31, 106, 1.564, 0.873),
    "leg": (90, 190, 1.015, 0.055),
}
ARM = [
    "delt-front",
    "delt-side",
    "delt-rear",
    "biceps",
    "triceps",
    "forearm-front",
    "forearm-back",
]
LEG = [
    "adductors",
    "quads-inner",
    "quads-outer",
    "hip-front",
    "adductors-back",
    "hamstrings-inner",
    "hamstrings-outer",
    "glute-medius",
    "glutes",
    "calves-inner",
    "calves-outer",
    "shin",
    "calves-front",
]


def outline(path):
    # body-art emits a move followed by absolute quadratic curves.
    start, *segments = path.removeprefix("M").removesuffix("Z").split("Q")
    left, top = map(float, start.split())
    for segment in segments:
        control_x, control_y, right, bottom = map(float, segment.split())
        for step in range(16):
            t = step / 16
            yield (
                (1 - t) ** 2 * left + 2 * t * (1 - t) * control_x + t * t * right - 50,
                (1 - t) ** 2 * top + 2 * t * (1 - t) * control_y + t * t * bottom,
            )
        left, top = right, bottom


def longitude(chart, x, y):
    if chart == "arm":
        center = min(25, 21.5 + (y - 34) * 0.14) if y < 74 else 27.1 + (y - 74) * 0.108
        return (x - center) * (0.255 if y < 74 else 0.30)
    if chart == "leg":
        return (x - 10) * (0.145 + 0.055 * min(1, max(0, (y - 119) / 28)))
    radius = 20 - 4.7 * min(1, max(0, (y - 52) / 26))
    return math.asin(max(-0.99, min(0.99, x / radius)))


def paint(directory, active):
    art = json.loads((directory / "body.json").read_text())
    shapes = art["SHAPES"] + [
        {
            "id": "shin",
            "view": "front",
            "muscle": "shin",
            "d": art["SHIN"],
            "pair": True,
        }
    ]
    scale = 3 * SIZE
    atlas = Image.new("RGB", (SIZE, SIZE * len(CHARTS)), "#25252a")
    for index, (chart, (top, bottom, _, _)) in enumerate(CHARTS.items()):
        tile = Image.new("RGB", (scale, scale), "#25252a")
        draw = ImageDraw.Draw(tile)
        for shape in sorted(shapes, key=lambda item: item["muscle"] in active):
            key = shape["id"]
            region = "arm" if key in ARM else "leg" if key in LEG else "trunk"
            if region != chart:
                continue
            highlighted = shape["muscle"] in active
            for side in [1, -1] if chart == "trunk" and shape["pair"] else [1]:
                points = []
                for x, y in outline(shape["d"]):
                    angle = side * longitude(chart, x, y)
                    if shape["view"] == "back":
                        angle = math.pi - angle
                        # Anchor the rear hip fold at 0.82 m, preserving the knee.
                        if chart == "leg" and y < 150:
                            y -= 12 * max(0, min((y - 90) / 32, (150 - y) / 28))
                    points.append(
                        (
                            scale * (0.5 + angle / math.tau),
                            scale * (y - top) / (bottom - top),
                        )
                    )
                for offset in (-scale, 0, scale):
                    polygon = [(x + offset, y) for x, y in points]
                    draw.polygon(polygon, "#a3e635" if highlighted else "#29292e")
                    draw.line(
                        polygon + polygon[:1],
                        "#141416" if highlighted else "#58585f",
                        width={"arm": 26, "trunk": 13, "leg": 19}[chart],
                        joint="curve",
                    )
        atlas.paste(
            tile.resize((SIZE, SIZE), Image.Resampling.LANCZOS), (0, index * SIZE)
        )
    path = directory / "map.png"
    atlas.save(path)
    return path
