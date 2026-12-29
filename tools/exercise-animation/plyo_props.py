"""Floor markers, a tire and a sledgehammer for the plyometric drills.

Origins sit on the floor under the middle, except the hammer's, at the lower hand.
"""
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


def tire():
    """A truck tire lying flat."""
    dark, _ = _materials()
    n = 28
    profile = [(0.23, 0.03), (0.25, 0), (0.4, 0), (0.44, 0.045), (0.44, 0.175), (0.4, 0.22), (0.25, 0.22), (0.23, 0.19)]
    k = len(profile)
    vertices = [(r * math.cos(math.tau * i / n), r * math.sin(math.tau * i / n), z) for i in range(n) for r, z in profile]
    faces = [(i * k + j, (i + 1) % n * k + j, (i + 1) % n * k + (j + 1) % k, i * k + (j + 1) % k)
             for i in range(n) for j in range(k)]
    return [surface("Tire", vertices, faces, dark)]


def sledgehammer():
    """The handle runs up Z from the lower hand and the head lies across it, along Y."""
    dark, steel = _materials()
    return [rod("Handle", (0, 0, -0.06), (0, 0, 0.81), 0.016, dark, 10, None),
            block("Head", (0.075, 0.19, 0.075), (0, 0, 0.79), steel, 0.01)]


PROPS = {"cone": cone, "hurdle": hurdle, "tire": tire, "sledgehammer": sledgehammer}
