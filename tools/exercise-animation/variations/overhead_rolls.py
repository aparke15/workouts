"""Controlled pelvic rolls with a fixed shoulder line and separate head support."""
import math

from mathutils import Vector
from core_pose import monotone
from pose import Pose, ease, rep

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz
from .mat import shoe, sole_height
from .seated_folds import extend
from .tabletop import palm


# Shoulder height and head angle at the changing contact patch on the
# upper back. Samples are measured on the dual-quaternion skinned body.
SUPPORT = [(0, 0.131), (10, 0.116), (20, 0.114), (30, 0.118), (40, 0.127),
           (50, 0.132), (60, 0.137), (70, 0.141), (80, 0.143), (90, 0.144)]
HEAD = [(0, -99.4), (10, -92.5), (20, -89.6), (30, -88.3), (40, -89),
        (50, -88.4), (60, -84), (70, -83), (80, -82), (90, -82)]
PAD = 0.026


def shoulders(rig, chest, pelvis, *, pad=False):
    p = Pose(rig)
    p.turn(rx(-96 - pelvis))
    p.bend("spine", rx(6 + pelvis - chest))
    if pad:
        # The folded blanket ends under the shoulders. The head remains
        # on the mat beyond it, independent of the rib cage's rotation.
        angle = monotone([(0, -106.7), (10, -100), (20, -96.9),
                          (30, -96.1), (55, -95.9), (85, -96)], chest)
    else:
        angle = monotone(HEAD, chest)
    p.delta["head"] = rx(angle)
    h = monotone(SUPPORT, chest) + (PAD if pad else 0)
    p.place("spine", p.rest("arm1") - X * 0.236, (0, 0.567, h))
    return p


def floor_press(p, narrow):
    for s in SIDES:
        position = Vector((s * (0.268 - 0.052 * narrow), -0.02, 0.032))
        palm(p, s, position, (s, 0.009, 0.026), yaw=s * 3, forearm_roll=s * 58)


def plow(rig, t):
    u = min(t, 1 - t) * 2
    up = ease((u - 0.023) / 0.344)
    curl = ease((u - 0.316) / 0.457)
    lower = ease((u - 0.573) / 0.321)
    p = shoulders(rig, 60 * curl, 99 * curl + 9 * math.sin(math.pi * curl))
    here = p.head("thigh1")
    pitch = -272
    # With the ankles straight and the legs adducted, the rest-pose
    # hip-to-ankle vector gives the toe-to-mat angle at full extension.
    leg = p.rest("foot1") - p.rest("thigh1")
    inward = math.degrees(math.atan2(leg.x, -leg.z))
    drop = math.degrees(math.asin((here.z - sole_height(rx(pitch))) / leg.length))
    for s in SIDES:
        if up < 1:
            extend(p, s)
        above = rx(-180 - 77 * curl - (13 + drop) * lower) @ ry(s * inward)
        foot = shoe(rx(-169 - 81 * curl - 22 * lower), s)
        for key, turn in ((f"thigh{s}", above), (f"shin{s}", above), (f"foot{s}", foot)):
            if up == 1:
                p.delta[key] = turn
            else:
                p.delta[key] = p.delta[key].to_quaternion().slerp(turn.to_quaternion(), up).to_matrix()
    floor_press(p, lower)
    return Frame(p, hands=SIDES)


def rollover(rig, t):
    d = rep(t, 0.054, 0.423, 0.531, 0.921)
    curl = 1 - (1 - d) ** 1.37
    wide = rep(t, 0.406, 0.55, 0.823, 0.976)
    flex = rep(t, 0.423, 0.568, 0.82, 0.987)
    p = shoulders(rig, 57 * d, 94 * curl)
    for s in SIDES:
        # Widen the legs and flex the feet before rolling the hips down.
        turn = rx(-179 - 91 * d) @ ry(s * (3.1 - 16 * wide))
        p.delta[f"thigh{s}"] = turn
        p.delta[f"shin{s}"] = turn
        p.delta[f"foot{s}"] = shoe(turn @ rx(32 - 38 * flex), s)
    floor_press(p, 0.28)
    return Frame(p, hands=SIDES)


def brace(p, s, lift, tuck):
    # The elbow stays on the blanket as the hand leaves the floor, turns
    # toward the back and supports the ribs. Use both bone lengths.
    sh = p.head(f"arm{s}")
    elbow = Vector((s * (0.306 - 0.089 * tuck), sh.y, PAD + 0.071 - 0.015 * ease(lift / 0.127)))
    elbow.y -= math.sqrt(p.length("arm1", "forearm1") ** 2 - (sh - elbow).length_squared)
    radius = p.length("forearm1", "hand1")
    across = -s * (0.023 + 0.066 * lift)
    angle = math.radians(-7.9 + 134.28 * lift)
    wrist = elbow + X * across + Vector((0, -math.cos(angle), math.sin(angle))) * math.sqrt(
        radius ** 2 - across ** 2)
    hand = rx(4 - 100 * lift) @ ry(s * 180 * lift)
    direction = hand @ -Y - s * X * (0.19 * lift)
    p.hold(s, None, direction, hand @ -Z, elbow - (wrist + sh) / 2,
           wrist=wrist, forearm_roll=s * (60 - 113 * lift))


def shoulderstand(rig, t):
    u = 2 * min(t, 1 - t)
    up = ease((u - 0.031) / 0.258)
    roll = ease((u - 0.232) / 0.528)
    stack = ease((u - 0.547) / 0.354)
    ribs = ease((u - 0.405) / 0.377)
    p = shoulders(rig, 83 * roll, 84 * roll + 21 * math.sin(math.pi * roll), pad=True)
    for s in SIDES:
        if up < 1:
            p.leg(s, (s * 0.128, -0.387, 0.09), (s * 0.061, -0.358, 1), shoe(rz(3 * s), s))
        for part, a in (("thigh", -217 - 24 * roll + 61 * stack),
                        ("shin", -79 - 42 * roll - 59 * stack),
                        ("foot", -63 - 39 * roll - 44 * stack)):
            turn = shoe(rx(a), s) if part == "foot" else rx(a) @ ry(s * 2)
            key = f"{part}{s}"
            if up < 1:
                turn = p.delta[key].to_quaternion().slerp(turn.to_quaternion(), up).to_matrix()
            p.delta[key] = turn
        brace(p, s, ribs, roll)
    f = Frame(p, hands=SIDES)
    f.box((0, 0.205, PAD / 2), (0.778, 0.736, PAD), "pad")
    return f


add("plow pose", plow, frames=159, until=0.5, dwell=20, az=114, el=15)
add("pilates roll over", rollover, frames=118, az=54, el=18)
add("supported shoulderstand", shoulderstand, frames=169, until=0.5, dwell=18, az=118, el=15)
