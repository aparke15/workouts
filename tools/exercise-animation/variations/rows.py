"""Unsupported rows. Separate bar paths, neutral pulls and flared elbow arcs."""

import math
from mathutils import Vector

from pose import Pose, lerp, rep
from pulls import grasp, reach
from exercises.dumbbell_row import BENCH, HIPS, support
from . import add
from .common import Frame, SIDES, X, Y, Z, arm, hinge, rx, ry, rz, stroke
from .presses import smith


def retract(p, a, sides=SIDES):
    for s in sides:
        # Draw the blades together in rib-cage space even on a steep hinge.
        trunk = p.delta["spine"]
        p.bend(f"scapula{s}", trunk @ rz(s * lerp(-4, 7, a)) @ trunk.transposed())


def hang_level(p, width, y, hand):
    offset = hand @ (p.grip(1) - p.rest("hand1"))
    shoulder = p.head("arm1")
    wrist = Vector((width, y, 0)) - offset
    drop = math.sqrt(reach(p) ** 2 - (wrist.x - shoulder.x) ** 2 - (wrist.y - shoulder.y) ** 2)
    return shoulder.z - drop + offset.z


def row_bar(f, a, end, start_y, width, *, reverse=False, ez=False, rear=False, guided=False):
    p = f.pose
    roll = (-12 if rear else -23) * a - (3 if rear else 11) * math.sin(math.pi * a)
    bend = math.degrees(math.atan2(0.031, 0.071)) if ez else 0

    def hand(s):
        return rx(roll) @ rz(s * bend) @ rz(0 if reverse else 180)

    start = Vector((0, start_y, hang_level(p, width, start_y, hand(1))))
    center = start.lerp(end, a)
    if guided:
        center.y = start_y
    for s in SIDES:
        pole = (s * 1.52, 0.15, 0.28) if rear else (s * (0.22 if reverse else 0.43), 1, 0.24)
        grasp(p, s, center + X * (s * width), hand(s), pole)
    if ez:
        f.ez_bar(center, roll, width)
    else:
        f.bar(center)
    if guided:
        smith(f, start_y, 1.543, center.z)


def barbell(rig, t, *, reverse=False, ez=False, guided=False, rear=False, stop=False):
    a = rep(t, 0.117, 0.347, 0.436, 0.841) if stop else stroke(t)
    pitch = 78 if stop else 73 if rear else 58 if guided else 51 if reverse else 46
    width = 0.481 if rear else 0.256 if reverse else 0.308
    y = -0.128 if stop else -0.281 if rear else -0.155 if guided else -0.182
    back = 0.302 if stop or rear else 0.221 if guided else 0.242
    height = 0.817
    if stop:
        rest = Pose(rig)
        rest.turn(rx(pitch))
        rest.hips((0, back, 0))
        retract(rest, 0)
        height = 0.205 - hang_level(rest, width, y, rz(180))
    p = hinge(rig, pitch, hips=(0, back, height))
    p.bend("head", rx(-0.22 * pitch))
    p.bend("spine", rx(-1.5 * a))
    retract(p, a)
    f = Frame(p)
    level = 1.426 if rear else 1.293 if stop else 1.177 if reverse else 1.249
    end = p.point("spine", (0, -0.157, level))
    row_bar(f, a, end, y, width, reverse=reverse, ez=ez, guided=guided, rear=rear)
    return f


def row_arm(f, s, a, *, bell=False, rear=False, face=False, steep=0):
    p = f.pose
    arc = math.sin(math.pi * a)
    if rear or face:
        upper = rx(4 + 26 * a) @ ry(-s * (7 + 76 * a))
        lower = rx((-95 if face else -9) * a - 5 * arc) @ ry(s * (6 * a - 3))
        arm(p, s, upper, lower, 180)
    else:
        upper = rx(4 + (88 + steep) * a) @ ry(-s * (7 + (5 if bell else 2) * a))
        lower = rx(-4 - 16 * arc - (16 - 0.53 * steep) * a) @ ry(-s * 5)
        arm(p, s, upper, lower)
    if bell:
        f.swivel(s, "kettlebell", rz(0 if rear else 90))
    else:
        f.weight(s)


def dumbbells(rig, t, *, bell=False, rear=False, face=False, brace=False):
    a = stroke(t)
    if brace:
        p = Pose(rig)
        p.turn(rx(62))
        p.hips(HIPS)
        support(p)
    else:
        angle = 72 if face else 67 if bell else 46
        p = hinge(rig, angle, hips=(0, 0.286 if angle > 60 else 0.249, 0.81))
    p.bend("head", rx(-13))
    sides = (1,) if brace else SIDES
    retract(p, a, sides)
    f = Frame(p)
    if brace:
        f.bench(BENCH)
    for s in sides:
        row_arm(f, s, a, bell=bell, rear=rear, face=face, steep=19 if bell else 0)
    return f


def landmine(rig, t):
    p = hinge(rig, 56, hips=(0, 0.252, 0.81), width=0.247)
    f = Frame(p)
    a = stroke(t)
    retract(p, a)
    p.bend("head", rx(-13))
    pivot = Vector((0, 1.124, 0.072))
    f.box((0, pivot.y, 0.036), (0.331, 0.263, 0.072), "rubber")
    f.disc(pivot, 0.054, 0.107, "steel")
    angle = lerp(8.92, 27.4, a)
    along, normal = rx(-angle) @ -Y, rx(-angle) @ Z
    middle = pivot + along * 1.336 + normal * 0.166
    f.tube(pivot, pivot + along * 1.941, 0.021, "chrome")
    f.tube(middle - normal * 0.169, middle, 0.021, "steel")
    f.tube(middle - X * 0.116, middle + X * 0.116)
    f.disc(pivot + along * 1.762, 0.151, 0.093, axis=along)
    f.disc(pivot + along * 1.821, 0.052, 0.027, "steel", along)
    for s in SIDES:
        center = middle + X * (s * 0.116)
        f.tube(center - Y * 0.093, center + Y * 0.093, 0.018, "rubber")
        grasp(p, s, center, rz(-s * 90), (s * 0.381, 1, 0.149))
    return f


add("bent-over barbell row", barbell, az=137, el=25)
add("bent-over ez-bar row", barbell, ez=True, az=135, el=24)
add("reverse grip bent over row", barbell, reverse=True, az=125, el=23)
add("ez bar reverse grip row", barbell, reverse=True, ez=True, az=125, el=23)
add("smith machine bent over row", barbell, guided=True, az=135, el=27)
add("smith machine reverse grip bent over row", barbell, guided=True, reverse=True, az=131, el=25)
add("pendlay row", barbell, stop=True, frames=74, az=123, el=25)
add("barbell rear delt row", barbell, rear=True, az=148, el=34)
add("bent-over dumbbell row", dumbbells, az=126, el=21)
add("double kettlebell row", dumbbells, bell=True, az=133, el=27)
add("double kettlebell rear delt row", dumbbells, rear=True, bell=True, az=144, el=34)
add("one arm kettlebell row", dumbbells, bell=True, brace=True, side=1, az=118, el=24)
add("dumbbell face pull", dumbbells, face=True, az=114, el=31, variant="bent over")
add("t-bar row", landmine, az=124, el=26)


add("single-arm dumbbell row", dumbbells, brace=True, side=1, az=111, el=24)
