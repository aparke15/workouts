"""Supported single-leg sweeps, knee work and low anchor points."""
from mathutils import Vector

from pose import Pose, lerp
from squats_pose import Foot, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, band_loop, pulley, relaxed, rx, ry, rz, straight_wrist, stroke


def band_from(f, start, end, across):
    for k in SIDES:
        f.tube(start + across * (k * 0.022), end + across * (k * 0.046), 0.01, "band")


def cuff(f, cable=False):
    p = f.pose
    ankle = p.head("foot1")
    axis = (p.head("shin1") - ankle).normalized()
    f.tube(ankle + axis * 0.049, ankle + axis * 0.114, 0.053, "rubber" if cable else "band")
    return ankle + axis * 0.084


def support(f, side, high, free=True):
    p = f.pose
    straight_wrist(p, side, high, (side * 0.7, 0.3, -1), -side * X)
    if free:
        relaxed(p, -side, spread=17)


def lateral(rig, t, *, toward=False, band=True):
    d = stroke(t)
    p = Pose(rig)
    f = Frame(p)
    p.hips((-0.065, 0, 0.919))
    p.leg(-1, (-0.143, 0, 0.09), (-0.21, -1, 0), rz(4))
    # Sweep in front of the support leg on the inward pass. Hold the ankle
    # at the same height relative to the knee with the toes facing ahead.
    travel = lerp(35, -21, d) if toward else lerp(4, 49, d)
    angle = -15 if toward else -9
    swing = ry(-travel)
    p.delta["thigh1"] = swing @ rx(angle - 3)
    p.delta["shin1"] = swing @ rx(angle + 3)
    p.delta["foot1"] = swing @ rx(-7) @ rz(-8)
    inside = 1 if toward else -1
    post = inside * 0.744
    y = -0.207 if toward else -0.144
    if band:
        f.rail(post, y, 1.716)
        band_from(f, Vector((post, y, 0.156)), cuff(f), Y)
    else:
        f.box((post - 0.033, -0.053, 0.849), (0.04, 0.764, 1.698), "guide")
    support(f, inside, (post, y, 1.332))
    return f


def forward(rig, t, *, kick=False, curl=False):
    d = stroke(t)
    p = Pose(rig)
    f = Frame(p)
    trunk_lean(p, 32 if kick else 6 if curl else 2)
    p.hips((-0.038, 0.092 if kick else 0, 0.911 if kick else 0.919))
    p.leg(-1, (-0.132, 0, 0.09), (-0.205, -1, 0), rz(-4))
    if kick:
        thigh, lower = -14 + 63 * d, 14 + 63 * d
    elif curl:
        thigh, lower = -6, 13 + 103 * d
    else:
        thigh, lower = -14 - 61 * d, -5 - 63 * d
    p.delta["thigh1"] = ry(-5) @ rx(thigh)
    p.delta["shin1"] = ry(-5) @ rx(lower)
    p.delta["foot1"] = ry(-5) @ rx(lower - (15 if kick else 12 if curl else 6)) @ rz(-9)
    if kick or curl:
        y = -0.799 if kick else -0.659
        for s in SIDES:
            grip = Vector((0.221 * s, y, 1.231 if kick else 1.312))
            straight_wrist(p, s, grip, (s * 0.52, 0.8, -1), -s * X)
            f.rail(grip.x, y, 1.794)
        if kick:
            start = Vector((0.193, y + 0.069, 0.163))
            f.disc(start, 0.048, 0.041)
            f.box((start.x, y, 0.162), (0.097, 0.118, 0.113), "steel")
            f.tube(start, cuff(f, True), 0.006, "chrome")
        else:
            band_from(f, Vector((0.221, y, 0.141)), cuff(f), X)
    else:
        start = pulley(f, (0.186, 0.622, 0.179), 1.707)
        f.tube(start, cuff(f, True), 0.006, "chrome")
        f.rail(-0.47, -0.278, 1.637)
        support(f, -1, (-0.47, -0.278, 1.316))
    return f


def terminal(rig, t):
    extension = stroke(t)
    p = Pose(rig)
    f = Frame(p)
    p.hips((0, -0.069 * (1 - extension), 0.869 + 0.054 * extension))
    ankle, shoe = Foot(rig, 1, 0.134, -7).place(0, pitch=16 * (1 - extension))
    p.leg(1, ankle, (0.065, -1, 0), shoe)
    stance, other = Foot(rig, -1, 0.164, -6).place(0.19, pitch=9 * extension)
    p.leg(-1, stance, (-0.18, -1, 0), other)
    f.rail(0.134, -0.913, 1.355)
    behind = p.head("shin1") + Y * 0.064
    band_from(f, Vector((0.134, -0.913, 0.491)), behind, X)
    f.disc(behind, 0.016, 0.114, "band")
    for s in SIDES:
        relaxed(p, s)
    return f


def seated(rig, t):
    p = Pose(rig)
    f = Frame(p)
    p.hips((0, 0, 0.561))
    f.bench((0, 0.374, 0))
    for s in SIDES:
        p.leg(s, (s * 0.166, -0.422, 0.09), (s * (0.065 + 1.38 * stroke(t)), -0.84, 1), rz(s * 7))
        straight_wrist(p, s, (s * 0.173, 0.062, 0.476), (s * 0.626, 1, -0.19), -s * X)
    band_loop(f, along=0.775)
    return f


add("standing hip abduction", lateral, band=False, side=1, az=146, el=11)
add("banded standing hip abduction", lateral, side=1, az=143, el=13)
add("banded standing hip adduction", lateral, toward=True, side=1, az=26, el=16)
add("standing leg lift", forward, side=1, az=69, el=15, variant="forward with ankle cuff")
add("banded standing leg curl", forward, curl=True, side=1, az=125, el=12)
add("cable glute kickback", forward, kick=True, side=1, az=122, el=16)
add("banded terminal knee extension", terminal, az=68, el=12, side=1, frames=64)
add("banded seated hip abduction", seated, az=39, el=28)
