"""Lateral bends, axial rotation and the slow standing roll-down."""
import math

from mathutils import Vector
from pose import Pose, rep
from squats_pose import Foot

from . import add
from .common import Frame, SIDES, X, Y, Z, hinge, rx, ry, rz, stroke
from .crunches import temples
from .deadlifts import straight_grip
from .squats import clasp, platform


def long_arm(p, s, direction, palm=None, pole=None, length=0.598):
    unit = Vector(direction).normalized()
    p.hold(s, None, unit, palm if palm is not None else -s * X,
           pole if pole is not None else (s * 0.71, -1, 0.2),
           wrist=p.head(f"arm{s}") + unit * length, forearm_roll=40 * s)


def waist(p, s):
    wrist = p.point("pelvis", (s * 0.212, -0.008, 1.055))
    p.hold(s, None, (-s * 0.328, -0.559, -1), (-s, 0, 0), (s, 0.335, -0.01),
           wrist=wrist, forearm_roll=s * 46)


def bend(rig, t, *, loaded=False, high=False, flow=False):
    d = math.sin(math.tau * t) if flow else stroke(t, not loaded)
    p = hinge(rig, 0, hips=(0, 0.016, 0.904), width=0.185 if high else 0.131)
    p.bend("spine", ry((22 if loaded else 27) * d))
    if loaded:
        if high:
            temples(p)
        else:
            waist(p, -1)
        weight = straight_grip(p, 1, 0.337 if high else 0.298, -0.031, -X)
        p.hold(1, weight, -Z, -X, (0.18, 1, 0))
        f = Frame(p, hands=(-1,))
        f.item("dumbbell", weight, rz(90), "hand1")
    else:
        f = Frame(p, hands=SIDES)
        chest = p.delta["spine"]
        for s in SIDES:
            if s == -1 or flow:
                p.delta[f"scapula{s}"] = chest @ ry(-s * 10)
                axis = chest @ Vector((-0.158 * s, -0.051, 1))
                long_arm(p, s, axis, chest @ (-s * X), chest @ Vector((s, -1, 0)))
            else:
                waist(p, s)
    return f


def twists(rig, t):
    p = hinge(rig, 0, hips=(0, 0.028, 0.897), width=0.192)
    turn = 46 * math.sin(math.tau * t)
    p.bend("spine", rz(turn))
    p.bend("head", rz(turn * 0.16))
    clasp(p, 1.424, 0.065, 0.251, 0.756)
    return Frame(p)


def roll_down(rig, t, *, weight=True):
    # Start at the chin, round through the thorax, then tip the pelvis.
    # The centres of rotation retrace in the opposite order on the way up.
    chin = rep(t, 0.02, 0.156, 0.84, 0.983)
    curl = rep(t, 0.07, 0.332, 0.677, 0.934)
    hip = rep(t, 0.135, 0.467, 0.54, 0.875)
    p = Pose(rig)
    p.turn(rx((89 if weight else 65) * hip))
    p.bend("spine", rx(39 * curl))
    p.bend("head", rx(32 * chin))
    back = 0.018 + 0.219 * math.sin(math.pi * hip / 2)
    top = 0.16 if weight else 0
    p.hips((0, back, top + 0.09 + math.sqrt(0.819 ** 2 - back ** 2)))
    f = Frame(p, hands=() if weight else SIDES)
    for s in SIDES:
        foot = Foot(rig, s, 0.128, -5)
        ankle, turn = foot.place(0, top)
        p.leg(s, ankle, (s * 0.1, -1, 0), turn)
        if weight:
            pt = straight_grip(p, s, 0.053 * s, -0.207 - 0.138 * hip)
            p.hold(s, pt, -Z, Y, (0.33 * s, 1, 0.103), pronated=True)
        else:
            long_arm(p, s, (s * 0.042, -0.167 + 0.146 * hip, -1), pole=(s * 0.43, 1, 0))
    if weight:
        platform(f, -0.053, top, 0.522, 0.408)
        f.item("dumbbell", (f.grip(1) + f.grip(-1)) / 2, joint="hand1")
    return f


add("dumbbell side bend", bend, loaded=True, side=-1, az=19, el=7, frames=80)
add("standing oblique crunch", bend, loaded=True, high=True, side=-1, az=26, el=11, frames=77)
add("standing side bend", bend, loop=False, side=-1, az=18, el=10, frames=69)
add("standing side bend flow", bend, flow=True, az=12, el=8, frames=111)
add("torso twists", twists, az=17, el=18, frames=95)
add("jefferson curl", roll_down, az=111, el=9, frames=126)
add("pilates roll down", roll_down, weight=False, az=73, el=10, frames=111)
