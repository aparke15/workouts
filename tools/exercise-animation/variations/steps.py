"""Raise the trailing knee only after the lead foot has the full load."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp, rep
from squats_pose import Foot, curve, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, arm, band_loop, rx, ry, rz
from .lunges import plant
from .squats import clasp, dome, hold_load, platform


def stepping(rig, t, *, tool="", bosu=False, prepare=False, combo=False):
    p = Pose(rig)
    f = Frame(p)
    top = 0.214 if bosu else 0.382
    box_y = -0.591 if bosu else -0.508
    if bosu:
        dome(f, box_y)
    else:
        platform(f, box_y, top, 0.631, 0.475)
    # The lunge and the initial step both lead into the same planted stance.
    start = 0.454 if combo else 0.191 if prepare else 0
    u = min(t, 1 - t) if not combo else t
    stepping_up = min(0.5, max(0, (u - start) / (1 - start * 2))) if not combo else (
        (t - start) / (1 - start))
    if combo:
        stepping_up = min(stepping_up, (0.892 - t) / 0.394)
    q = max(0, stepping_up)
    drive = curve([(0.019, 0), (0.156, 0.13), (0.41, 1)], q)
    knee = ease((q - 0.162) / 0.257)
    lean = curve([(0.02, 3), (0.152, 22), (0.423, 2)], q)
    lift = curve([(0.132, 0), (0.253, top + 0.104), (0.439, top + (0 if combo else 0.404))], q)
    swing = ease((q - 0.21) / 0.221)
    toe = curve([(0.071, 0), (0.156, 31), (0.37, 0)], q)
    front = Foot(rig, 1, 0.074 if bosu else 0.11, -7)
    rear = Foot(rig, -1, 0.11, -7)
    step = 1
    depth = backstep = raise_up = 0
    if prepare or combo:
        phase = u if prepare else t
        phase = min(phase, start)
        if combo:
            depth = rep(phase, 0.012, 0.159, 0.185, 0.314)
            backstep = rep(phase, 0.012, 0.093, 0.222, 0.31)
            raise_up = 0.123 * math.sin(math.pi * backstep)
            step = ease((phase - 0.353) / 0.097)
            raise_up += (top + 0.1) * ease((phase - 0.299) / 0.073) - 0.1 * ease((phase - 0.413) / 0.041)
        else:
            step = ease((phase - 0.065) / 0.121)
            raise_up = (top + 0.089) * ease(phase / 0.112) - 0.089 * ease((phase - 0.142) / 0.049)
    else:
        raise_up = top
    # Exit the combination by bringing the working foot from the box to the floor.
    if combo and t > 0.883:
        step = 1 - ease((t - 0.896) / 0.063)
        raise_up = top + 0.075 * ease((t - 0.883) / 0.031) - (top + 0.075) * ease((t - 0.948) / 0.052)
    a = front.place((box_y + 0.056) * step + 0.839 * backstep, raise_up, 54 * backstep)
    y = lerp(0, box_y + (0.056 if combo else -0.393), swing)
    b = rear.place(y, lift, toe)
    x = 0.07 * knee - 0.041 * math.sin(math.pi * step) - 0.026 * backstep
    y = 0.378 * depth - 0.054 * step + (box_y + 0.067) * curve(
        [(0, 0), (0.158, 0.442), (0.397, 1)], q)
    h = 0.901 - 0.393 * depth + top * drive
    trunk_lean(p, lean + 7.1 * depth)
    p.hips((x, y, h))
    plant(p, {1: a, -1: b})
    if tool:
        hold_load(f, tool)
    else:
        for s in SIDES:
            lift_arm = (-43 * knee + 29 * depth) * s
            arm(p, s, rx(12 + lift_arm) @ ry(-s * 9), rx(-61 + lift_arm) @ ry(-s * 9))
    return f


def walk_side(rig, t, *, sumo=False):
    p = Pose(rig)
    f = Frame(p)
    width = 0.264 if sumo else 0.162
    d = 0.194 if sumo else 0.258
    phase = min(t, 1 - t) * 8
    loc = {}
    for s in SIDES:
        start = 0 if s == 1 else 1
        step = ease((phase - start - 0.068) / 0.86) + ease((phase - start - 2.068) / 0.86)
        loc[s] = Vector((s * width + d * (step - 1), 0, 0.09 + 0.056 * abs(math.sin(math.pi * step))))
    x = (loc[1].x + loc[-1].x) / 2 - 0.032 * math.sin(math.pi * phase)
    trunk_lean(p, 21 if sumo else 26)
    p.hips((x, 0.125, (0.692 if sumo else 0.747) - 0.013 * math.cos(2 * math.pi * phase)))
    for s in SIDES:
        p.leg(s, loc[s], (s * (0.87 if sumo else 0.25), -1, 0), rz(s * (34 if sumo else -6)))
    clasp(p)
    band_loop(f)
    return f


add("balance dome step-up", stepping, bosu=True, side=1, az=54, el=14, frames=78)
add("step-up to balance", stepping, prepare=True, side=1, az=58, el=13, frames=97)
add("dumbbell step-up to balance", stepping, tool="pair", side=1, az=70, el=15, frames=82)
add("kettlebell step-up to balance", stepping, tool="bells", side=1, az=71, el=15, frames=82)
add("step up lunges", stepping, combo=True, az=61, el=13, frames=134, variant="bodyweight")
add("banded lateral walk", walk_side, az=151, el=13, frames=104)
add("banded sumo walk", walk_side, sumo=True, az=156, el=13, frames=110)
