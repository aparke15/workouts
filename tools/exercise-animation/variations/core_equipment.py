"""Anchored body levers, a moving chest pad, and a curved lumbar support."""

import numpy as np
from functools import lru_cache
from mathutils import Vector

from core_pose import lowest
from pose import Pose, rep
from skin import Skin
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, rz, sit, straight_wrist, stroke
from .crunches import body, temples
from .leg_core import edge_grip, long_leg
from .squats import dome


def flag(rig, t):
    # Roll over the upper back, leaving the head facing the ceiling.
    a = rep(t, 0.034, 0.403, 0.501, 0.963)
    incline = 12 + 62 * a
    turn = rx(-90 - incline)
    p = Pose(rig)
    p.turn(turn)
    p.place("spine", (0, 0, 1.49), (0, 0.534, 0.582))
    p.delta["head"] = rx(-84 + 7 * a)
    for s in SIDES:
        long_leg(p, s, incline, point=41)
    p.root.z += 0.441 + 0.003 * a - lowest(p, ("spine", "scapula1", "scapula-1"))
    edge_grip(p)
    f = Frame(p)
    f.bench((0, 0.351, 0))
    return f


@lru_cache(maxsize=1)
def lumbar(rig):
    skin = Skin(rig)
    selected = np.isin(skin.owner, [i for i, b in enumerate(skin.names) if b in ("pelvis", "spine")])

    def clearance(p):
        x, y, z = skin.posed(p)[selected].T
        radius = (x ** 2 + (y - 0.198) ** 2) / 0.325 ** 2
        height = 0.035 + 0.185 * np.sqrt(np.maximum(0, 1 - radius))
        return float((z - height).min())
    return clearance


def curved(rig, t):
    a = stroke(t)
    p = body(rig, -6 + 41 * a, -19 + 13 * a, 6 + 13 * a)
    p.hips((0, 0, 0.303))
    p.root.z -= lumbar(rig)(p)
    for s in SIDES:
        p.leg(s, (0.169 * s, -0.504, 0.09), (s * 0.213, -0.45, 1), rz(s * 5))
    temples(p)
    f = Frame(p, hands=SIDES)
    dome(f, 0.198)
    return f


def machine(rig, t):
    f = sit(rig, height=0.561, foot=0.514, bench=False)
    p = f.pose
    a = stroke(t)
    p.bend("spine", rx(46 * a))
    p.bend("head", rx(21 * a))
    f.box((0, -0.057, 0.405), (0.37, 0.379, 0.07))
    f.box((0, 0.17, 0.77), (0.339, 0.068, 0.497))
    f.post((0, 0.22, 0.041), 0.93, 0.076)
    f.post((0, -0.069, 0.039), 0.34, 0.074)
    f.box((0, 0.072, 0.031), (0.084, 0.724, 0.062), "steel")
    f.box((0, 0.082, 0.03), (0.89, 0.121, 0.06), "frame")
    # The pad, handles and lever rotate about the same lumbar pivot.
    pad = p.point("spine", (0, -0.193, 1.337))
    f.box(pad, (0.34, 0.081, 0.171), turn=p.delta["spine"])
    end = pad - p.delta["spine"] @ Y * 0.06
    f.tube(end - X * 0.425, end + X * 0.425, 0.022)
    for s in SIDES:
        pivot = p.head("spine") + s * X * 0.424
        f.rail(pivot.x, pivot.y, pivot.z, 0.632)
        f.disc(pivot, 0.067, 0.074)
        f.tube(pivot, end + s * X * 0.424, 0.025)
        grip = end + p.delta["spine"] @ Vector((s * 0.216, 0, 0.136))
        straight_wrist(p, s, grip, p.delta["spine"] @ Vector((s * 0.63, 0.5, -1)), -s * X)
        f.tube(end + s * X * 0.216, grip + p.delta["spine"] @ Z * 0.096, 0.016, "rubber")
    f.rail(-0.611, 0.179, 1.213)
    f.box((-0.611, 0.179, 0.248 + 0.276 * a), (0.211, 0.175, 0.282), "rubber")
    f.tube((-0.611, 0.179, 1.191), (-0.611, 0.179, 0.268 + 0.276 * a), 0.006)
    f.tube((-0.611, 0.179, 1.191), (-0.444, 0, 0.679), 0.006)
    return f


add("dragon flag", flag, frames=103, az=62, el=16)
add("balance dome crunch", curved, az=58, el=24)
add("machine seated crunch", machine, az=51, el=22)
