"""Elbow and wrist actions. Author shoulder, elbow and hand arcs independently."""
import math

from mathutils import Vector

from exercises import dumbbell_row
from grips import arm_arc
from pose import Pose, ease, lerp, rep
from presses_pose import seated, supine
from presses_props import UPRIGHT, bench_at
from pulls import grasp

from . import add
from .common import arm, cable_handle, hanging_bell, hinge, pulley, relaxed, rx, ry, rz, sit, stroke
from .scene import Frame, Pin, SIDES, X, Y, Z


def incline(rig):
    setting = (47, 0.595, -0.03)
    return Frame(seated(rig, setting), bench_at(setting))


def prone_bench(rig, angle=48, height=0.8):
    pose = hinge(rig, angle, hips=(0, 0.085, height), width=0.217, feet=0.36)
    frame = Frame(pose)
    # Pad extends from the pelvis to just below the armpits. The shoulder
    # and forearm can descend past the top edge without clipping the bench.
    turn = rx(angle - 90)
    center = Vector((0, 0.085, height)) + turn @ Vector((0, -0.145, -0.161))
    frame.box(center, (0.296, 0.73, 0.065), turn=turn)
    for end in (-1, 1):
        post = center + turn @ Vector((0, end * 0.271, -0.04))
        frame.post((0, post.y, 0.022), post.z - 0.019)
        frame.box((0, post.y, 0.022), (0.49, 0.076, 0.044), "steel")
    frame.box((0, center.y, 0.058), (0.06, 0.61, 0.052), "frame")
    return frame


def rest_free_hand(pose, wide=False):
    # Rest the knuckles above the opposite thigh.
    thigh = pose.head("thigh-1").lerp(pose.head("shin-1"), 0.69)
    target = thigh + Z * 0.134
    if wide:
        target.x -= 0.013
    grasp(pose, -1, target, rx(-29) @ rz(90), (-0.77, 1, -0.14))


def curl(rig, t, *, tool="dumbbell", style="standing", hammer=False, narrow=False,
         reverse=False, one=False, hold=False, extend=False):
    lift = stroke(t, hold)
    if style == "preacher":
        frame = sit(rig, lean=11, bench=False)
        frame.box((0, 0, 0.408), (0.41, 0.39, 0.064))
        frame.post((0, 0, 0.04), 0.34, width=0.085)
        frame.box((0, -0.089, 0.027), (0.089, 0.53, 0.054), "frame")
        frame.box((0, 0.12, 0.023), (0.57, 0.098, 0.046), "steel")
    elif style == "incline":
        frame = incline(rig)
    elif style == "spider":
        frame = prone_bench(rig)
    elif style == "concentration":
        frame = sit(rig, lean=41, wide=0.361, foot=0.35)
    elif style == "strict":
        frame = Frame(hinge(rig, 0, (0, 0, 0.90), feet=-0.168))
        # A pair of vertical wall slats leaves the working elbows visible.
        frame.box((0, 0.164, 0.946), (0.43, 0.044, 1.892), "guide")
    elif style == "cheat":
        drive = ease((t - 0.035) / 0.19) - ease((t - 0.235) / 0.24)
        bend = ease(t / 0.085) - ease((t - 0.095) / 0.14)
        frame = Frame(hinge(rig, 9 * bend - 9 * drive, (0, 0.066 * bend, 0.914 - 0.042 * bend)))
    else:
        frame = Frame(Pose(rig))
    p = frame.pose
    if one:
        if style == "concentration":
            rest_free_hand(p, True)
        elif style == "preacher":
            # Keep the resting forearm over the pad, away from the bell's path.
            arm(p, -1, rx(-49), rx(-125) @ ry(-23), 88)
        else:
            relaxed(p, -1)
    if style == "cross":
        lift = rep((t * 2) % 1, 0.02, 0.46, 0.53, 0.98)
    if style == "zottman":
        lift = rep(t, 0.035, 0.37, 0.56, 0.90)
    if extend:
        lift = 1 - lift
    for s in (1,) if one else SIDES:
        u = lift
        if style == "cross" and (s == 1) != (t < 0.5):
            u = 0
        twist = 90 if hammer else 180 if reverse else 0
        if tool == "ez":
            twist = 155 if reverse else 24
        spread = 0 if tool in ("ez", "bar", "cable", "machine") else 6
        upper, fore = -9, -16 - 117 * u
        if style == "drag":
            upper = -11 + 38 * u
            # Hold the bar near the shirt as the elbows travel behind the ribs.
            fore = -15 - 104 * u
        elif style == "preacher":
            upper, fore, spread = -49, -54 - 104 * u, 0
        elif style == "incline":
            upper, fore = 0, -6 - 116 * u
        elif style == "spider":
            upper, fore = -2, -9 - 119 * u
        elif style == "concentration":
            upper, fore, spread = -6, -10 - 125 * u, -11
        elif style == "zottman":
            twist = 180 * (ease((t - 0.367) / 0.184) - ease((t - 0.895) / 0.102))
        elif style == "cheat":
            upper += 8 * bend - 4 * drive
        elif style == "strict":
            upper, fore = -2, -8 - 117 * u
        elif style == "cross":
            upper, fore, spread = -4 - 9 * u, -10 - 120 * u, 5
        if hold:
            fore = -17 - 78 * u
        if style == "horns":
            upper, fore, spread = -21, -34 - 101 * u, -12
            twist = 90
        top = rx(upper) @ ry(-s * spread)
        lower = rx(fore) @ ry(-s * spread)
        if narrow:
            lower = rx(fore) @ ry(s * 12)
        if style == "cross":
            lower = ry(s * 4) @ rz(-s * 21 * u) @ rx(fore) @ ry(s * 34 * u)
        hand = rx(fore) @ rz(-s * twist)
        if style == "cross":
            hand = lower @ rz(-s * twist)
        arm_arc(p, s, top, lower, hand, twist)
        if tool == "dumbbell":
            frame.weight(s)
        if tool == "bell":
            hanging_bell(frame, frame.grip(s), Y if hammer else X, 0.078 if one else 0.088)
    midpoint = (frame.grip(1) + frame.grip(-1)) / 2
    if style == "horns":
        # The hands grasp the two uprights of the same bell.
        frame.ball(midpoint - Z * 0.113, 0.11, "rubber")
        for s in SIDES:
            frame.tube(frame.grip(s) + Z * 0.058, frame.grip(s) - Z * 0.118, 0.016, "steel")
        frame.tube(frame.grip(-1) + Z * 0.058, frame.grip(1) + Z * 0.058, 0.016, "steel")
    elif tool == "bar":
        frame.bar()
    elif tool == "ez":
        frame.ez_bar(midpoint, fore + (0 if reverse else 180), frame.grip(1).x)
    elif tool in ("cable", "rope"):
        outlet = pulley(frame, (0, -1.02, 0.13), top=1.64)
        if tool == "cable":
            cable_handle(frame, outlet, midpoint)
        else:
            join = midpoint.lerp(outlet, 0.195 / (outlet - midpoint).length)
            frame.tube(outlet, join, 0.006)
            for s in SIDES:
                frame.tube(join, frame.handle(s), 0.015, "rope")
                frame.ball(frame.grip(s), 0.033, "rubber")
    if style == "preacher":
        elbow = p.head("forearm1")
        base = p.head("arm1").lerp(elbow, 0.635) + rx(41) @ (-Z * 0.098)
        base.x = 0
        frame.box(base, (0.66, 0.36, 0.074), turn=rx(41))
        frame.post((0, base.y, 0.04), base.z - 0.07)
        frame.box((0, base.y, 0.024), (0.58, 0.12, 0.048), "frame")
        if tool == "machine":
            for s in SIDES:
                fulcrum = Vector((s * 0.395, elbow.y, elbow.z))
                end = Vector((s * 0.395, midpoint.y, midpoint.z))
                frame.post((fulcrum.x, fulcrum.y, 0), fulcrum.z)
                frame.disc(fulcrum, 0.067, 0.085, "frame")
                frame.tube(fulcrum, end, 0.023, "steel")
                frame.tube(end, midpoint + X * (s * 0.147), 0.016, "rubber")
                frame.box((s * 0.395, base.y, 0.021), (0.085, 0.55, 0.042), "steel")
    return frame


def wrist(rig, t, *, tool, reverse=False):
    frame = sit(rig, lean=44, wide=0.231)
    pose = frame.pose
    lift = rep(t, 0.055, 0.45, 0.54, 0.945)
    if tool == "bell":
        rest_free_hand(pose)
    tilt = lerp(37, -43, lift)
    for s in (1,) if tool == "bell" else SIDES:
        twist = 180 if reverse else 24 if tool == "ez" else 0
        arm_arc(pose, s, rx(17), rx(-90), rx(tilt - 90) @ rz(-s * twist), twist)
        if tool == "dumbbell":
            frame.weight(s)
        elif tool == "bell":
            hanging_bell(frame, frame.grip(s), radius=0.072)
    middle = (frame.grip(1) + frame.grip(-1)) / 2
    if tool == "bar":
        frame.bar()
    if tool == "ez":
        frame.ez_bar(middle, tilt + 90, frame.grip(1).x)
    if tool == "cable":
        cable_handle(frame, pulley(frame, (0, -1.26, 0.13), 1.35), middle)
    return frame


def roller(rig, t):
    p = Pose(rig)
    frame = Frame(p)
    grip = Vector((0, -0.637, 1.343))
    for s in SIDES:
        roll = s * math.sin(6 * math.pi * t) * 22
        grasp(p, s, grip + s * X * 0.224, rx(-81 + roll) @ rz(180), (s * 0.2, 0.15, -1), pronated=True)
    frame.tube(grip - X * 0.325, grip + X * 0.325, 0.025, "rubber")
    frame.disc(grip, 0.048, 0.185, "steel")
    weight = grip - Z * (1.049 - 0.54 * stroke(t))
    frame.tube(grip, weight, 0.009, "rope")
    frame.disc(weight, 0.11, 0.057, "rubber", Z)
    frame.disc(weight, 0.025, 0.099, "chrome", Z)
    return frame


def kickback(rig, t, *, tool="dumbbell", braced=False):
    lift = stroke(t)
    if braced:
        pose = Pose(rig)
        pose.turn(rx(62))
        pose.hips(dumbbell_row.HIPS)
        dumbbell_row.support(pose)
        frame = Frame(pose)
        frame.bench(dumbbell_row.BENCH)
    else:
        pose = hinge(rig, 60)
        frame = Frame(pose)
        rest_free_hand(pose)
    # The elbow stays behind the shoulder, parallel to the torso.
    arm(pose, 1, rx(73) @ ry(-8), rx(lerp(-14, 70, lift)) @ ry(-4))
    if tool == "dumbbell":
        frame.weight(1)
    elif tool == "bell":
        hanging_bell(frame, frame.grip(1), Y, 0.076)
    else:
        outlet = pulley(frame, (0.33, -1.074, 0.883))
        frame.tube(outlet, frame.handle(1), 0.006, "chrome")
        frame.ball(frame.grip(1), 0.031, "rubber")
    return frame


for name, style in (("strict curl", "strict"), ("spider curl", "spider"),
                    ("incline dumbbell curl", "incline"), ("dumbbell preacher curl", "preacher"),
                    ("zottman curl", "zottman")):
    add(name, curl, style=style, az=38 if style == "zottman" else 49, el=16, frames=84 if style == "zottman" else 72)
add("incline hammer curl", curl, style="incline", hammer=True, az=58, el=14)
add("cross body hammer curl", curl, style="cross", hammer=True, frames=100, az=24, el=12)
add("concentration curl", curl, style="concentration", one=True, side=1, az=29, el=16)
add("one arm dumbbell preacher curl", curl, style="preacher", one=True, side=1, az=49, el=15)
add("preacher hammer curl", curl, style="preacher", hammer=True, az=53, el=14)
add("preacher curl", curl, style="preacher", tool="bar", az=42, el=18, variant="straight bar")
add("barbell preacher curl", curl, style="preacher", tool="bar", az=50, el=20, frames=78)
add("cheat curl", curl, style="cheat", tool="bar", az=55, el=12)
add("drag curl", curl, style="drag", tool="bar", az=62, el=15)
add("ez-bar curl", curl, tool="ez", az=38, el=16)
add("ez-bar reverse curl", curl, tool="ez", reverse=True, az=43, el=14)
add("close-grip ez-bar curl", curl, tool="ez", narrow=True, az=34, el=15)
add("ez bar spider curl", curl, style="spider", tool="ez", az=46, el=17)
add("cable curl", curl, tool="cable", az=57, el=15, variant="straight bar")
add("cable hammer curl", curl, tool="rope", hammer=True, az=52, el=15)
add("double kettlebell bicep curl", curl, tool="bell", az=47, el=15)
add("one arm kettlebell bicep curl", curl, tool="bell", one=True, side=1, az=55, el=16)
add("kettlebell curl", curl, tool="horns", style="horns", az=43, el=15, variant="both hands on the horns")
add("kettlebell hammer curl", curl, tool="bell", hammer=True, az=46, el=15)
add("kettlebell concentration curl", curl, tool="bell", one=True, style="concentration", side=1, az=22, el=17)
add("kettlebell curl iso hold", curl, tool="bell", hold=True, loop=False, az=54, el=15)
add("machine bicep curl", curl, tool="machine", style="preacher", az=45, el=18)
add("machine preacher curl", curl, tool="machine", style="preacher", az=51, el=21, frames=78)
add("machine triceps extension", curl, tool="machine", style="preacher", extend=True, az=69, el=19)
for name, tool in (("barbell wrist curl", "bar"), ("bilateral dumbbell wrist curl", "dumbbell"),
                   ("dumbbell wrist curl", "dumbbell"), ("dumbbell reverse wrist curl", "dumbbell"),
                   ("ez-bar wrist curl", "ez"), ("kettlebell wrist curl", "bell"),
                   ("kettlebell reverse wrist curl", "bell"), ("cable wrist curl", "cable")):
    add(name, wrist, tool=tool, reverse="reverse" in name, side=1 if tool == "bell" else None,
        az=66 if "bilateral" not in name else 52, el=20, frames=62)
add("wrist roller", roller, az=53, el=17, frames=90)
add("dumbbell tricep kickback", kickback, braced=True, side=1, az=111, el=18)
add("tricep kick-back", kickback, side=1, az=111, el=13)
add("one-arm kettlebell tricep kickback", kickback, tool="bell", braced=True, side=1, az=112, el=19)
add("cable tricep kickback", kickback, tool="cable", side=1, az=112, el=16)


def extension(rig, t, *, tool="dumbbell", seat=False, lying=False, single=False):
    depth = rep(t, 0.044, 0.476, 0.54, 0.94)
    if lying:
        f = Frame(supine(rig))
        f.bench()
    elif seat:
        f = Frame(seated(rig, UPRIGHT), bench_at(UPRIGHT))
    else:
        f = Frame(Pose(rig))
    p = f.pose
    if not lying:
        p.elevate(14)
    if single:
        relaxed(p, -1)
    # The elbow axis stays fixed while the two forearms carry the shaft
    # through one arc. Lower beyond the crown for overhead extensions.
    high = (-185 if tool == "bell" else -193) if lying else -174
    sweep = high - 7 - (98 if lying else 106) * depth
    if lying and tool == "bell":
        sweep = high - 3 - 89 * depth
    together = tool in ("dumbbell", "bell") and not single
    spread = 0 if not together else -4
    for s in (1,) if single else SIDES:
        # Turn the upper arm out at the shoulder. The triceps then lie on
        # the visible outer upper arm instead of turning towards the face.
        upper = rx(high) @ ry(-s * spread) @ rz(0 if lying else -s * 74)
        direction = rx(sweep)
        tilt = 90 if together or single else 157 if tool == "ez" else 180
        lower = direction @ ry(s * (25 if together else 0))
        hand = direction @ rz(-s * tilt)
        if together:
            hand = lower @ rz(-s * tilt)
        arm_arc(p, s, upper, lower, hand, tilt)
    center = (f.grip(1) + f.grip(-1)) / 2
    if tool == "ez":
        f.ez_bar(center, sweep, f.grip(1).x)
    elif tool == "bar":
        f.bar()
    elif single:
        f.weight(1)
    elif tool == "bell":
        length = rx(sweep) @ (Y if lying else Z)
        f.ball(center + length * 0.135, 0.107, "rubber")
        for s in SIDES:
            f.tube(f.grip(s) - length * 0.049, f.grip(s) + length * 0.139, 0.016, "steel")
        f.tube(f.grip(-1) - length * 0.049, f.grip(1) - length * 0.049, 0.016, "steel")
    else:
        f.item("dumbbell", center + rx(sweep) @ (Z * 0.043), rx(sweep) @ ry(-90), "hand1")
    return f


add("dumbbell tricep extension", extension, az=121, el=13, variant="standing")
add("seated dumbbell tricep extension", extension, seat=True, az=122, el=12)
add("single-arm dumbbell overhead tricep extension", extension, single=True, side=1, az=127, el=14)
add("kettlebell overhead tricep extension", extension, tool="bell", az=126, el=13)
add("barbell overhead extension", extension, tool="bar", az=133, el=13, variant="standing")
add("ez-bar overhead tricep extension", extension, tool="ez", az=131, el=13)
add("kettlebell skull crusher", extension, tool="bell", lying=True, az=63, el=23)
add("ez-bar lying triceps extension", extension, tool="ez", lying=True, az=56, el=25)
