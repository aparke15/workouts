"""Neck and shoulder mobility, with the head and supporting hands posed independently."""
import math
from mathutils import Vector
from grips import arm_arc
from pose import Pose, lerp
from . import add
from .common import Frame, SIDES, X, Y, Z, arm, hinge, relaxed, rx, ry, rz, stroke
from .crunches import body, planted
from .leg_core import sides
from .standing_core import long_arm


def chin(rig, t):
    d = stroke(t, True)
    p = body(rig, 2.33 * (1 - d), 4, -18.6 + 9.03 * d)
    planted(p)
    sides(p)
    return Frame(p, hands=SIDES)


def neutral(rig, t, *, kind):
    d = stroke(t, True)
    p = hinge(rig, 0, (0, 0.023, 0.902), width=0.136)
    if kind == "mountain":
        p.elevate(6 - d * 9)
        p.bend("head", rx(6 * (1 - d)))
        p.bend("spine", rx(6 * (1 - d)))
        for s in SIDES:
            spread = ry(-s * (6 + 5 * d))
            arm(p, s, spread, spread @ rx(-14 + 10 * d), 91 - d * 87)
    else:
        for s in SIDES:
            relaxed(p, s, spread=12)
        if kind == "press":
            # Move only the hand into contact. The isometric effort is
            # demonstrated by keeping the head perfectly still.
            wrist = (0.106 + (1 - d) * 0.17, -0.033 - 0.074 * (1 - d), 1.628 - 0.241 * (1 - d))
            p.hold(1, None, (0, -0.127, 1), -X, (1, -0.147, -0.76), wrist=wrist, forearm_roll=37)
        else:
            p.bend("head", ry(29 * d))
            p.delta["scapula-1"] = ry(-4 * d)
    return Frame(p, hands=SIDES)


def cross(p, d, band=False):
    angle = math.radians(47 - 22 * d)
    axis = Vector((-math.cos(angle), -math.sin(angle), -0.048))
    long_arm(p, 1, axis, Y, (0.054, -1, -0.51))
    if band:
        relaxed(p, -1, spread=11)
    else:
        # The inside of the free forearm draws the reaching elbow toward the chest.
        elbow = p.head("forearm1")
        wrist = elbow + Vector((-0.044, -0.089, 0.097))
        p.hold(-1, None, (0.169, 0.503, 1), Y, (-0.204, -0.63, -1),
               wrist=wrist, forearm_roll=-39)


def behind_head(p, d, band=False):
    # Flex the elbow past the crown, leaving space for the hand behind the neck.
    p.delta["scapula1"] = p.delta["spine"] @ ry(-12)
    upper = rx(-165 - d * 16) @ ry(13 + d * 6) @ rz(-69)
    fore = rx(-266 - d * 52) @ ry(17)
    arm_arc(p, 1, upper, fore, fore @ rz(-112), 101)
    if band:
        relaxed(p, -1, spread=8)
    else:
        p.delta["scapula-1"] = p.delta["spine"] @ ry(14)
        target = p.head("forearm1") + Vector((-0.017, -0.026, 0.077))
        p.hold(-1, target, (1, 0.229, -0.14), -Z, (-0.326, -0.742, 1), forearm_roll=-35)


def assisted(rig, t, *, overhead=False):
    p = hinge(rig, 0, (0, 0.017, 0.909), width=0.143)
    (behind_head if overhead else cross)(p, stroke(t, True))
    return Frame(p, hands=SIDES)


def doorway(rig, t):
    d = stroke(t, True)
    p = Pose(rig)
    p.hips((0, lerp(0.088, -0.128, d), 0.835))
    f = Frame(p, hands=SIDES)
    for s in SIDES:
        p.leg(s, (s * 0.155, -s * 0.211, 0.09), (s * 0.13, -1, 0), rz(3 * s))
        shoulder = p.head(f"arm{s}")
        elbow = Vector((s * 0.528, 0, shoulder.z))
        elbow.z += math.sqrt(p.length("arm1", "forearm1") ** 2 - (elbow - shoulder).length_squared)
        wrist = elbow + Z * p.length("forearm1", "hand1")
        p.hold(s, None, (0, -0.036, 1), -Y, elbow - (wrist + shoulder) / 2,
               wrist=wrist, forearm_roll=52 * s)
        f.box((s * 0.527, -0.1, 1.018), (0.181, 0.084, 2.036), "guide")
    f.box((0, -0.1, 2.079), (1.235, 0.084, 0.086), "guide")
    return f


add("chin tuck hold", chin, loop=False, frames=67, az=101, el=11)
add("isometric neck lateral flexion", neutral, kind="press", side=1, loop=False, az=48, el=10)
add("neck side stretch", neutral, kind="tilt", side=-1, loop=False, az=164, el=7)
add("mountain pose", neutral, kind="mountain", loop=False, az=28, el=10)
add("cross-body shoulder stretch", assisted, side=1, loop=False, az=24, el=17)
add("overhead triceps stretch", assisted, overhead=True, side=1, loop=False, az=154, el=14)
add("doorway chest stretch", doorway, loop=False, az=137, el=12)
