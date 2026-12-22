"""Floor bridges with head and shoulder contact, rolling supports and heel straps."""
import math

from mathutils import Vector
from equipment import SHOE_PROFILE
from exercises.glute_bridge import bridge_solver
from pose import lerp, rep

from . import add
from .common import Frame, SIDES, X, Y, Z, band_loop, rx, rz, stroke
from .squats import dome


def on_ball(width, ahead, pitch, radius=0.268):
    """Raise each heel just far enough to be tangent to the curved surface."""
    shoe = rx(pitch)
    height = 0
    for z, _, y, a, b in SHOE_PROFILE:
        for i in range(16):
            u = math.pi * i / 8
            v = shoe @ Vector((width + a * math.cos(u), y + b * math.sin(u), z - 0.09)) - Y * ahead
            h = radius ** 2 - v.x ** 2 - v.y ** 2
            if h > 0:
                height = max(height, radius + math.sqrt(h) - v.z)
    return height


def bridge_angle(y, height):
    """Keep shoulder, hip and knee aligned while the supported heels move.

    A straight trunk and thigh form one side of a triangle, the shin the
    other. Refine the shoulder pivot height as the shoulder blades roll.
    """
    d = 1
    for _ in range(4):
        reach, rise = 0.073 - y, height - (0.097 + 0.034 * d)
        distance = math.hypot(reach, rise)
        along = (distance ** 2 + 0.98 ** 2 - 0.419 ** 2) / (2 * distance)
        d = math.degrees(math.atan2(rise, reach) + math.acos(min(1, along / 0.98))) / 25
    return d


def elevated(rig, t, *, support="fixed"):
    d = stroke(t)
    suspended = support == "straps"
    rolling = support == "curl"
    if suspended:
        y = lerp(-1.302, -0.908, d)
        angle = lerp(-78, -22, d)
        width = 0.134
        height = 1.721 - math.sqrt(1.41 ** 2 - (y + 1.269) ** 2 - (width - 0.056) ** 2)
    else:
        ball = lerp(-1.239, -0.924, d) if rolling else -1.239
        angle = lerp(-69, -8, d) if rolling else lerp(-82, -69, d)
        width = 0.102
        y = ball + (lerp(0.022, 0.067, d) if rolling else lerp(0.093, 0.022, d))
        height = on_ball(width, ball - y, angle)
    lift = bridge_angle(y, height)
    if support == "fixed":
        lift = bridge_angle(ball + 0.022, on_ball(width, -0.022, -69)) * d
    p = bridge_solver(rig)(lift)
    f = Frame(p)
    for s in SIDES:
        ankle = Vector((s * width, y, height))
        p.leg(s, ankle, (s * 0.059, -0.42, 1), rx(angle) @ rz(-s * 9.167))
        if suspended:
            anchor = Vector((s * 0.056, -1.269, 1.721))
            junction = anchor.lerp(ankle, 0.858)
            f.tube(anchor, junction, 0.014, "frame")
            f.tube(anchor.lerp(ankle, 0.754), junction, 0.018, "band")
            cradle = ankle - 0.096 * Z
            for side in SIDES:
                end = cradle + X * (side * 0.07)
                f.tube(junction, end, 0.013, "frame")
            f.tube(cradle - 0.07 * X, cradle + 0.07 * X, 0.016, "rubber")
    if suspended:
        f.disc((0, -1.269, 1.721), 0.023, 0.45, "chrome")
    else:
        f.ball((0, ball, 0.268), 0.268)
    return f


def floor(rig, t, *, mode="plain", hold=False):
    march, raised = mode == "march", mode == "dome"
    d = 1 if march else stroke(t, hold)
    p = bridge_solver(rig)(d * (1.491 if raised else 1))
    f = Frame(p)
    if raised:
        dome(f, -0.817)
    for s in SIDES:
        if mode == "single" and s == -1:
            p.delta["thigh-1"] = rx(-120)
            p.delta["shin-1"] = rx(-116)
            p.delta["foot-1"] = rx(-103)
            continue
        pole = 0.23 + 0.124 * d if mode == "band" else 0.112
        p.leg(s, (s * (0.101 if raised else 0.143), -0.802 if raised else -0.827, 0.305 if raised else 0.09),
              (s * pole, -0.45, 1), rz(-s * 4))
        if march:
            step = rep(t * 2 - (0 if s == 1 else 1), 0.025, 0.448, 0.532, 0.945)
            for bone, goal in [("thigh", -166), ("shin", -81), ("foot", -78)]:
                key = f"{bone}{s}"
                start = p.delta[key].to_quaternion()
                p.delta[key] = start.slerp(rx(goal).to_quaternion(), step).to_matrix()
    if mode in ("band", "march"):
        band_loop(f, along=0.765, rolling=march)
    return f


for key, mode in [
    ("glute bridge hold", "plain"),
    ("single leg glute bridge", "single"),
    ("single-leg glute bridge hold", "single"),
    ("balance dome glute bridge", "dome"),
    ("banded glute bridge", "band"),
    ("glute bridge march", "march"),
]:
    still = key.endswith("hold")
    add(key, floor, mode=mode, side=1 if mode == "single" else None, hold=still,
        active=["glutes", "quads"] if mode == "march" else None,
        loop=not still, frames=95 if mode == "march" else 72,
        az=57 if mode == "march" else 115, el=24 if mode == "march" else 12)
add("stability ball hip bridge", elevated, az=112, el=12)
add("stability ball leg curl", elevated, support="curl", az=119, el=14, frames=78)
add("trx hamstring curl", elevated, support="straps", az=113, el=13, frames=76)
