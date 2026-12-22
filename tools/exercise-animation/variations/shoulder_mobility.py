"""Upper-body stretches with a taut loop or the edge of a flat bench."""
from mathutils import Vector
from pose import Pose, ease, lerp, rep
from squats_pose import Foot

from . import add
from .common import Frame, SIDES, X, Y, Z, arm, hinge, relaxed, rx, ry, rz, stroke
from .standing_core import long_arm
from .tabletop import palm
from .upper_stretches import behind_head, cross


def anchored(rig, t, *, mode):
    d = stroke(t, True)
    if mode == "lat":
        p = hinge(rig, 24 + 38 * d, (-0.064 * d, 0.086 + 0.204 * d, 0.879 - 0.069 * d))
        p.bend("spine", ry(-8 * d))
        p.bend("head", rx(-8))
        anchor = Vector((0.401, -1.617, 2.105))
        p.delta["scapula1"] = p.delta["spine"] @ ry(-14)
        long_arm(p, 1, anchor - p.head("arm1"), -X, (0.644, 0, -1))
        relaxed(p, -1, spread=22)
    elif mode == "rear":
        p = hinge(rig, 0, (0.092 * d, 0.029, 0.897 - 0.024 * d), width=0.209)
        p.bend("spine", rz(11 * d))
        cross(p, d, band=True)
        anchor = Vector((-1.2, -0.441, 1.428))
    else:
        p = Pose(rig)
        p.hips((0, -0.148 * d, 0.879 - 0.042 * d))
        for s in SIDES:
            foot = Foot(rig, s, 0.161, -1)
            step = ease(d / 0.78) if s < 0 else 0
            ankle, shoe = foot.place(-0.356 * step, floor=0.251 * step * (1 - step))
            p.leg(s, ankle, foot.direction, shoe)
        if mode == "chest":
            p.bend("spine", rz(-25 * d))
            anchor = Vector((0.916, 1.161, 1.663))
            long_arm(p, 1, (0.92 - 0.264 * d, 0.53 + 0.41 * d, -0.183 + 0.235 * d), -Z, (-0.48, 0.83, 0.53))
            relaxed(p, -1, spread=17)
        else:
            anchor = Vector((0.139, 0.758, 0.207))
            behind_head(p, d, band=True)
    f = Frame(p, hands=(-1,))
    f.rail(anchor.x, anchor.y, max(1.81, anchor.z + 0.058))
    crossbar = Y if mode == "rear" else X
    for s in SIDES:
        f.tube(anchor + crossbar * (s * 0.043), f.grip(1) + crossbar * (s * 0.021), 0.011, "band")
    f.tube(anchor - crossbar * 0.045, anchor + crossbar * 0.045, 0.015, "band")
    return f


def pass_through(rig, t):
    d = rep(t, 0.044, 0.473, 0.529, 0.961)
    p = hinge(rig, 0, (0, 0.015, 0.909))
    p.elevate(13 * 4 * d * (1 - d))
    f = Frame(p)
    for s in SIDES:
        turn = rx(-27 - 305 * d)
        reach = turn @ ry(-s * 36)
        arm(p, s, reach @ rz(-s * 58), reach, twist=163)
    f.tube(f.handle(-1), f.handle(1), 0.015, "band")
    return f


def on_bench(rig, t):
    d = stroke(t, True)
    p = Pose(rig)
    p.turn(rx(lerp(-9, 1, d)))
    p.hips((0, -0.321 - 0.113 * d, 0.477 - 0.16 * d))
    p.bend("head", rx(-2))
    for s in SIDES:
        p.leg(s, (0.17 * s, -0.907, 0.09), (0.06 * s, -0.34, 1), rz(2 * s))
        palm(p, s, (0.245 * s, -0.083, 0.472), (s * 0.51, 1, 0.64),
             yaw=s * 163, forearm_roll=s * 44)
    f = Frame(p, hands=SIDES)
    f.bench(yaw=90)
    return f


for name, mode, az in [
    ("banded chest stretch", "chest", 43),
    ("banded lat stretch", "lat", 123),
    ("banded rear delt stretch", "rear", 33),
    ("banded triceps stretch", "tri", 128),
]:
    add(name, anchored, mode=mode, side=1, loop=False, az=az, el=16, frames=76)
add("banded shoulder stretch", pass_through, frames=108, az=51, el=14)
add("bench chest stretch", on_bench, loop=False, az=51, el=19)
