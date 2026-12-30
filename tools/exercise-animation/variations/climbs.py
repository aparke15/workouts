"""Vertical supports with opposed grips and a hand-over-hand rope climb."""

import math
from mathutils import Vector

from pose import Pose, ease, lerp, rep
from pulls import grasp, reach
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz
from .hangs import together


def flag(rig, t):
    a = rep(t, 0.038, 0.368, 0.632, 0.963)
    p = Pose(rig)
    angle = lerp(15, 90, a)
    tilt = ry(-angle)
    together(p, 0, 0, 35 * a)
    p.turn(tilt)
    height = 1.367
    offset = 0.277 - 0.234 * a
    targets = {}
    for s in SIDES:
        hand = rz(lerp(34 if s == 1 else 62, 3, a)) @ ry(90) @ rz(0 if s == 1 else 180)
        target = Vector((0, 0, height + s * 0.524))
        wrist = target - hand @ (p.grip(s) - p.rest(f"hand{s}"))
        targets[s] = (target, hand, wrist - tilt @ X * (s * 0.236))
    # Both wrists stay on the pole. Intersect their two reach spheres
    # in the shoulder plane to keep the elbows straight through the lift.
    hi, low = targets[1][2], targets[-1][2]
    r1 = reach(p) ** 2 - (hi.y - offset) ** 2
    r2 = reach(p) ** 2 - (low.y - offset) ** 2
    hi.y = low.y = offset
    axis = hi - low
    length = axis.length
    axis.normalize()
    across = (r2 - r1 + length ** 2) / (2 * length)
    center = low + axis * across + Y.cross(axis) * math.sqrt(r2 - across ** 2)
    p.place("spine", (0, 0, 1.49), center)
    for s in SIDES:
        target, hand, _ = targets[s]
        grasp(p, s, target, hand, (s * 0.14, 1, 0.18),
               forearm_roll=34 if s == 1 else -73)
    f = Frame(p)
    f.tube((0, 0, 0), (0, 0, 2.265), 0.022, "steel")
    f.disc((0, 0, 0.034), 0.139, 0.068, "frame", Z)
    return f


def climb(rig, t):
    # The first foot lock supports the left reach. The second supports
    # the right. Reverse the contact order to climb down under control.
    progress = min(t / 0.48, (1 - t) / 0.52)
    stride = 0.349

    def step(start, end):
        return ease((progress - start) / (end - start))

    feet = step(0.04, 0.202) + step(0.494, 0.658)
    stand = step(0.205, 0.451) + step(0.663, 0.919)
    tuck = feet - stand
    p = Pose(rig)
    p.turn(rx(-2.5 - 6 * tuck))
    p.hips((0, 0.194 + 0.089 * tuck, 0.901 + stride * stand + 0.032 * tuck))
    f = Frame(p)
    sole = stride * feet
    opened = []
    for s in SIDES:
        p.leg(s, (s * 0.078, 0.079, sole + 0.09), (s * 0.15, -1, 0.56), rz(-8.6 * s))
        start, end = (0.224, 0.461) if s == -1 else (0.676, 0.932)
        advance = step(start, end)
        high = lerp(1.781, 2.316, advance) if s == -1 else lerp(1.967, 2.665, advance)
        # Lift each hand off the rope as it starts to move, clear of the other hand,
        # and close it again on arrival.
        bypass = ease(min(progress - start, end - progress) / (0.3 * (end - start)))
        if bypass > 0.6:
            opened.append(s)
        target = Vector((s * 0.149 * bypass, 0.076 * bypass, high))
        # Rotate about the rope as the elbow passes shoulder height.
        pitch = lerp(-9, 25, ease((high - p.head(f"arm{s}").z - 0.143) / 0.36))
        hand = rz(s * pitch) @ ry(s * 90)
        p.hold(s, target, hand @ -Z, hand @ -Y, (s, 0.04, -0.92), forearm_roll=63 * s)
    wrap = 0.12 + 0.88 * step(0.04, 0.147)
    floor = max(0.025, sole - 0.022)
    f.cord([(0.162 * wrap, 0, 0.025), (0.15 * wrap, 0, 0.66 * floor + 0.013),
            (0.118 * wrap, 0, floor), (0.05 * wrap, 0, floor),
            (0, 0, sole + 0.034), (0, 0, sole + 0.148), (0, 0, sole + 0.335),
            (0, 0, 1.69), (0, 0, 2.918)], 0.022)
    f.open_hands = tuple(opened)
    return f


add("human flag", flag, frames=105, until=0.62, az=164, el=10)
add("rope climb", climb, frames=115, az=141, el=11)
