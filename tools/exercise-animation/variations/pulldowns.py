"""Cable pulldowns with changeable bars and fixed-elbow pushdowns."""

import math
from mathutils import Vector

from pose import Pose, lerp, rep
from pulls import grasp, reach
from . import add
from .common import Frame, SIDES, X, Y, Z, arm, hinge, pulley, relaxed, rx, ry, rz, stroke
from .cable_rows import bar, brace, d_handle


def lat(rig, t, *, mode):
    behind = mode == "behind"
    neutral = mode == "v"
    single = mode == "single"
    a = stroke(t)
    set_down = rep(t, 0.018, 0.323, 0.534, 0.985)
    p = Pose(rig)
    sides = (1,) if single else SIDES
    for s in sides:
        p.bend(f"scapula{s}", rz(s * (-5 + 13 * a)) @ ry(s * lerp(-9, 7, set_down)))
    p.turn(rx(6 + 3 * a if behind else -5 - 8.5 * a))
    p.bend("head", rx(15 * a if behind else 1 + 5 * a))
    p.hips((0, 0.03, 0.585))
    for s in SIDES:
        p.leg(s, (s * 0.15, -0.43, 0.09), (s * 0.2, -0.6, 1), rz(s * 8))
    f = Frame(p)
    f.item("pulldown-seat", (0, 0, 0))
    width = dict(behind=0.438, v=0.115, close=0.156, reverse=0.239, single=0.293)[mode]
    y = 0.097 if behind else -0.091 if neutral or single else -0.064
    x = width if single else 0
    source = Vector((x, y, 2.136))
    f.rail(x, -0.827, source.z, 0.612)
    f.box((x, 0.5 * (y - 0.827), source.z), (0.058, y + 0.91, 0.061), "frame")
    f.disc(source, 0.051, 0.076, "steel")

    def grip_turn(s):
        if mode == "reverse":
            base = rx(180)
        else:
            twist = 90 if neutral else 84 * a if single else 0
            base = ry(180) @ rz(s * twist)
        return rx((13 if behind else -13) * a) @ base

    wrist = Vector((width, y, 0)) - grip_turn(1) @ (p.grip(1) - p.rest("hand1"))
    shoulder = p.head("arm1")
    high = shoulder.z - wrist.z + math.sqrt(
        reach(p) ** 2 - (wrist.y - shoulder.y) ** 2 - (wrist.x - shoulder.x) ** 2)
    low = 1.189 if behind else 1.106 if not single else 1.064
    center = Vector((0, y, lerp(high, low, a)))
    for s in sides:
        pole = (s * (1.03 if behind else 0.45), 0.04 if behind else -0.73, -0.328 - a)
        # Behind the neck, the elbows sweep past shoulder height in three
        # samples. Turn the upper arms over the whole pull, not at that point.
        grasp(p, s, center + X * (s * width), grip_turn(s), pole, pronated=mode == "close",
              unwind=(0.55, 1.1) if behind else (0, 0.18))
    if single:
        brace(p)
        d_handle(f, 1, source)
    elif neutral:
        front = center - Y * 0.098
        f.tube(source, front, 0.006, "chrome")
        for s in SIDES:
            grip = f.grip(s)
            f.tube(grip - Y * 0.076, grip + Y * 0.082, 0.017, "rubber")
            f.tube(grip - Y * 0.076, front, 0.014, "chrome")
    else:
        bar(f, source, width)
    return f


def sweep(rig, t):
    p = hinge(rig, 24, hips=(0, 0.147, 0.875))
    a = stroke(t)
    p.bend("head", rx(-7))
    f = Frame(p)
    source = pulley(f, (0, -1.309, 2.027))
    for s in SIDES:
        pitch = lerp(-118, 4, a)
        arm(p, s, rx(pitch) @ ry(-s * 3), rx(pitch - 8), 180)
    bar(f, source, f.grip(1).x)
    return f


def pushdown(rig, t, *, single=False):
    p = hinge(rig, 11, hips=(0, 0.091, 0.892))
    p.bend("head", rx(-5))
    a = stroke(t)
    f = Frame(p)
    source = pulley(f, (0.244 if single else 0, -0.96, 2.024))
    for s in SIDES:
        if single and s == -1:
            relaxed(p, -1, spread=13)
            continue
        arm(p, s, rx(-4) @ ry(-s * 3), rx(lerp(-111, -9, a)), 180 if single else 151)
    if single:
        d_handle(f, 1, source)
    else:
        # Both grips follow the V as it swings. The cable meets the point,
        # perpendicular to the pair of moving forearms.
        inner = f.pose.delta["hand1"] @ X
        middle = f.grip(1) - inner * (f.grip(1).x / inner.x)
        for s in SIDES:
            grip = f.grip(s)
            outward = (grip - middle).normalized()
            f.tube(middle, grip + outward * 0.099, 0.014, "chrome")
            f.tube(grip - outward * 0.071, grip + outward * 0.083, 0.018, "rubber")
            f.disc(grip + outward * 0.092, 0.032, 0.014, "steel", outward)
        f.tube(source, middle, 0.006, "chrome")
    return f


add("close grip lat pulldown", lat, mode="close", az=151, el=13)
add("v-bar lat pulldown", lat, mode="v", az=131, el=15)
add("reverse grip lat pulldown", lat, mode="reverse", az=142, el=12)
add("one-arm lat pulldown", lat, mode="single", side=1, az=133, el=14)
add("behind-the-neck lat pulldown", lat, mode="behind", az=149, el=11)
add("straight-arm pulldown", sweep, az=127, el=16)
add("single arm tricep pushdown", pushdown, single=True, side=1, az=112, el=14)
add("v-bar tricep pushdown", pushdown, az=52, el=17)
