"""Floor markers for the plyometric drills. Origin on the floor under the middle."""
import math

from equipment import _materials, block, rod
from figure import surface

CONE = 0.2
HURDLE = 0.3


def cone():
    """A low training cone with a square foot."""
    dark, steel = _materials()
    n = 16
    vertices, faces = [], []
    for radius, z in ((0.07, 0.014), (0.016, CONE)):
        vertices += [(radius * math.cos(math.tau * i / n), radius * math.sin(math.tau * i / n), z) for i in range(n)]
    faces += [(i, (i + 1) % n, n + (i + 1) % n, n + i) for i in range(n)]
    faces.append(tuple(range(n, 2 * n)))
    return [block("Foot", (0.18, 0.18, 0.014), (0, 0, 0.007), dark, 0), surface("Cone", vertices, faces, steel)]


def hurdle():
    """A bar across X on two weighted feet."""
    dark, steel = _materials()
    parts = [rod("Bar", (-0.4, 0, HURDLE - 0.014), (0.4, 0, HURDLE - 0.014), 0.014, steel, 10, None)]
    for x in (-0.385, 0.385):
        parts += [block("Foot", (0.035, 0.32, 0.025), (x, 0, 0.0125), dark, 0),
                  block("Upright", (0.028, 0.028, HURDLE - 0.02), (x, 0, (HURDLE - 0.02) / 2), dark, 0)]
    return parts


PROPS = {"cone": cone, "hurdle": hurdle}
