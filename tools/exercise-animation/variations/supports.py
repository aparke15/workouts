"""Elbow pads, rotating press levers and the edge of a flat bench."""

from mathutils import Vector

from pose import Pose, ease, lerp, rep
from pulls import grasp
from . import add
from .common import Frame, SIDES, X, Y, Z, arm, rx, ry, rz, sit, stroke
from .hangs import together
from .tabletop import palm


def captain(rig, t, *, bent=False):
    d = stroke(t)
    p = Pose(rig)
    curl = ease((d - 0.343) / 0.657)
    angle = (32 if bent else 23) * curl
    p.turn(rx(-angle))
    p.bend("spine", rx(angle))
    p.place("spine", (0, 0, 1.49), (0, 0, 1.653))
    if bent:
        thigh = -5 - 109 * d - 14 * curl
        shin = thigh + 4 + 114 * ease(d / 0.835)
    else:
        thigh = -5 - 99 * d
        shin = thigh + 2
    together(p, thigh, shin, shin + 27)
    f = Frame(p)
    f.box((0, 0.163, 1.344), (0.364, 0.079, 0.614))
    f.box((0, 0.223, 1.368), (0.641, 0.057, 0.059), "frame")
    f.box((0, 0.223, 1.129), (0.641, 0.057, 0.059), "frame")
    for s in SIDES:
        # The armrests and grips stay still throughout pelvic tilt.
        arm(p, s, ry(-s * 7), rx(-90))
        grip = f.grip(s)
        post = grip.x
        f.box((post, -0.146, 1.253), (0.135, 0.424, 0.062))
        f.box((post, -0.073, 1.193), (0.065, 0.648, 0.058), "steel")
        f.rail(post, 0.224, 1.72, 1.051)
        f.tube((post, grip.y, 1.176), grip + Z * 0.108, 0.018, "steel")
        f.tube(grip - Z * 0.067, grip + Z * 0.091, 0.021, "rubber")
        f.box((post, -0.052, 0.341), (0.131, 0.241, 0.041), "rubber")
        f.box((post, 0.074, 0.307), (0.063, 0.351, 0.042), "frame")
    return f


def dip_press(rig, t, *, plates=False):
    f = sit(rig, height=0.561, foot=0.435, bench=False)
    p = f.pose
    d = stroke(t)
    f.box((0, -0.071, 0.406), (0.357, 0.419, 0.068))
    f.box((0, 0.163, 0.782), (0.315, 0.064, 0.621))
    f.post((0, 0.225, 0.026), 1.03, 0.073)
    f.box((0, 0.076, 0.346), (0.078, 0.612, 0.052), "steel")
    f.box((0, 0.201, 0.029), (0.947, 0.121, 0.058), "frame")
    f.box((0, 0.408, 0.68), (0.923, 0.071, 0.083), "frame")
    swing = rx(lerp(-21, 22.5, d))
    for s in SIDES:
        pivot = Vector((s * 0.423, 0.408, 0.68))
        f.rail(pivot.x, pivot.y, 0.693, 0.914)
        f.disc(pivot, 0.063, 0.115)
        end = pivot + swing @ -Y * 0.538
        grip = end - X * (s * 0.133)
        grasp(p, s, grip, rx(lerp(104, 165, d)) @ ry(180), (s * 0.249, 1, 0))
        f.tube(pivot, end, 0.032)
        f.tube(end, grip + X * (s * 0.033), 0.02)
        f.tube(grip - 0.073 * X, grip + 0.073 * X, 0.021, "rubber")
        if plates:
            tip = pivot + swing @ Y * 0.342
            f.tube(pivot, tip, 0.03)
            f.tube(tip, tip + s * X * 0.201, 0.023, "chrome")
            f.disc(tip + s * X * 0.087, 0.182, 0.064)
            f.disc(tip + s * X * 0.124, 0.059, 0.012, "steel")
        else:
            joint = pivot + swing @ Y * 0.166
            f.tube(pivot, joint, 0.024)
            f.tube(joint, (0, 0.652, joint.z), 0.016)
    if plates:
        f.tube((-0.187, -0.133, 0.464), (-0.166, -0.133, 0.679), 0.017, "pad")
        f.tube((0.187, -0.133, 0.464), (0.166, -0.133, 0.679), 0.017, "pad")
        f.tube((-0.171, -0.133, 0.681), (0.171, -0.133, 0.681), 0.021, "pad")
    else:
        f.rail(0, 0.652, 0.966)
        f.box((0, 0.652, joint.z - 0.184), (0.349, 0.141, 0.327), "rubber")
        f.tube((0, 0.652, joint.z - 0.174), (0, 0.652, joint.z), 0.013, "chrome")
    return f


def bench_dip(rig, t, *, pause=False):
    d = rep(t, 0.043, 0.309, 0.634, 0.965) if pause else stroke(t)
    p = Pose(rig)
    p.turn(rx(3 - 9 * d))
    p.place("spine", (0, 0, 1.49), (0, -0.189 + 0.051 * d, 1.025 - 0.269 * d))
    f = Frame(p, hands=SIDES)
    f.bench((0, 0.14, 0), 90)
    for s in SIDES:
        p.leg(s, (s * 0.137, -0.672 if pause else -0.87, 0.09), (s * 0.088, -0.31, 1), rz(s * 5))
        palm(p, s, (s * 0.239, 0.037, 0.472), (s * 0.215, 1, 0), yaw=7 * s)
    return f


add("captain's chair knee raise", captain, bent=True, az=55, el=12)
add("captain's chair leg raise", captain, az=58, el=11)
add("seated dip machine", dip_press, az=112, el=15)
add("plate-loaded seated dip machine", dip_press, plates=True, az=116, el=16)
add("bench dips", bench_dip, az=115, el=15)
add("triceps dip hold on bench", bench_dip, pause=True, frames=96, until=0.62, az=111, el=14)
