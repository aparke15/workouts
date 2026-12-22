"""Standing and supported presses, cuff rotations and scapular elevation."""
import math

from mathutils import Vector
from grips import arm_arc
from pose import Pose, about, ease, lerp, rep
from presses_pose import seated, overhead
from presses_props import UPRIGHT, bench_at
from pulls import grasp

from . import add
from .arms import prone_bench
from .common import arm, cable_handle, connection, hinge, pulley, relaxed, rx, ry, rz, sit, stroke
from .presses import smith
from .scene import Frame, Pin, SIDES, X, Y, Z


def rack(p, s, lift, *, neutral=False, arnold=False, bell=False):
    """From the front rack to a vertical stack above the shoulder."""
    shoulder = p.head(f"arm{s}")
    x = lerp(0.258 if bell else 0.189 if arnold else 0.401, 0.231, lift)
    if arnold:
        x += 0.161 * math.sin(lift * math.pi)
    y = shoulder.y - lerp(0.285 if arnold else 0.196 if bell else 0.148, 0.018, lift)
    z = lerp(shoulder.z + (0.027 if bell or arnold else 0.105), overhead(p, 0.231, y), lift)
    palm = rz(s * 180 * lift) @ Y if arnold else -X * s if neutral or bell else -Y
    pole = (s * (0.41 if bell else 0.87), -0.75, -1)
    p.hold(s, (s * x, y, z), Z, palm, pole, pronated=not (neutral or bell or arnold))


def lockout(p, s, lift):
    # Ease the shoulder into external rotation only as the elbow finishes
    # extending. Rotating along the humerus preserves the wrist and elbow.
    upper = f"arm{s}"
    axis = p.head(f"forearm{s}") - p.head(upper)
    p.delta[upper] = about(axis, s * 21 * ease((lift - 0.56) / 0.44)) @ p.delta[upper]


def push_cycle(t):
    # The legs reverse before the bar leaves the shoulders. Keep the heels
    # in contact during the dip and stabilize at the top before lowering.
    dip = ease((t - 0.032) / 0.184) - ease((t - 0.214) / 0.139)
    press = ease((t - 0.249) / 0.238) - ease((t - 0.598) / 0.353)
    return dip, press


def press_motion(rig, t, *, tool="dumbbell", bench=False, behind=False, pause=False, single=False,
                 arnold=False, push=False, hold=False, curl=False, neutral=False):
    dip, lift = 0, stroke(t, hold)
    if push:
        dip, lift = push_cycle(t)
    if pause:
        lift = rep(t, 0.133, 0.44, 0.51, 0.873)
    if curl:
        lift = rep(t, 0.293, 0.474, 0.544, 0.743)
    if bench:
        f = Frame(seated(rig, UPRIGHT), bench_at(UPRIGHT))
    else:
        p = hinge(rig, 6 * dip, (0, 0.085 * dip, 0.917 - 0.123 * dip), width=0.151)
        f = Frame(p)
    p = f.pose
    if tool == "bar":
        p.bend("spine", rx((4 if behind else -4) * (1 - lift)))
        p.bend("head", rx((11 if behind else -10) * (1 - lift)))
    p.elevate(19 * lift)
    if single:
        p.delta["scapula-1"] = p.delta["spine"].copy()
        relaxed(p, -1, spread=19 if tool == "dumbbell" else 9)
    if tool in ("bar", "smith"):
        width = 0.478 if behind else 0.367
        shoulder = p.head("arm1")
        if tool == "smith":
            y = -0.087
        else:
            depth = ease((0.881 - lift) / 0.524)
            y = shoulder.y + lerp(-0.015, 0.124 if behind else -0.141, depth)
        high = overhead(p, width, y)
        center = Vector((0, y, lerp(shoulder.z + (0.055 if behind else 0.084), high, lift)))
        for s in SIDES:
            p.hold(s, center + s * X * width, Z, -Y, (s * 0.845, 0.45 if behind else -0.68, -0.85),
                   pronated=True)
            lockout(p, s, lift)
        f.bar(center)
        if tool == "smith":
            smith(f, y, 2.08, center.z)
        return f
    for s in (1,) if single else SIDES:
        if curl and (t < 0.293 or t > 0.743):
            # Form the rack by flexing at the elbow, then open into the
            # press. Blend only the brief hand-off into the solved rack.
            c = ease((t - 0.022) / 0.234) - ease((t - 0.785) / 0.194)
            rack(p, s, 0, neutral=True)
            for bone in (f"arm{s}", f"forearm{s}", f"hand{s}"):
                end = p.delta[bone].to_quaternion()
                original = p.delta.copy()
                arm(p, s, rx(-9) @ ry(-s * 8), rx(-16 - 122 * c) @ ry(-s * 11), 90)
                turn = p.delta[bone].to_quaternion().slerp(end, ease((min(t, 1 - t) - 0.214) / 0.043))
                p.delta = original
                p.delta[bone] = turn.to_matrix()
        elif tool == "machine":
            # A pivot behind the seat makes the grip approach the shoulder
            # through an arc, moving slightly forward at mid-height.
            pivot = Vector((s * 0.566, 0.576, 1.461))
            angle = lerp(-23, 35.2, lift)
            end = pivot + rx(-angle) @ (-Y * 0.731)
            grip = end - s * X * 0.193
            p.hold(s, grip, Z, -Y, (s * 0.9, -0.73, -1), pronated=True)
            lockout(p, s, lift)
            f.post((pivot.x, pivot.y, 0.037), pivot.z - 0.037)
            f.box((pivot.x, 0.364, 0.028), (0.106, 0.762, 0.056), "steel")
            f.disc(pivot, 0.065, 0.083, "steel")
            f.tube(pivot, end, 0.027, "frame")
            f.tube(end, grip - s * X * 0.093, 0.019, "rubber")
            f.disc(pivot.lerp(end, 0.4) + s * X * 0.068, 0.157, 0.065)
            f.disc(pivot.lerp(end, 0.4) + s * X * 0.09, 0.024, 0.21, "chrome")
            continue
        else:
            rack(p, s, lift, neutral=neutral or curl, arnold=arnold, bell=tool in ("bell", "bottom"))
        lockout(p, s, lift)
        if tool in ("bell", "bottom"):
            f.weight(s, "kettlebell", rx(139 if tool == "bell" else 0))
        elif tool == "band":
            base = Vector((s * 0.211, -0.055, 0.009))
            outside = p.head(f"forearm{s}") + Vector((s * 0.069, 0, -0.005))
            collar = f.grip(s) + s * X * 0.061
            connection(f, base, outside)
            connection(f, outside, collar)
            connection(f, collar, f.handle(s))
        else:
            f.weight(s)
    if tool == "band":
        connection(f, (-0.211, -0.055, 0.009), (0.211, -0.055, 0.009))
    if tool == "machine":
        f.box((0, 0.571, 0.051), (1.154, 0.095, 0.069), "frame")
    return f


def static_load(rig, t, *, tool="bell"):
    p = Pose(rig)
    f = Frame(p)
    settle = ease((t - 0.03) / 0.5)
    relaxed(p, -1)
    if tool == "pinch":
        arm(p, 1, ry(-10), rx(-10 + 3 * settle) @ ry(-6), 90)
        p.root.z += 0.107 * (settle - 1)
        for s in SIDES:
            p.leg(s, (0.14 * s, 0, 0.09), (s * 0.14, -1, 0))
        for side in SIDES:
            f.disc(f.grip(1) + Vector((side * 0.014, 0, -0.128)), 0.154, 0.027,
                   "rubber" if side == 1 else "steel")
    else:
        # Settle a vertical forearm into the rack with the elbow tucked.
        grip = (0.268, -0.255 + 0.093 * settle, 1.423 + 0.084 * settle)
        p.hold(1, grip, Z, -X, (0.34, -0.77, -1))
        f.weight(1, "kettlebell", rx(139 if tool == "bell" else 0))
    return f


def landmine(rig, t, *, one=False, hold=False):
    extend = stroke(t, hold)
    # The sleeve travels on a fixed arc, so it finishes ahead of the feet. Lean
    # the whole body into a hold to bring the shoulder in under it.
    lean = extend if hold else 0
    f = Frame(hinge(rig, 6 + 13 * lean, (0, -0.075 * lean, (0.883 if one else 0.914) - 0.022 * lean), width=0.185,
                    feet=0))
    p = f.pose
    p.bend("head", rx(-11 * lean))
    if one:
        for s in SIDES:
            p.leg(s, (s * 0.181, s * 0.201, 0.09), (s * 0.15, -1, 0))
    x = 0.242 if one else 0
    pivot = Vector((x, -1.874, 0.081))
    a = math.radians(lerp(41.5, 58 if hold else 54 if one else 53.1, extend))
    ray = Vector((0, math.cos(a), math.sin(a)))
    end = pivot + ray * 2.07
    for s in SIDES:
        if s == -1 and one:
            relaxed(p, s, spread=13)
            continue
        hand = end + X * s * (0 if one else 0.049)
        p.hold(s, hand, (0, -0.52, 0.85), (-s, -0.18, 0), (s * 0.732, 0.53, -1))
    f.box((x, -1.874, 0.025), (0.454, 0.387, 0.05), "frame")
    f.ball(pivot, 0.07, "rubber")
    f.tube(pivot, end, 0.017)
    f.tube(end - ray * 0.415, end + ray * 0.081, 0.027, "chrome")
    f.disc(end - ray * 0.223, 0.187, 0.071, axis=ray)
    return f


for name, tool, seat, one, push in (
    ("seated barbell overhead press", "bar", True, False, False),
    ("paused overhead press", "bar", False, False, False),
    ("behind the neck press", "bar", False, False, False),
    ("push press", "bar", False, False, True),
    ("shoulder press", "dumbbell", False, False, False),
    ("seated dumbbell shoulder press", "dumbbell", True, False, False),
    ("one arm dumbbell shoulder press", "dumbbell", False, True, False),
    ("dumbbell push press", "dumbbell", False, False, True),
    ("one-arm dumbbell push press", "dumbbell", False, True, True),
    ("banded overhead press", "band", False, False, False),
    ("double kettlebell overhead press", "bell", False, False, False),
    ("one arm kettlebell shoulder press", "bell", False, True, False),
    ("one arm kettlebell push press", "bell", False, True, True),
    ("double kettlebell push press", "bell", False, False, True),
    ("one-arm kettlebell bottoms-up press", "bottom", False, True, False),
    ("machine shoulder press", "machine", True, False, False),
    ("single-arm machine shoulder press", "machine", True, True, False),
    ("smith machine shoulder press", "smith", True, False, False),
    ("seated smith machine shoulder press", "smith", True, False, False),
):
    add(name, press_motion, tool=tool, bench=seat, single=one, push=push, behind=name.startswith("behind"),
        pause=name.startswith("paused"), neutral=push or one, side=1 if one else None,
        az=122 if name.startswith("behind") else 32 if seat else 48 if push else 42, el=13,
        frames=64 if push else 86 if name.startswith("paused") else 78 if name.startswith("seated smith") else 72,
        variant="standing dumbbells" if name == "shoulder press" else None)
add("arnold press", press_motion, arnold=True, bench=True, az=31, el=11, variant="seated")
add("dumbbell curl and press", press_motion, curl=True, frames=104, az=42, el=14)
add("kettlebell overhead hold", press_motion, tool="bell", single=True, hold=True, side=1, loop=False, az=49, el=11)
add("kettlebell rack hold", static_load, side=1, loop=False, az=42, el=15)
add("kettlebell bottoms-up hold", static_load, tool="bottom", side=1, loop=False, az=22, el=13)
add("plate pinch", static_load, tool="pinch", side=1, loop=False, az=59, el=14)
add("landmine press", landmine, az=55, el=14)
add("one-arm landmine press", landmine, one=True, side=1, az=59, el=15)
add("landmine single-arm overhead hold", landmine, one=True, hold=True, side=1, loop=False, az=61, el=15)
