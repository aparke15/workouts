"""Upper-back pivots with a fixed foot plant, hip loads and a guided bar."""
import math

from mathutils import Vector
from exercises.hip_thrust import BACK, EDGE
from pose import Pose, lerp

from . import add
from .common import Frame, SIDES, X, Y, Z, band_loop, rx, straight_wrist, stroke
from .presses import smith
from .squats import clasp


def hip_load(p, angle, radius):
    # The crease opens at lockout. The weight rests along its bisector.
    hip = p.head("thigh1")
    thigh = p.head("shin1") - hip
    fold = math.atan2(thigh.z, -thigh.y) + math.radians(angle + 90)
    normal = rx(angle + 90 - math.degrees(fold / 2)) @ Z
    return Vector((0, hip.y, hip.z)) + normal * ((0.106 + radius) / math.cos(fold / 2))


def drive(f, belt):
    p = f.pose
    f.box((0, 0.136, 0.449), (0.498, 0.292, 0.076))
    f.box((0, -0.879, 0.024), (0.668, 0.481, 0.048), "rubber")
    f.box(belt, (0.36, 0.104, 0.058))
    for s in SIDES:
        x = s * 0.345
        joint = Vector((x, 0.127, 0.353))
        point = Vector((x, belt.y, belt.z - 0.091))
        f.box((x, -0.414, 0.026), (0.067, 1.371, 0.052), "frame")
        f.post((x, 0.127, 0.047), 0.313, 0.077)
        f.tube(joint, (0, 0.127, 0.426), 0.034)
        f.disc(joint, 0.069, 0.11)
        f.tube(joint, point, 0.03, "frame")
        f.tube(point, point + X * (s * 0.248), 0.02, "chrome")
        f.disc(point + X * (s * 0.166), 0.167, 0.064)
        f.tube(point, belt + X * (s * 0.161), 0.029, "pad")
        grip = Vector((0.281 * s, -0.189, 0.526))
        f.tube(grip - Y * 0.123, grip + Y * 0.092, 0.019, "rubber")
        f.tube(grip + Y * 0.092, joint, 0.019)
        straight_wrist(p, s, grip, (s, 0.25, 0.4), -s * X)


def thrust(rig, t, *, tool, hold=False):
    d = stroke(t, hold)
    p = Pose(rig)
    f = Frame(p)
    angle = lerp(-44, -83.5, d)
    p.turn(rx(angle))
    p.bend("head", rx(lerp(17, 39, d)))
    lift = 0.047 if tool == "drive" else 0
    p.place("spine", BACK, EDGE + lift * Z)
    if tool != "drive":
        f.bench((0, 0.14, 0), 90)
    for _ in range(4 if tool == "smith" else 1):
        for s in SIDES:
            if tool == "one" and s == -1:
                p.delta["thigh-1"] = rx(-144 - 19 * d)
                p.delta["shin-1"] = rx(-49 - 19 * d)
                p.delta["foot-1"] = rx(-43 - 19 * d)
            else:
                outward = 0.183 + 0.196 * d if tool == "band" else 0.14
                p.leg(s, (s * 0.16, -0.868, 0.09 + lift), (s * outward, -0.4, 1))
        if tool == "smith":
            # Let the upper back shift on the pad so the bar never leaves its guides.
            bar = hip_load(p, angle, 0.05)
            p.root.y += -0.434 - bar.y
    if tool == "smith":
        bar = hip_load(p, angle, 0.05)
        for s in SIDES:
            p.hold(s, bar + X * (s * 0.298), (0, -1, -0.2), -Z, (s, 0.25, -0.2))
        f.bar(bar)
        f.item("foam-roller", bar, joint="hand1")
        smith(f, -0.434, height=1.354, load=bar.z)
    elif tool == "drive":
        drive(f, hip_load(p, angle, 0.027))
    elif tool in ("db", "kb"):
        bell = tool == "kb"
        center = hip_load(p, angle, 0.087 if bell else 0.069)
        turn = rx(-28 if bell else 0)
        grip = center + turn @ (Z * (0.2 if bell else 0))
        for s in SIDES:
            point = grip + X * (s * (0.052 if bell else 0.154))
            direction = Vector((-s * 0.72, -1, 0.42 if bell else -0.22))
            p.hold(s, point, direction, -Z if bell else -s * X, (s, 0.11, 0.095))
        f.item("kettlebell" if bell else "dumbbell", grip, turn, "hand1")
    else:
        if tool == "band":
            band_loop(f, along=0.746)
        for s in SIDES:
            point = p.point("spine", (s * 0.191, -0.117, 1.032))
            straight_wrist(p, s, point, (s, 0.245, -0.104), -s * X)
    return f


def kneeling(rig, t):
    d = stroke(t)
    p = Pose(rig)
    p.turn(rx(lerp(-57, -2, d)))
    p.bend("spine", rx(lerp(97, 2, d)))
    p.bend("head", rx(-14 * (1 - d)))
    for s in SIDES:
        p.delta[f"shin{s}"] = rx(86)
        p.delta[f"foot{s}"] = rx(148)
    p.place("shin1", p.rest("shin1"), (0.108, 0, 0.074))
    clasp(p, level=1.432)
    f = Frame(p)
    hip = p.head("thigh1")
    contact = Vector((0, hip.y - 0.118, hip.z + 0.058))
    f.rail(0, 0.984, 0.952)
    f.disc(contact, 0.021, 0.281, "band")
    for s in SIDES:
        start = contact + X * (s * 0.14)
        side = hip + Vector((s * 0.209 - hip.x, 0.036, 0.032))
        f.cord([start, start + Vector((s * 0.049, 0.049, 0)), side], 0.019, "band")
        f.tube(side, (0, 0.984, 0.24), 0.018, "band")
    return f


for key, tool in [
    ("banded hip thrust", "band"),
    ("dumbbell hip thrust", "db"),
    ("kettlebell hip thrust", "kb"),
    ("plate-loaded glute drive", "drive"),
    ("single-leg hip thrust", "one"),
    ("single-leg hip thrust hold", "one"),
    ("smith machine hip thrust", "smith"),
]:
    still = key.endswith("hold")
    add(key, thrust, tool=tool, side=1 if tool == "one" else None,
        hold=still, loop=not still, az=108 if tool == "smith" else 117, el=14)
add("banded kneeling hip thrust", kneeling, az=121, el=17)
