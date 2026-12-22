"""Heel lifts over a rounded block, including guided, seated and inclined loads."""
import math

from mathutils import Vector
from hips_props import AXLE, CROWN
from pose import Pose, lerp, rep
from squats_pose import trunk_lean, trunk_point

from . import add
from .common import Frame, SIDES, X, Y, Z, arm, hanging_bell, relaxed, rx, rz, straight_wrist, stroke
from .presses import smith
from .squats import shoulder_bar


def roll(angle):
    """Arc length fixes the contact point on the sole as it crosses the barrel."""
    shoe = rx(angle)
    offset = 0.135 + CROWN * math.radians(angle)
    ankle = Z * AXLE + shoe @ Vector((0, offset, CROWN + 0.09))
    return ankle, shoe


def carriage(f, slide, tilt, load):
    """A pair of shoulder pads and handles on a rigid sled traveling along two rails."""
    p = f.pose
    local = lambda xyz: trunk_point(p, xyz)
    top = local((0, 0.25, 1.605))
    f.box(top, (0.827, 0.081, 0.074), "steel", tilt)
    axis = tilt @ Z
    if slide:
        f.box(local((0, 0.166, 1.312)), (0.427, 0.091, 0.961), "pad", tilt)
    for s in SIDES:
        pad = local((0.183 * s, 0.025, 1.584))
        f.box(pad, (0.148, 0.364, 0.086), "pad", tilt)
        f.tube(top + X * (s * 0.183), pad, 0.03)
        handle = local((s * 0.246, -0.219, 1.471))
        straight_wrist(p, s, handle, tilt @ Vector((s * 0.51, 0.04, -1)), -s * X)
        f.tube(pad - tilt @ (0.128 * Y), handle + 0.072 * axis, 0.021)
        f.tube(handle - axis * 0.086, handle + axis * 0.078, 0.019, "rubber")
        runner = top + X * (s * 0.385)
        # The sled moves strictly along the rail. Project back to a fixed height.
        base = runner - axis * ((runner.z - 0.047) / axis.z)
        base.y = round(base.y, 4)
        base.z = 0.047
        end = base + axis * (2.377 if slide else 1.975)
        f.tube(base, end, 0.024, "chrome")
        f.tube(runner - 0.128 * axis, runner + 0.103 * axis, 0.043, "rubber")
        f.tube(runner, runner + X * (s * 0.245), 0.022, "chrome")
        f.disc(runner + X * (s * 0.163), load, 0.058)
        f.box(end, (0.087, 0.105, 0.051), "frame", tilt)
        if slide:
            f.post((end.x, end.y, 0.047), end.z - 0.047)
            f.tube(base, (base.x, 0.055, 0.047), 0.029, "frame")
        start_y, end_y = (base.y - 0.086, end.y + 0.115) if slide else (-0.371, 0.602)
        f.box((base.x, (start_y + end_y) / 2, 0.024), (0.076, end_y - start_y, 0.048), "frame")


def hack(rig, t, *, calf=False):
    p = Pose(rig)
    f = Frame(p)
    tilt = rx(-39)
    offset = Z * 0.388
    if calf:
        ankle, shoe = roll(lerp(-13, 31, stroke(t)))
        f.item("calf-block", offset, tilt)
        back, stance = 0.253, 0.142
        height = ankle.z + math.sqrt(0.827 ** 2 - (back - ankle.y) ** 2 - (stance - 0.085) ** 2)
        footboard = (0, -0.137, -0.035)
    else:
        ankle, shoe = Z * 0.09, rx(0)
        back, stance = 0.319, 0.204
        height = lerp(0.842, 0.393, rep(t, 0.048, 0.482, 0.56, 0.949))
        footboard = (0, -0.061, -0.035)
    p.hips((0, back, height))
    for s in SIDES:
        p.leg(s, ankle + s * X * stance, (s * (0.18 if calf else 0.422), -1, 0),
              shoe @ rz(s * (-6 if calf else 9)))
    p.turn(tilt, Vector())
    p.root += offset
    carriage(f, True, tilt, 0.174)
    f.box(offset + tilt @ Vector(footboard), (0.825, 0.528, 0.07), "rubber", tilt)
    for s in SIDES:
        foot = offset + tilt @ Vector((s * 0.384, 0.096, -0.035))
        f.post((foot.x, foot.y, 0.002), foot.z - 0.002, 0.058)
    return f


def donkey(f, loaded):
    p = f.pose
    height = 0.814 if loaded else 0.657
    f.box((0, -0.605, height), (0.569, 0.508, 0.078))
    f.box((0, -0.655, 0.038), (0.629, 0.434, 0.076), "frame")
    f.post((0, -0.655, 0.067), height - 0.088, 0.089)
    for s in SIDES:
        if loaded:
            arm(p, s, rx(-2), rx(-90))
            continue
        hand = Vector((s * 0.216, -0.767, 0.745))
        straight_wrist(p, s, hand, (s * 0.19, 1, -0.26), -s * X)
    if loaded:
        pad = p.head("thigh1") + Vector((-0.085, -0.026, 0.179))
        f.box(pad, (0.442, 0.214, 0.074))
        f.disc(pad + Z * 0.051, 0.023, 1.136, "chrome")
        for s in SIDES:
            f.rail(0.353 * s, pad.y, 1.515)
            f.disc(pad + Vector((s * 0.353, 0, 0.051)), 0.048, 0.125, "rubber", Z)
            f.disc(pad + Vector((s * 0.49, 0, 0.051)), 0.176, 0.066)


def standing(rig, t, *, style="free", hold=False):
    p = Pose(rig)
    f = Frame(p)
    f.item("calf-block", Vector())
    hinged = style in ("donkey", "loaded")
    guided = style in ("smith", "machine")
    lift = stroke(t, hold)
    ankle, shoe = roll(lerp(-12, 31, lift))
    trunk_lean(p, 74 if hinged else 0 if guided else 3.8, gaze=0.29)
    back = 0.154 if hinged else 0.024 if guided else ankle.y - 0.083
    one = style == "one"
    height = ankle.z + math.sqrt(0.831 ** 2 - (back - ankle.y) ** 2 - 0.049 ** 2)
    if style == "loaded":
        # Keep the elbows over the fixed pad as the pelvis rises and falls.
        p = f.pose = Pose(rig)
        trunk_lean(p, math.degrees(math.acos((1.234 - height) / 0.567)), gaze=0.29)
    p.hips((0.095 if one else 0, back, height))
    for s in SIDES:
        if one and s == -1:
            p.leg(s, ankle + Vector((0.006, 0.173, 0.119)), (-0.21, -1, 0), rx(58) @ rz(4))
        else:
            p.leg(s, ankle + X * (s * 0.134), (0.105 * s, -1, 0), shoe @ rz(-5 * s))
    if hinged:
        donkey(f, style == "loaded")
    elif style in ("bar", "smith"):
        bar = shoulder_bar(f)
        if guided:
            smith(f, bar.y, height=1.982, load=bar.z)
    elif style == "machine":
        carriage(f, False, rx(0), 0.142)
    elif one:
        f.box((-0.432, -0.018, 0.911), (0.033, 0.864, 1.822), "guide")
        straight_wrist(p, -1, (-0.369, -0.305, 1.487), (-1, 0.03, -1), -X)
        relaxed(p, 1)
    else:
        for s in SIDES:
            relaxed(p, s)
    return f


def seated(rig, t, *, toe=False):
    p = Pose(rig)
    f = Frame(p)
    d = stroke(t)
    seat = 0.871 if toe else 0.555
    p.hips((0, 0, seat + 0.125))
    f.box((0, -0.094, seat - 0.041), (0.454, 0.543, 0.082))
    f.post((0, -0.022, 0.048), seat - 0.12, 0.084)
    f.box((0, -0.022, 0.027), (0.602, 0.36, 0.054), "frame")
    ankle, shoe = roll(lerp(-14, 32, d))
    if not toe:
        f.item("calf-block", (0, -0.552, 0))
    for s in SIDES:
        if toe:
            p.delta[f"thigh{s}"] = rx(-89)
            p.delta[f"shin{s}"] = rx(-13 if s == 1 else 9)
            p.delta[f"foot{s}"] = rx(lerp(16, -36, d) if s == 1 else 18) @ rz(-s * 8)
        else:
            p.leg(s, ankle + Vector((s * 0.141, -0.552, 0)), (s * 0.052, -0.715, 1), shoe @ rz(-s * 6))
        straight_wrist(p, s, (s * 0.241, -0.159, seat + 0.063), (s * 0.56, 1, -0.4), -s * X)
        f.disc((s * 0.241, -0.159, seat + 0.063), 0.021, 0.189, axis=Y)
        f.post((s * 0.241, -0.088, seat - 0.042), 0.105, 0.035)
    if toe:
        hook = p.head("foot1") + p.delta["foot1"] @ Vector((0.018, -0.139, 0.015))
        hanging_bell(f, hook, radius=0.075)
    else:
        knee = p.head("shin1")
        pad = Vector((0, knee.y + 0.063, knee.z + 0.119))
        f.box(pad, (0.44, 0.137, 0.087))
        f.disc(pad + Z * 0.054, 0.021, 1.016, "chrome")
        for s in SIDES:
            start = Vector((s * 0.353, 0.167, seat))
            f.post((start.x, start.y, 0.047), seat - 0.046, 0.051)
            f.box((start.x, -0.17, 0.026), (0.071, 0.812, 0.052), "frame")
            f.tube(start, pad + X * start.x + Z * 0.054, 0.023)
            f.disc(pad + Vector((s * 0.418, 0, 0.054)), 0.112, 0.049)
    return f


for key, style, az in [
    ("barbell calf raise", "bar", 121),
    ("bodyweight calf raise", "free", 137),
    ("calf raise hold", "free", 128),
    ("single leg calf raise", "one", 119),
    ("smith machine calf raise", "smith", 124),
    ("standing calf raise", "machine", 127),
    ("donkey calf raise", "donkey", 122),
    ("plate-loaded donkey calf raise", "loaded", 114),
]:
    still = key == "calf raise hold"
    add(key, standing, style=style, side=1 if style == "one" else None,
        hold=still, loop=not still, az=az, el=11)
add("hack squat", hack, az=53, el=18, frames=79)
add("hack squat calf raise", hack, calf=True, az=109, el=14)
add("seated calf raise", seated, az=112, el=12)
add("kettlebell tibialis raise", seated, toe=True, side=1, focus="tibialis anterior", az=42, el=16)
