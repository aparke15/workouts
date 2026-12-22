"""Posterior-chain guides with a soft knee, an anchored cable or a free leg."""
import math

from mathutils import Vector
from exercises import back_squat, kettlebell_swing as swing_ref
from pose import Pose, ease, lerp, periodic, rep
from squats_pose import Foot, trunk_lean, trunk_point

from . import add
from .common import Frame, SIDES, X, Y, Z, arm, pulley, relaxed, rx, ry, rz, stroke
from .deadlifts import straight_grip
from .presses import smith
from .shoulders import lockout, rack
from .squats import hold_load, shoulder_bar


def rdl(rig, t, *, mode="plain", tool="pair", still=False):
    single, kick = mode == "single", mode == "kick"
    morning, through = mode == "morning", mode == "through"
    offset = single or kick
    guided = tool == "smith"
    p = Pose(rig)
    f = Frame(p)
    d = stroke(t, still)
    angle = 80 if single and tool != "bell" else 69 if tool == "bell" else 55 if guided and morning else 71
    lean = lerp(4, angle, d)
    trunk_lean(p, lean, gaze=0.216)
    back = 0.046 + (0.211 if offset else 0.244) * d
    if morning and guided:
        p.hips((0, 0, 0))
        back = 0.032 - trunk_point(p, back_squat.BAR).y
    height = min(0.906 - 0.045 * d, 0.09 + math.sqrt(0.812 ** 2 - back ** 2))
    width = 0.236 if through else 0.136 if offset else 0.217 if morning and tool == "band" else 0.156
    p.hips((0.088 if single else 0.058 if kick else 0, back, height))
    for s in SIDES:
        if single and s < 0:
            turn = rx(15 + 64 * d)
            p.delta["thigh-1"] = turn
            p.delta["shin-1"] = turn @ rx(24 - d * 21)
            p.delta["foot-1"] = rx(12 + 75 * d)
        elif kick and s < 0:
            ankle, turn = Foot(rig, s, 0.126, -3).place(0.346, 0, 38)
            p.leg(s, ankle, (-0.18, -1, 0), turn)
        else:
            p.leg(s, (s * width, 0, 0.09), (s * (0.42 if through else 0.175), -1, 0), rz(s * 6))
    if morning:
        if tool == "empty":
            trunk = p.delta["spine"]
            for s in SIDES:
                point = (s * 0.127, 0.043, 1.679)
                p.hold(s, trunk_point(p, point), trunk @ Vector((-s, 0.34, 0.81)),
                       trunk @ (-s * X), trunk @ Vector((s, -0.33, 0.26)))
        elif tool == "band":
            hold_load(f, "band")
        else:
            bar = shoulder_bar(f)
            if guided:
                smith(f, 0.032, 1.732, bar.z)
        return f
    if through:
        cable = tool == "cable"
        source = pulley(f, (0, 1.284, 0.161), 1.193) if cable else Vector((0, 1.148, 0.151))
        if not cable:
            f.rail(0, 1.164, 0.989)
        swing = rx(-14 + 63 * d)
        center = p.head("arm1") - X * 0.236 + swing @ (-Z * 0.637)
        clip = center.lerp(source, 0.162)
        if cable:
            f.tube(clip, source, 0.006, "chrome")
        for s in SIDES:
            grip = center + s * X * 0.058
            p.hold(s, grip, swing @ -Z, -s * X, swing @ Vector((s * 0.29, 1, 0)))
            f.tube(f.handle(s), clip if cable else source, 0.016 if cable else 0.011, "rope" if cable else "band")
            f.ball(grip + swing @ (Z * 0.044), 0.028, "rubber")
        return f
    if still:
        for s in SIDES:
            p.hold(s, p.point("pelvis", (s * 0.179, -0.045, 1.025)), p.delta["spine"] @ -Z,
                   -s * X, (s * 0.7, 1, 0))
        return f
    for s in SIDES:
        if offset and s == 1 and tool != "pair":
            relaxed(p, s, rx(16 * d), spread=23 + 33 * d)
            continue
        free = tool in ("bell", "pair", "one")
        x = p.head(f"arm{s}").x + s * (0.066 if tool == "pair" else 0.013) if free else s * 0.266
        if offset and tool in ("one", "bell"):
            x = lerp(x, -0.024, d)
        y = -0.132 if guided else -0.118 + 0.043 * d if tool == "ez" else -0.051 - 0.092 * d
        palm = -s * X if free else Y
        pt = straight_grip(p, s, x, y, palm)
        p.hold(s, pt, -Z, palm, (s * 0.43, 1, 0), pronated=not free)
        if free:
            f.item("kettlebell" if tool == "bell" else "dumbbell", pt, rz(90), f"hand{s}")
        if tool == "band":
            base = Vector((s * width, -0.056, 0.012))
            f.tube(f.handle(s), base, 0.014, "band")
            f.tube(base, (0, -0.056, 0.012), 0.014, "band")
    if tool == "ez":
        f.ez_bar((f.grip(1) + f.grip(-1)) * 0.5, width=0.266)
    if guided:
        f.bar()
        smith(f, -0.132, 1.61, f.grip(1).z)
    return f


def swing(rig, t, *, bell):
    p = Pose(rig)
    f = Frame(p)
    phase = (t + 0.294) % 1
    lean = periodic(swing_ref.HINGE, phase)
    trunk_lean(p, lean)
    p.hips((0, periodic(swing_ref.BACK, phase), 0.905 - periodic(swing_ref.DROP, phase)))
    for s in SIDES:
        p.leg(s, (s * 0.244, 0.02, 0.09), (s * 0.45, -1, 0), rz(s * 11))
    angle = periodic(swing_ref.ARMS, phase)
    turn = rx(-angle)
    x = 0.006 + 0.206 * ease(angle / 85)
    dy = math.sqrt(0.66 ** 2 - (0.236 - x) ** 2)
    grip = p.head("arm1") + X * (x - 0.236) + turn @ (-Z * dy)
    p.hold(1, grip, turn @ -Z, turn @ Y, turn @ Vector((0.33, 1, 0)), pronated=True)
    f.item("kettlebell" if bell else "dumbbell", grip, turn, "hand1")
    relaxed(p, -1, rx(-0.75 * angle), spread=35)
    return f


def windmill(rig, t, *, bell):
    d = rep(t, 0.032, 0.434, 0.553, 0.958)
    p = Pose(rig)
    f = Frame(p)
    p.turn(rz(-38) @ rx(58 * d) @ ry(-21 * d))
    p.bend("spine", p.delta["spine"] @ rz(26 + 41 * d) @ p.delta["spine"].transposed())
    p.hips((0.167 * d, 0.185 * d, 0.879 - 0.109 * d))
    for s in SIDES:
        p.leg(s, (s * 0.295, 0, 0.09), (-0.59 + s * 0.223, -1, 0), rz(-39 - s * 8))
    p.elevate(13)
    p.delta["scapula-1"] = p.delta["spine"].copy()
    p.bend("head", p.delta["spine"] @ rz(21) @ rx(-23 - 21 * d) @ p.delta["spine"].transposed())
    shoulder = p.head("arm1")
    p.hold(1, shoulder + Z * 0.677, Z, -X, (0.59, -0.76, 0))
    lockout(p, 1, 1)
    f.weight(1, "kettlebell" if bell else "dumbbell", rx(139) if bell else rz(0))
    shoulder = p.head("arm-1")
    direction = Vector((-0.241, -0.125, 0.262)).lerp(Vector((-0.239, -0.179, 0.867)), 1 - d) - shoulder
    p.hold(-1, None, direction, X, (-0.61, 0.6, 0), wrist=shoulder + direction.normalized() * 0.579)
    return f


for name, tool in [
    ("bodyweight good morning", "empty"), ("good morning", "bar"),
    ("banded good morning", "band"), ("smith machine good morning", "smith"),
]:
    add(name, rdl, mode="morning", tool=tool, az=117, el=14)
for name, tool in [
    ("banded romanian deadlift", "band"), ("ez-bar romanian deadlift", "ez"),
    ("smith machine romanian deadlift", "smith"),
]:
    add(name, rdl, tool=tool, az=115, el=14, frames=75)
for name, tool in [
    ("double dumbbell kickstand deadlift", "pair"), ("dumbbell kickstand deadlift", "pair"),
    ("kettlebell kickstand deadlift", "bell"),
]:
    add(name, rdl, mode="kick", tool=tool, side=1, az=49 if tool == "bell" else 121, el=17, frames=74 if name.startswith("double") else 77)
for name, tool in [
    ("single leg rdl hold", "empty"), ("single leg romanian deadlift", "pair"),
    ("kettlebell single leg deadlift", "bell"), ("one-arm single-leg dumbbell romanian deadlift", "one"),
    ("one-arm single-leg kettlebell romanian deadlift", "bell"),
]:
    add(name, rdl, mode="single", tool=tool, still=tool == "empty", loop=tool != "empty",
        side=1, az=52 if tool in ("one", "bell") else 112, el=14, frames=81 if name.startswith("one-arm") else 78,
        variant="two dumbbells" if tool == "pair" else None)
add("band pull-through", rdl, mode="through", tool="band", az=119, el=14)
add("cable pull-through", rdl, mode="through", tool="cable", az=116, el=17)
add("one arm kettlebell swing", swing, bell=True, az=109, el=12, frames=43)
add("one-arm dumbbell swing", swing, bell=False, az=116, el=13, frames=41)
add("dumbbell windmill", windmill, bell=False, side=1, az=24, el=14, frames=86)
add("kettlebell windmills", windmill, bell=True, side=1, az=31, el=13, frames=88)
