"""Side-lying exercises with a supporting forearm and stacked hips."""
import math

from mathutils import Vector
from exercises.side_plank import lying
from pose import Pose, lerp

from . import add
from .common import Frame, SIDES, X, Y, Z, arm, band_loop, rx, ry, rz, straight_wrist, stroke


def rest_side(rig, ribs=18.6):
    p = Pose(rig)
    p.turn(lying(-3))
    p.hips((0, 0, 0.183))
    p.bend("spine", lying(ribs) @ lying(-3).transposed())
    p.bend("head", lying(-26) @ lying(ribs).transposed())
    # Bring the lower forearm under the temple.
    grip = Vector((0.027, -0.745, 0.201))
    straight_wrist(p, -1, grip, (0.89, 0.18, -0.167), -Y)
    return Frame(p)


def leg_work(rig, t, *, mode, band=False, hold=False):
    f = rest_side(rig)
    p = f.pose
    d = stroke(t, hold)
    inner = mode == "inner"
    if mode == "clam":
        for s in SIDES:
            a = math.radians(57 * d) if s == 1 else 0
            p.leg(s, (0.036, 0.595, 0.12 + 0.059 * s),
                  (math.cos(a), 0, math.sin(a)), lying(0) @ rx(22) @ rz(-s * 9))
        p.hold(1, (0.092, 0.057, 0.377), (0.44, 1, -0.24), -Z, (-1, 0.5, 0.86))
        if band:
            band_loop(f, along=0.74, radius=0.081, rolling=True)
    else:
        for s in SIDES:
            if inner and s == 1:
                p.leg(1, (0.355, 0.352, 0.09), (0.57, 0.44, 1), rz(69))
            else:
                angle = 26 * d if inner else 43 * d if s == 1 else 0
                z = 0.063 if s == -1 else 0.211
                y = 0.824
                if s == (-1 if inner else 1):
                    z += y * math.sin(math.radians(angle))
                    y *= math.cos(math.radians(angle))
                p.leg(s, (0, y, z), (1, 0, 0), lying(angle) @ rz(-s * 9))
        straight_wrist(p, 1, (0.404, -0.391, 0.053), (0.38, 1, 0.03), -Y)
        # View the upper abductors from behind. The inner-leg demonstration
        # is mirrored by the viewer to follow the working (lower) leg.
        p.turn(rz(180), Vector())
    return f


def raise_arm(rig, t):
    f = rest_side(rig)
    p = f.pose
    d = stroke(t)
    for s in SIDES:
        p.leg(s, (0.009, 0.821, 0.121 + s * 0.06), (1, 0, 0), lying(0) @ rz(-s * 9))
    # Move the bell just ahead of the hip, finish directly above the shoulder.
    arc = lerp(14, -87, d)
    turn = lying(0) @ ry(arc) @ rx(-18 * (1 - d))
    fore = lying(0) @ ry(arc - 3) @ rx(-36 * (1 - d))
    arm(p, 1, turn, fore)
    f.weight(1)
    return f


for key, style in [
    ("clamshells", "clam"),
    ("clamshell hold", "clam"),
    ("banded clamshell", "clam"),
    ("side-lying hip abduction", "outer"),
    ("side-lying hip abduction hold", "outer"),
    ("side lying hip adduction", "inner"),
    ("side-lying hip adduction hold", "inner"),
]:
    still = key.endswith("hold")
    add(key, leg_work, mode=style, band=key.startswith("banded"), hold=still, loop=not still,
        side=-1 if style == "inner" else 1, az=121 if style == "inner" else 73, el=25)
add("side-lying lateral raise", raise_arm, side=1, az=77, el=26)
