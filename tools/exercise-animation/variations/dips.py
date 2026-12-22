"""Upright, forward-leaning, assisted, loaded and suspended dip supports."""

import math
from mathutils import Vector

from pose import Pose, lerp, rep
from pulls import grasp, reach
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke
from .hangs import ring, together
from .pullups import belt, knee_platform


def rails(f, width, z, length=0.68, light=False):
    for s in SIDES:
        x = s * width
        f.tube((x, -length / 2, z), (x, length / 2, z), 0.021, "steel")
        f.tube((x, -0.11, z), (x, 0.11, z), 0.023, "rubber")
        for d in SIDES:
            y = d * (length / 2 - 0.028)
            f.post((x, y, 0), z, 0.035 if light else 0.046)
            f.box((x, y, 0.017), (0.17 if light else 0.32, 0.078, 0.034), "steel")


def top(rig, y, width, grip_z, hand):
    p = Pose(rig)
    wrist = Vector((width, 0, grip_z)) - hand @ (p.grip(1) - p.rest("hand1"))
    return wrist.z + math.sqrt(reach(p) ** 2 - (wrist.y - y) ** 2 - (wrist.x - 0.236) ** 2)


def parallel(rig, t, *, mode):
    rings = mode in ("rings", "support", "ring-sit")
    sit = mode in ("sit", "ring-sit")
    lean = mode == "chest"
    upright = mode in ("upright", "hold")
    assist = mode == "assist"
    if sit:
        a = 0 if rings else 1 - stroke(t, True)
        lift = rep(t, 0.034, 0.33, 0.645, 0.96) if rings else 1 - a
    elif mode == "support":
        a = 0.67 * (1 - stroke(t, True))
    elif mode == "hold":
        a = 0.913 * rep(t, 0.039, 0.305, 0.681, 0.97)
    else:
        a = stroke(t)
    z = 0.186 if mode == "sit" else 1.27 if rings else 1.224
    width = 0.281 if sit else 0.294 if rings else 0.319 if lean else 0.289
    if sit:
        y0 = 0.044 + 0.116 * lift if rings else 0.16
        y1 = 0.115
        pitch = -6
    elif upright:
        y0, y1, pitch = -0.026, -0.121, 3 + 13 * a
    elif lean:
        y0, y1, pitch = -0.13, -0.212, 19 + 15 * a
    else:
        y0, y1, pitch = -0.067, -0.162, 9 + 15 * a
    if mode == "support":
        y0 += 0.031
        y1 += 0.031
    y = lerp(y0, y1, a)
    # Keep the straps outside both forearms as the rings turn out.
    yaw = -90 + (18 * (1 - a) if rings else 0)
    lock = top(rig, y0, width, z, rz(yaw))
    height = lerp(lock, 0.714 if mode == "sit" else z + 0.347, a)
    p = Pose(rig)
    p.turn(rx(pitch))
    p.bend("head", rx(-pitch * 0.64))
    p.place("spine", (0, 0, 1.49), (0, y, height))
    f = Frame(p)
    for s in SIDES:
        pole = (s * (0.529 if lean else 0.218 if not rings else 0.08), 1, 0.03)
        hand = rz(s * yaw) @ ry(s * (5 if lean else 15) * a)
        grasp(p, s, (s * width, 0, z), hand, pole)
        if rings:
            ring(f, s, (s * 0.457, 0, z + 1.183), yaw=s * yaw, lean=-26)
    if not rings:
        rails(f, width, z, 0.41 if sit else 0.865 if assist else 0.68, sit)
    if sit:
        leg = -5 - 86 * lift if rings else -91 + 2.66 * a
        together(p, leg, leg + 2, leg + 21 + 21 * lift)
    elif mode == "support":
        together(p, -8, 1, 27)
    else:
        together(p, -8 if upright else -3, 59 if lean else 43, 89 if lean else 71)
    if mode == "weighted":
        belt(f)
    if assist:
        knee_platform(f, dip=True)
    return f


add("chest dips", parallel, mode="chest", az=55, el=12)
add("tricep dip", parallel, mode="upright", az=129, el=11)
add("triceps dip hold on dip bars", parallel, mode="hold", az=60, el=11, frames=93, until=0.61)
add("machine assisted dips", parallel, mode="assist", az=49, el=12)
add("weighted dips", parallel, mode="weighted", az=49, el=12, frames=80)
add("ring dips", parallel, mode="rings", az=51, el=10)
add("ring support hold", parallel, mode="support", loop=False, az=36, el=11)
add("ring l-sit", parallel, mode="ring-sit", az=54, el=10, frames=95, until=0.62)
add("l sit", parallel, mode="sit", loop=False, az=51, el=14)
