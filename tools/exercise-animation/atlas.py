"""Paint the same fitted contours as the live viewer for offline renders."""

import json

from PIL import Image, ImageDraw

from figure import CHARTS

SIZE = 1024


def paint(directory, active, filename="map.png"):
    shapes = json.loads((directory / "body.json").read_text(encoding="utf-8-sig"))
    scale = 3 * SIZE
    atlas = Image.new("RGB", (SIZE, SIZE * len(CHARTS)), "#25252a")
    for chart, layout in CHARTS.items():
        tile = Image.new("RGB", (scale, scale), "#25252a")
        draw = ImageDraw.Draw(tile)
        for shape in shapes:
            if shape["chart"] != chart:
                continue
            highlighted = shape.get("muscle") in active
            for offset in (-1, 0, 1):
                polygon = [(scale * (u + offset), scale * v) for u, v in shape["points"]]
                draw.polygon(polygon, "#a3e635" if highlighted else "#29292e")
                draw.line(
                    polygon + polygon[:1],
                    "#141416" if highlighted else "#58585f",
                    width=round(scale * layout["stroke"]),
                    joint="curve",
                )
        atlas.paste(tile.resize((SIZE, SIZE), Image.Resampling.LANCZOS), (0, layout["row"] * SIZE))
    path = directory / filename
    atlas.save(path)
    return path
