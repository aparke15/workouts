"""Standing cross-leg holds and the bench-supported figure four."""
import math
from mathutils import Vector
from pose import Pose, ease, lerp
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .inversions import sole_at
from .tabletop import palm


def figure_four(rig, t):
    d = stroke(t, True)
    p = Pose(rig)
    p.turn(rx(59 + 25 * d))
    p.bend("head", rx(-18 + d * 10))
    # Lay the outer shin along the long axis of the pad, then hinge around it.
    knee = Vector((0.318, -0.329, 0.503))
    ankle = knee - X * p.length("shin1", "foot1")
    ankle.z = 0.499
    z = 0.686
    x = -0.011
    y = knee.y + math.sqrt(p.length("thigh1", "shin1") ** 2 - (knee.x - 0.085 - x) ** 2 - (knee.z - z) ** 2)
    p.hips((x, y, z))
    p.leg(1, ankle, knee - (ankle + p.head("thigh1")) / 2, ry(90) @ rz(-9.17))
    p.leg(-1, (-0.151, 0.275, 0.09), (-0.097, -1, 0.217), rz(5))
    for s in SIDES:
        x = 0.449 if s > 0 else -0.317
        palm(p, s, (x, -0.331, 0.472), (s, 0.56, 0.16), yaw=64 * s, forearm_roll=58 * s)
    f = Frame(p, hands=SIDES)
    f.bench((0, -0.339, 0), yaw=90)
    return f


def eagle(rig, t):
    d = stroke(t, True)
    p = Pose(rig)
    p.turn(rx(7 + 19 * d))
    p.bend("head", rx(-6 - 15 * d))
    p.hips((-0.08 * ease(d / 0.422), 0.026 + d * 0.145, 0.89 - 0.227 * d))
    p.leg(-1, (-0.091, 0, 0.09), (0.453 * d, -1, 0), rz(9.17))
    # Clear the planted shin first, then fold the heel back behind the calf.
    over = ease((t - 0.159) / 0.422)
    pitch = 64 * ease(d / 0.76)
    lift = math.sin(math.pi * over) * 0.207
    ankle = (lerp(0.098, -0.283, over) - 0.056 * math.sin(math.pi * over) ** 2,
             -0.023 * over - lift * 1.69, lift - sole_at(pitch).z + 0.253 * over)
    p.leg(1, ankle, (-0.07 - 0.258 * over, -1, 0.335 * d), rx(pitch) @ rz(-9.17))
    for s in SIDES:
        fold = ease((t - 0.078) / 0.421)
        pass_by = math.sin(math.pi * ease((fold - 0.363) / 0.637))
        target = p.point("spine", (s * lerp(0.187, -0.05, fold), -0.314 - s * (0.171 * pass_by + 0.011 * fold),
                                   1.37 + 0.342 * d - s * 0.078 * pass_by))
        aim = Vector((s * 0.085, -0.176, 1))
        inward = Vector((-s * (1 - 2 * fold), -math.sin(math.pi * fold), 0))
        pole = Vector((-s * 1.504 * fold, -0.086, -1 - s * fold * 1.231))
        p.hold(s, None, aim, inward, pole, wrist=target, forearm_roll=s * 43)
    return Frame(p, hands=SIDES)


add("bench figure-4 glute stretch", figure_four, side=1, loop=False, frames=74, az=122, el=22)
add("eagle pose", eagle, loop=False, frames=94, az=25, el=11)
