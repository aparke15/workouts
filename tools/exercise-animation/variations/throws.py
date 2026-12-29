"""Medicine ball throws with independent flight between release and catch."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp, rep
from squats_pose import Foot, curve, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, rz
from .crunches import body, planted


RADIUS = 0.114


def cradle(p, pitch, span, *, yaw=0, spread=0):
    """Keep both open palms tangent to the ball. Arms can follow through
    and then open up to receive the rebound independently of its flight."""
    sh = (p.head("arm1") + p.head("arm-1")) / 2
    turn = rz(yaw) @ rx(-pitch)
    target = sh + turn @ (-Y * span)
    scoop = 164 * (0.665 - span)
    for s in SIDES:
        out = turn @ (s * X)
        axis = turn @ rx(-scoop) @ -Y
        grip = target + out * (RADIUS + 0.019 + spread)
        pole = s * 0.62 * X - Z
        p.hold(s, grip, axis, -out, turn @ pole, forearm_roll=s * 37)
    return target


def against_wall(rig, t, *, motion, count, release, strike, catch, wall, width, height, lateral=False):
    k = t * count
    f, ball = motion(rig, k)
    # The wall reverses the normal velocity. Gravity
    # acts throughout the flight, including the return to the two hands.
    axis = 0 if lateral else 1
    sign = 1 if lateral else -1
    if release < k < catch:
        a = motion(rig, release)[1]
        b = motion(rig, catch)[1]
        u = (k - release) / (catch - release)
        ball = a.lerp(b, u)
        ball.z += 4.905 * (k - release) * (catch - k) / 400
        contact = sign * (wall - RADIUS)
        if k <= strike:
            ball[axis] = lerp(a[axis], contact, (k - release) / (strike - release))
        else:
            ball[axis] = lerp(contact, b[axis], (k - strike) / (catch - strike))
    f.ball(ball, RADIUS)
    center = Vector((0, 0, height / 2))
    center[axis] = sign * (wall + 0.025)
    f.box(center, (width, 0.05, height), "guide", rz(90 if lateral else 0))
    return f


def wall_squat(rig, k):
    d = curve([(1, 0), (16, 1), (18, 1), (27, 0), (43, 0), (49, 0.219), (60, 0)], k)
    rise = rep(k, 21, 27, 30, 38)
    p = Pose(rig)
    trunk_lean(p, 4 + d * 22 - rise * 6, gaze=0.82)
    p.bend("head", rx(-24 * rep(k, 19, 27, 41, 53)))
    p.hips((0, 0.024 + 0.184 * d ** 0.64 - rise * 0.063, 0.903 - d * 0.481 + rise * 0.055))
    for s in SIDES:
        foot = Foot(rig, s, 0.224, 13)
        ankle, turn = foot.place(0, pitch=rise * 17)
        p.leg(s, ankle, foot.direction, turn)
    pitch = curve([(0, -12), (16, -26), (21, -18), (27, 66), (30, 75), (38, 62),
                   (43, 51), (49, -13), (60, -12)], k)
    span = curve([(0, 0.312), (18, 0.301), (23, 0.348), (27, 0.657), (30, 0.67), (38, 0.562),
                  (43, 0.61), (49, 0.304), (60, 0.312)], k)
    ball = cradle(p, pitch, span, spread=rep(k, 27, 31, 39, 43) * 0.052)
    return Frame(p, hands=SIDES), ball


def throwing_situp(rig, k):
    up = curve([(1, 1), (22, 0), (25, 0), (38, 1), (44, 1), (54, 0.876), (68, 1)], k)
    p = body(rig, 82 * up, 4 - 69 * up ** 1.48, -6 + 17 * math.sin(math.pi * up) + 7 * up)
    planted(p, 0.421, 0.179)
    pitch = curve([(0, -8), (10, 66), (22, 181.45), (25, 181.45), (31, 103), (38, 8),
                   (40, 3), (46, 16), (50, 8), (55, -5), (68, -8)], k)
    span = curve([(0, 0.309), (10, 0.513), (22, 0.641), (25, 0.641), (38, 0.646),
                  (41, 0.665), (46, 0.53), (50, 0.57), (56, 0.311), (68, 0.309)], k)
    ball = cradle(p, pitch, span, spread=rep(k, 38, 41, 47, 50) * 0.071)
    return Frame(p, hands=SIDES), ball


def lateral(rig, k):
    p = Pose(rig)
    # Load the left hip, lift the rear heel, turn about the planted toe.
    coil = curve([(0, -23), (13, -57), (16, -53), (28, 68), (32, 78), (43, 64),
                  (49, 36), (64, -23)], k)
    turn = 31 * rep(k, 14, 29, 40, 56) - 13 * rep(k, 0, 12, 14, 22)
    shift = 0.076 * math.sin(math.radians(coil))
    p.turn(rz(turn))
    p.bend("spine", rz(coil) @ rx(8) @ rz(-turn))
    p.bend("head", rz((61 - coil) * 0.41))
    p.hips((shift, 0.072, 0.838 + 0.046 * rep(k, 16, 29, 41, 54)))
    for s in SIDES:
        pivot = 1 if s < 0 else 0
        lift = pivot * rep(k, 17, 29, 42, 55)
        foot = Foot(rig, s, 0.247, -7 if s < 0 else 12)
        ankle, shoe = foot.place(0, pitch=lift * 31)
        toe = ankle + shoe @ foot.sole
        roll = rz(43 * lift)
        p.leg(s, toe + roll @ (ankle - toe), roll @ foot.direction, roll @ shoe)
    pitch = curve([(0, -43), (14, -49), (27, -2), (32, 3), (37, -5), (49, -29), (64, -43)], k)
    span = curve([(0, 0.431), (14, 0.451), (27, 0.64), (30, 0.664), (34, 0.595),
                  (37, 0.615), (48, 0.378), (64, 0.431)], k)
    ball = cradle(p, pitch, span, yaw=coil, spread=rep(k, 27, 30, 34, 37) * 0.064)
    return Frame(p, hands=SIDES), ball


def slam_pose(rig, k):
    p = Pose(rig)
    d = curve([(0, 0), (18, 0), (25, 0.234), (31, 0.78), (40, 1), (43, 1), (62, 0)], k)
    tip = rep(k, 10, 18, 20, 27)
    hinge = curve([(0, 4), (18, -8), (25, 31), (33, 56), (41, 59), (62, 4)], k)
    trunk_lean(p, hinge, gaze=0.393)
    p.hips((0, 0.033 + 0.207 * d ** 0.68 - 0.073 * tip, 0.904 + 0.067 * tip - d * 0.525))
    for s in SIDES:
        foot = Foot(rig, s, 0.225, 10)
        ankle, shoe = foot.place(0, pitch=tip * 21)
        p.leg(s, ankle, foot.direction, shoe)
    pitch = curve([(0, -15), (18, 83), (20, 81), (26, -23), (32, -55), (40, -59),
                   (43, -59), (52, -46), (62, -15)], k)
    span = curve([(0, 0.307), (14, 0.641), (18, 0.664), (26, 0.606), (34, 0.556), (40, 0.65),
                  (43, 0.65), (50, 0.549), (62, 0.307)], k)
    ball = cradle(p, pitch, span, spread=rep(k, 26, 31, 36, 40) * 0.051)
    return Frame(p, hands=SIDES), ball


def slam(rig, t):
    k = t * 64
    f, ball = slam_pose(rig, k)
    if 26 < k < 40:
        a = slam_pose(rig, 26)[1]
        b = slam_pose(rig, 40)[1]
        elapsed = min(k - 26, 4)
        ball = a.lerp(b, elapsed / 4)
        ball.z += 4.905 * elapsed * (4 - elapsed) / 400
    f.ball(ball, RADIUS)
    return f


def throw(name, motion, count, timing, wall, width, height, az, el, lateral=False):
    release, strike, catch = timing
    add(name, against_wall, motion=motion, count=count, frames=count, release=release,
        strike=strike, catch=catch, wall=wall, width=width, height=height, az=az, el=el,
        lateral=lateral)


throw("wall ball", wall_squat, 62, (27, 35, 43), 0.973, 0.906, 3.002, 64, 9)
throw("sit-up and throw", throwing_situp, 71, (38, 44, 50), 1.591, 0.868, 1.355, 64, 19)
throw("medicine ball side throw", lateral, 66, (27, 32, 37), 1.644, 1.464, 2.072, 12, 21, True)
add("medicine ball slam", slam, frames=64, az=52, el=12)
