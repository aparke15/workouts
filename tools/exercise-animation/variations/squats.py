"""Squat depth, load position, footwear and supports for the lower-body guides."""
import math

from mathutils import Vector
from exercises import back_squat, front_squat
from pose import Pose, ease, lerp, rep
from squats_pose import Foot, curve, hang, trunk_lean, trunk_point

from . import add
from .common import Frame, Pin, SIDES, X, Y, Z, arm, rx, ry, rz, straight_wrist, stroke
from .presses import smith
from .shoulders import rack


def reach(p, s, angle=90, wide=0.08):
    direction = (rx(-angle) @ -Z - s * X * wide).normalized()
    p.hold(s, None, direction, -s * X, (s * 0.6, 0.1, -1),
           wrist=p.head(f"arm{s}") + direction * 0.589)


def clasp(p, level=1.361, gap=0.042, forward=0.288, elbows=0.37):
    trunk = p.delta["spine"]
    for s in SIDES:
        grip = trunk_point(p, (s * gap, -forward, level))
        p.hold(s, grip, trunk @ Vector((-s * 0.52, -0.4, 1)), trunk @ (-s * X),
               trunk @ Vector((s * elbows, -0.07, -1)))


def bell_cup(f, dumbbell=False):
    p = f.pose
    trunk = p.delta["spine"]
    center = trunk_point(p, (0, -0.214, 1.26 if dumbbell else 1.426))
    offset = 0.042 if dumbbell else -0.031
    for s in SIDES:
        p.hold(s, center + trunk @ (s * X * (0.062 if dumbbell else 0.076) + Z * offset),
               trunk @ Z, trunk @ (-s * X), trunk @ Vector((s * 0.15, -0.34, -1)))
    f.item("dumbbell" if dumbbell else "kettlebell", center, trunk @ ry(-90 if dumbbell else 0), "spine")


def shoulder_bar(f, depth=0, front=False):
    p = f.pose
    if front:
        front_squat.arms(p, depth)
    else:
        back_squat.arms(p)
    center = trunk_point(p, front_squat.BAR if front else back_squat.BAR)
    f.item("barbell", center, p.delta["spine"], "spine")
    return center


def straps(f, high=2.09, y=-1.07, length=1.15, reach_length=0.59):
    """Intersect arm and suspension arcs, keeping both straps taut."""
    p = f.pose
    for s in SIDES:
        anchor = Vector((s * 0.095, y, high))
        start = p.head(f"arm{s}")
        axis = anchor - start
        distance = axis.length
        along = (distance ** 2 + reach_length ** 2 - length ** 2) / (2 * distance)
        side = axis.normalized().cross(X).normalized()
        grip = start + axis.normalized() * along - side * math.sqrt(max(0, reach_length ** 2 - along ** 2))
        p.hold(s, grip, (0, -1, 0.37), (-s, 0, 0), (s * 0.47, 0.81, -1))
        strap = anchor.lerp(grip, 0.88)
        f.tube(anchor, strap, 0.015, "frame")
        f.tube(anchor.lerp(grip, 0.76), strap, 0.018, "band")
        for end in SIDES:
            f.tube(strap, grip + Z * (end * 0.076), 0.009, "frame")
        f.tube(grip - Z * 0.078, grip + Z * 0.078, 0.017, "rubber")
    f.tube((-0.26, y, high), (0.26, y, high), 0.023, "chrome")


def hold_load(f, style, depth=0, rail=None):
    p = f.pose
    trunk = p.delta["spine"]
    if style in ("back", "front"):
        bar = shoulder_bar(f, depth, style == "front")
        if rail is not None:
            smith(f, rail, height=1.805, load=bar.z)
    elif style == "overhead":
        p.elevate(11)
        for s in SIDES:
            offset = Vector((s * 0.55, -0.055, 0)) - p.head(f"arm{s}")
            offset.z = 0
            offset.z = math.sqrt(0.599 ** 2 - offset.length ** 2)
            p.hold(s, None, Z, -Y, (s * 0.74, -1, -0.3),
                   wrist=p.head(f"arm{s}") + offset, pronated=True)
        f.bar()
    elif style == "zercher":
        clasp(p, 1.464, forward=0.316, elbows=0.015)
        crook = p.head("forearm1")
        center = Vector((0, crook.y, crook.z)) + trunk @ Vector((0, -0.052, 0.067))
        f.item("barbell", center, trunk, "spine")
    elif style in ("kb", "db"):
        bell_cup(f, style == "db")
    elif style == "trx":
        straps(f, reach_length=0.503 + 0.148 * depth)
    elif style == "rack":
        rack(p, 1, 0, bell=True)
        f.weight(1, "kettlebell", rx(139))
        reach(p, -1, 60 + depth * 20, -0.49)
    elif style == "clasp":
        clasp(p)
    elif style == "center":
        center = p.head("arm1")
        center.x = 0
        center.y -= 0.18
        center.z -= 0.611
        for s in SIDES:
            p.hold(s, center + X * (s * 0.06), (-s * 0.4, 0.02, -1), -Z - X * s, (s, 0.82, -0.27))
        f.item("dumbbell", center - Z * 0.072, ry(-90), "hand1")
    else:
        for s in SIDES:
            if style == "clean":
                wrist = p.head(f"arm{s}") + trunk @ Vector((s * 0.01, -0.197, 0.075))
                p.hold(s, None, trunk @ Vector((0, 0.5, 0.87)), trunk @ (-s * X),
                       trunk @ Vector((s * 0.15, -1, -0.5)), wrist=wrist)
                f.weight(s)
            elif style in ("pair", "bells", "empty"):
                world = hang(p, s, 0.112)
                if style != "empty":
                    f.item("dumbbell" if style == "pair" else "kettlebell", world.translation,
                           world.to_3x3(), f"hand{s}")
            elif style == "band":
                shoulder = trunk_point(p, (s * 0.196, 0.025, 1.555))
                grip = trunk_point(p, (s * 0.239, -0.173, 1.41))
                straight_wrist(p, s, grip, trunk @ Vector((s * 0.58, 0, -1)), trunk @ (-s * X))
                base = (s * 0.217, -0.064, 0.009)
                f.tube(base, f.handle(s), 0.012, "band")
                f.tube(f.handle(s), Pin(shoulder, "spine"), 0.012, "band")
                f.tube(Pin(shoulder, "spine"), base, 0.012, "band")
            elif style == "chair":
                turn = trunk @ rx(-171 * depth) @ ry(-s * 5)
                arm(p, s, turn, turn)
            else:
                reach(p, s, 66 + 24 * depth)


def dome(f, y=0.0):
    f.disc((0, y, 0.018), 0.337, 0.036, axis=Z)
    f.ball((0, y, 0.035), (0.325, 0.325, 0.185), shape="dome")


def platform(f, y, top, width=0.58, length=0.47, x=0):
    f.box((x, y, top * 0.5 - 0.012), (width - 0.025, length - 0.025, top - 0.024), "frame")
    f.box((x, y, top - 0.012), (width, length, 0.024), "rubber")


def squat_pose(rig, t, *, style="reach", base="", stop="rep", width=0.209,
               yaw=13, bottom=0.471, bend=34, travel=0.212):
    d = stroke(t, stop == "hold")
    if stop == "pause":
        d = rep(t, 0.026, 0.335, 0.685, 0.971)
    if stop == "pulse":
        d = curve([(0, 0), (0.26, 1), (0.375, 0.81), (0.49, 1), (0.605, 0.81),
                   (0.72, 1), (1, 0)], t)
    if stop == "brace":
        d = 0.066 * (1 - ease(t / 0.37)) + 0.006 * math.sin(4 * math.pi * t)
    p = Pose(rig)
    f = Frame(p)
    lean = lerp(2, bend, d)
    if base in ("wall", "ball"):
        lean = 0
    trunk_lean(p, lean)
    height = lerp(min(0.906, 0.09 + math.sqrt(0.826 ** 2 - (width - 0.085) ** 2)), bottom, d)
    back = -0.022 + travel * d
    rail = None
    pitch = floor = 0
    if base == "guided":
        rail = 0.169 if style == "back" else 0.009
        p.hips((0, 0, 0))
        back = rail - trunk_point(p, front_squat.BAR if style == "front" else back_squat.BAR).y
        height -= (0.056 if style == "back" else 0.015) * (1 - d)
    if base == "box":
        platform(f, travel + 0.072, bottom - 0.118)
    if base == "dome":
        dome(f, -0.045)
        floor = 0.193
    if base == "heel":
        pitch = 11
    if base in ("wall", "ball"):
        back = 0.41
        height = lerp(0.797, bottom, d)
        wall_y = back + (0.725 if base == "ball" else 0.139)
        if base == "ball":
            f.ball((0, wall_y - 0.317, 1.092 - 0.5 * (0.797 - height)), 0.3)
        f.box((0, wall_y, 0.87), (0.9, 0.038, 1.74), "guide")
    if base == "blocks":
        floor = 0.147
    if base == "heel":
        height += 0.028
    p.hips((0, back, height + floor))
    for s in SIDES:
        foot = Foot(rig, s, width, yaw)
        ankle, turn = foot.place(0, floor, pitch)
        p.leg(s, ankle, foot.direction, turn)
        if base == "heel":
            f.box((s * width, -0.019, 0.019), (0.133, 0.166, 0.038), "rubber", rz(s * yaw))
        elif base == "blocks":
            platform(f, -0.065, floor, 0.306, 0.395, s * width)
    hold_load(f, style, d, rail)
    return f


for key, style, base, action, width, yaw, depth, lean, travel, az in [
    ("pause squat", "back", "", "pause", .218, 13, .446, 40, .31, 53),
    ("barbell isometric squat hold", "back", "", "hold", .21, 13, .479, 39, .308, 49),
    ("sumo squat", "back", "", "rep", .365, 32, .478, 30, .24, 33),
    ("heel-elevated squat", "back", "heel", "rep", .18, 7, .431, 27, .18, 54),
    ("barbell box squat", "back", "box", "pause", .247, 17, .505, 45, .341, 67),
    ("box squat", "reach", "box", "pause", .232, 15, .526, 38, .332, 57),
    ("squat pulse", "clasp", "", "pulse", .21, 14, .438, 32, .245, 48),
    ("deep squat hold", "clasp", "", "hold", .243, 21, .332, 26, .188, 38),
    ("squat hold", "reach", "", "hold", .199, 11, .484, 34, .265, 52),
    ("balance dome squat", "reach", "dome", "rep", .139, 4, .534, 31, .234, 42),
    ("balance dome squat hold", "reach", "dome", "hold", .139, 4, .542, 32, .235, 44),
    ("banded squat", "band", "", "rep", .217, 15, .471, 31, .238, 40),
    ("wall sit", "clasp", "wall", "hold", .17, 2, .487, 0, 0, 61),
    ("stability ball wall squat", "reach", "ball", "rep", .193, 6, .493, 0, 0, 63),
    ("smith machine squat", "back", "guided", "rep", .225, 14, .458, 23, 0, 48),
    ("smith machine front squat", "front", "guided", "rep", .203, 12, .465, 15, 0, 48),
    ("dumbbell front squat", "clean", "", "rep", .203, 13, .447, 23, .184, 42),
    ("dumbbell sumo squat", "center", "", "rep", .384, 34, .468, 24, .219, 35),
    ("dumbbell somersault squat", "center", "heel", "rep", .145, 6, .414, 23, .128, 63),
    ("deficit squat", "center", "blocks", "rep", .332, 21, .372, 27, .193, 38),
    ("kettlebell squat", "kb", "", "rep", .213, 14, .443, 24, .2, 44),
    ("one arm kettlebell front squat", "rack", "", "rep", .21, 14, .462, 24, .187, 46),
    ("zercher squat", "zercher", "", "rep", .228, 14, .464, 24, .242, 52),
    ("barbell zercher squat hold", "zercher", "", "hold", .237, 15, .481, 23, .227, 52),
    ("barbell zercher hold", "zercher", "", "brace", .198, 8, .486, 25, .22, 56),
    ("overhead squat", "overhead", "", "rep", .217, 15, .451, 32, .273, 46),
    ("trx squat", "trx", "", "rep", .207, 12, .448, 25, .318, 61),
    ("chair pose", "chair", "", "hold", .126, -5, .621, 33, .235, 54),
]:
    add(key, squat_pose, style=style, base=base, stop=action, width=width, yaw=yaw,
        bottom=depth, bend=lean, travel=travel, az=az, el=14,
        variant="dumbbell between the legs" if key == "deficit squat" else None,
        loop=action not in ("hold", "brace"), frames=92 if action in ("pulse", "pause") else 72)
