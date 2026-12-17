"""One freestanding pull-up station shared by all fixed-bar movements."""

from equipment import _materials, block, rod

BAR = 2.39
# Author about mid-height so both the feet and grip fit the ±2 m prop encoding.
ORIGIN = BAR / 2


def pull_up_bar():
    dark, steel = _materials()
    z = BAR - ORIGIN
    parts = [rod("Bar", (-0.66, 0, z), (0.66, 0, z), 0.017, steel, 10, None)]
    for x in (-0.64, 0.64):
        parts.extend([
            block("Foot", (0.06, 1, 0.035), (x, 0.09, 0.0175 - ORIGIN), dark, 0),
            block("Upright", (0.04, 0.04, BAR - 0.055), (x, 0.38, 0.0075), dark, 0),
            block("Bracket", (0.04, 0.42, 0.04), (x, 0.19, z), dark, 0),
        ])
    return parts
