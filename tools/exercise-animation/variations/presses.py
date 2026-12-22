"""Free presses, flyes and pullovers. All angles use the actual pad plane."""
import math

from mathutils import Vector

from exercises import chest_fly
from grips import arm_arc
from pose import Pose, ease, lerp, rep, solve
from presses_pose import mirrored, overhead, press, seated, supine
from presses_props import INCLINE, bench_at
from pulls import grasp

from . import add
from .common import hinge, pulley, rx, ry, rz, sit, stroke
from .scene import Frame, SIDES, X, Y, Z


def decline(rig):
    # From feet to head the pad falls 16 degrees. Both ankles hook into
    # the cross roller, with a second cushion under the backs of the knees.
    p = Pose(rig)
    tilt = rx(-16)
    p.turn(rx(-106))
    hips = Vector((0, -0.347, 0.765))
    p.hips(hips)
    f = Frame(p)
    pad = hips + tilt @ Vector((0, 0.31, -0.172))
    f.box(pad, (0.31, 1.37, 0.07), turn=tilt)
    for end in SIDES:
        post = pad + tilt @ Vector((0, 0.53 * end, -0.044))
        f.post((0, post.y, 0.031), post.z - 0.018, 0.069)
        f.box((0, post.y, 0.021), (0.526, 0.08, 0.042), "steel")
    for s in SIDES:
        p.leg(s, (0.113 * s, -0.828, 0.554), (0.09 * s, -0.52, 1), rx(-4))
    knee = p.head("shin1")
    knee.x = 0
    ankle = Vector((0, -0.946, 0.585))
    support = knee + Vector((0, 0.039, -0.126))
    for at in (ankle, support):
        f.disc(at, 0.064, 0.426)
        f.disc(at, 0.026, 0.448, "steel")
    f.tube(support, ankle, 0.026)
    f.tube(support, pad - tilt @ (Y * 0.63), 0.027)
    return f


def on_floor(rig, bridge=0):
    p = Pose(rig)
    p.turn(rx(-90 - 25 * bridge))
    p.place("spine", (0, 0, 1.49), (0, 0.073, 0.138 + 0.008 * bridge))
    p.delta["head"] = rx(-98 + 6 * bridge)
    for s in SIDES:
        p.leg(s, (s * 0.15, -0.871, 0.09), (s * 0.1, -0.45, 1))
    return Frame(p)


def bench(rig, setting="flat", bridge=0):
    if setting == "incline":
        return Frame(seated(rig, INCLINE), bench_at(INCLINE))
    if setting == "decline":
        return decline(rig)
    if setting == "floor":
        return on_floor(rig, bridge)
    f = Frame(supine(rig))
    f.bench()
    return f


def smith(f, y, height=1.72, load=None):
    for s in SIDES:
        x = s * 0.581
        f.rail(s * 0.924, y + 0.085, height, 0.945)
        f.tube((x, y, 0.044), (x, y, height), 0.018, "chrome")
        for z in (0.035, height):
            f.tube((x, y, z), (s * 0.924, y + 0.085, z), 0.036, "frame")
        if load is not None:
            f.disc((x, y, load), 0.039, 0.121, "frame", Z)


def bar_press(rig, t, *, setting="flat", tool="bar", grip=0.385, pause=False, spoto=False):
    f = bench(rig, setting)
    p = f.pose
    depth = rep(t, 0.04, 0.412, 0.647, 0.946) if pause else rep(t, 0.04, 0.464, 0.524, 0.926)
    shoulder = p.head("arm1")
    spot = 1.349 if setting == "incline" else 1.258 if setting == "decline" else 1.283
    chest = p.point("spine", (0, -0.14, spot))
    if setting == "floor":
        chest.z = 0.44
        chest.y -= 0.028
    if spoto:
        chest.z += 0.035
    top_y = chest.y if tool == "smith" else shoulder.y - 0.026
    height = overhead(p, grip, top_y)
    middle = Vector((0, lerp(top_y, chest.y, depth ** 1.18), lerp(height, chest.z, depth)))
    for s in SIDES:
        palm = rz(s * 23) @ -Y if tool == "ez" else -Y
        pole = (s * (0.39 if grip < 0.27 else 0.79), -0.72, -1)
        p.hold(s, middle + X * (s * grip), Z, palm, pole, pronated=True)
    if tool == "ez":
        f.ez_bar(middle, width=grip)
    else:
        f.bar(middle)
    if tool == "smith":
        smith(f, chest.y, max(1.55, height + 0.195), middle.z)
    return f


def floor_arm(pose, s):
    # Place the opposite arm diagonally flat on the ground for stability.
    sh = pose.head(f"arm{s}")
    arm = Vector((s * 0.173, 0, 0.071 - sh.z))
    arm.y = -math.sqrt(pose.length("arm1", "forearm1") ** 2 - arm.length_squared)
    elbow = sh + arm
    fore = Vector((s * 0.077, 0, -0.018))
    fore.y = -math.sqrt(pose.length("forearm1", "hand1") ** 2 - fore.length_squared)
    pose.hold(s, None, fore, -Z, arm, wrist=elbow + fore)


def free_press(rig, t, *, setting="flat", close=False, bell=False, single=False, bridge=False):
    if bridge:
        lift = ease((t - 0.04) / 0.176) - ease((t - 0.817) / 0.152)
        depth = 1 - rep(t, 0.237, 0.484, 0.55, 0.804)
    else:
        lift, depth = 0, rep(t, 0.03, 0.46, 0.515, 0.934)
    f = bench(rig, setting, lift)
    p = f.pose
    shoulder = p.head("arm1")
    if close and not bell:
        # A neutral grip holds the two inner heads side by side.
        top_y = shoulder.y - 0.093
        lower = p.point("spine", (0, -0.208, 1.273))
        center = Vector((0, lerp(top_y, lower.y, depth), lerp(overhead(p, 0.077, top_y), lower.z, depth)))
        for s in SIDES:
            p.hold(s, center + s * X * 0.077, Z, -s * X, (s * 0.84, -0.84, -1))
            f.item("dumbbell", f.grip(s), rz(90), f"hand{s}")
        return f
    tuck = math.radians(22 if close else 47 if bell else 54)
    dip = math.radians(28)
    if setting == "floor":
        dip = math.asin((shoulder.z - 0.071) / p.length("arm1", "forearm1"))
    down = Vector((math.sin(tuck) * math.cos(dip), math.sin(dip), -math.cos(tuck) * math.cos(dip)))
    down = (rx(-90) if setting == "floor" else p.delta["spine"]) @ down
    top = Vector((0.128 if close else 0.211, shoulder.y - 0.016, 0))
    top.z = overhead(p, top.x, top.y)
    grip, pole = press(p, down, top, depth)
    for s in (1,) if single else SIDES:
        palm = -X * s if bell else -Y
        p.hold(s, mirrored(s, grip), Z, palm, mirrored(s, pole))
        if bell:
            f.weight(s, "kettlebell", rx(139))
        else:
            f.item("dumbbell", f.grip(s), joint=f"hand{s}")
    if single:
        if setting == "floor":
            floor_arm(p, -1)
        else:
            grasp(p, -1, (-0.112, -0.183, 0.744), rx(-81) @ ry(41), (-1, 0, -0.55))
    return f


def fly(rig, t, *, setting="flat"):
    f = bench(rig, setting)
    p = f.pose
    depth = rep(t, 0.043, 0.477, 0.545, 0.913)
    # The arms keep a constant soft bend as the shoulder opens. Incline
    # and decline rotate the plane of the sweep, not the floor or bench.
    angle = 30 if setting == "incline" else -16 if setting == "decline" else 0
    bank = rx(angle * depth)
    sh = p.head("arm1")

    def gap(arc):
        _, wrist, along = chest_fly.arm(p, arc)
        hand = p.hand_rotation(1, along, chest_fly.grip_axes(along, 0)[1])
        return (wrist + hand @ (p.grip(1) - p.rest("hand1"))).x - 0.096

    closed = solve(gap, -30, 60, 16)
    elbow, wrist, along = chest_fly.arm(p, lerp(closed, 96, depth))
    _, palm = chest_fly.grip_axes(along, depth)
    for s in SIDES:
        p.hold(s, None, mirrored(s, bank @ along), mirrored(s, bank @ palm),
               mirrored(s, bank @ (elbow - sh)), wrist=mirrored(s, sh + bank @ (wrist - sh)))
        f.weight(s)
    return f


def pullover(rig, t, *, tool, folded=False, floor=False):
    f = bench(rig, "floor" if floor else "flat")
    p = f.pose
    depth = rep(t, 0.045, 0.47, 0.53, 0.916)
    bend = 82 if folded else 17
    angle = lerp(-49 if folded else -21, 78 if folded else 64 if floor else 85, depth)
    shared = tool in ("bell", "dumbbell", "plate")
    narrow = {"bell": 0.08, "dumbbell": 0.051, "plate": 0.148}.get(tool, 0.236)
    # Hold the elbow angle constant throughout the sweep, with symmetric
    # convergence for the three two-handed implements.
    upper_slope = math.degrees(math.asin((0.236 - narrow) / 0.687))
    for s in SIDES:
        turn = ry(s * upper_slope)
        shoulder = rx(-180 - angle) @ turn @ rz(-s * 56)
        fore = rx(-180 - angle - bend) @ turn
        twist = 90 if shared else 157 if tool == "ez" else 180
        arm_arc(p, s, shoulder, fore, fore @ rz(-s * twist), twist)
    c = (f.grip(-1) + f.grip(1)) / 2
    axis = rx(-angle - bend) @ Z
    if tool == "bar":
        f.bar()
    elif tool == "ez":
        f.ez_bar(c, -angle - bend, f.grip(1).x)
    elif tool == "plate":
        f.disc(c, 0.152, 0.039, axis=axis)
        f.disc(c, 0.036, 0.05, "chrome", axis)
    elif tool == "bell":
        for s in SIDES:
            f.tube(f.grip(s) - axis * 0.058, f.grip(s) + axis * 0.126, 0.015, "steel")
        f.tube(f.grip(-1) - axis * 0.058, f.grip(1) - axis * 0.058, 0.015, "steel")
        f.ball(c + axis * 0.13, 0.099, "rubber")
    else:
        f.item("dumbbell", c - axis * 0.033, rx(-angle - bend) @ ry(90), "hand1")
    return f


for name, setting, equipment, width in (
    ("close-grip bench press", "flat", "bar", 0.228),
    ("wide-grip bench press", "flat", "bar", 0.505),
    ("close-grip incline bench press", "incline", "bar", 0.224),
    ("close-grip ez-bar bench press", "flat", "ez", 0.189),
    ("ez-bar bench press", "flat", "ez", 0.244),
    ("decline barbell bench press", "decline", "bar", 0.387),
    ("decline ez-bar bench press", "decline", "ez", 0.302),
    ("incline barbell bench press", "incline", "bar", 0.388),
    ("incline ez-bar bench press", "incline", "ez", 0.298),
    ("floor ez-bar press", "floor", "ez", 0.301),
    ("floor press", "floor", "bar", 0.396),
    ("paused bench press", "flat", "bar", 0.401),
    ("paused incline bench press", "incline", "bar", 0.396),
    ("spoto press", "flat", "bar", 0.397),
    ("smith machine bench press", "flat", "smith", 0.402),
    ("smith machine incline bench press", "incline", "smith", 0.397),
    ("smith machine decline bench press", "decline", "smith", 0.407),
):
    pause = name.startswith(("paused", "spoto"))
    add(name, bar_press, setting=setting, tool=equipment, grip=width, pause=pause,
        spoto=name == "spoto press", frames=92 if pause else 72, az=34 if equipment == "smith" else 43,
        el={"flat": 32, "incline": 23, "floor": 38, "decline": 39}[setting])

add("close-grip dumbbell bench press", free_press, close=True, az=50, el=32)
add("decline bench press", free_press, setting="decline", az=52, el=38, variant="dumbbells")
add("single arm dumbbell bench press", free_press, single=True, side=1, az=45, el=32)
add("dumbbell floor press", free_press, setting="floor", az=49, el=36)
add("kettlebell floor press", free_press, setting="floor", bell=True, az=48, el=31)
add("kettlebell close-grip floor press", free_press, setting="floor", bell=True, close=True, az=55, el=32)
add("one arm kettlebell floor press", free_press, setting="floor", bell=True, single=True, side=1, az=43, el=28)
add("one arm kettlebell floor glute bridge press", free_press, setting="floor", bell=True, single=True,
    side=1, bilateral=["glutes"], bridge=True, frames=94, az=64, el=26)
for name, setting, el in (("dumbbell fly", "flat", 32), ("decline dumbbell fly", "decline", 38),
                          ("incline dumbbell fly", "incline", 24)):
    add(name, fly, setting=setting, az=43, el=el)
for name, tool in (("barbell pullover", "bar"), ("bent arm barbell pullover", "bar"),
                   ("bent-arm ez-bar pullover", "ez"), ("dumbbell pullover", "dumbbell"),
                   ("ez bar pullover", "ez"), ("kettlebell pullover", "bell"),
                   ("floor kettlebell pullover", "bell"), ("plate pullover", "plate")):
    add(name, pullover, tool=tool, folded=name.startswith("bent"), floor=name.startswith("floor"),
        az=54 if tool == "bar" else 67, el=26, frames=80)


def squeeze(rig, t, *, tool):
    f = Frame(Pose(rig))
    p = f.pose
    u = stroke(t)
    width = {"horizontal": 0.171, "vertical": 0.09, "plates": 0.053, "horns": 0.09}[tool]
    center = Vector((0, lerp(-0.32, -0.635, u), lerp(1.32, 1.389, u)))
    for s in SIDES:
        p.hold(s, center + s * X * width, -Y, -s * X, (s * 0.765, 0.2, -1))
    if tool == "plates":
        for s in SIDES:
            f.disc(center + s * X * 0.017, 0.141, 0.032, "rubber" if s == 1 else "frame")
    elif tool == "horns":
        f.ball(center - Y * 0.127, 0.104, "rubber")
        for s in SIDES:
            f.tube(f.handle(s), center + X * (s * 0.061) - Y * 0.122, 0.017, "steel")
        f.tube(f.handle(-1), f.handle(1), 0.016, "steel")
    else:
        # This weight is squeezed between the palms, not carried by its
        # central handle. Mount it in the rigid (non-turning) palm frame.
        f.item("dumbbell", center, ry(90 if tool == "vertical" else 0), "hand1")
    return f


def horizontal(rig, t, *, cables=False, arc=False, neutral=False):
    depth = 1 - stroke(t)
    if cables:
        p = Pose(rig)
        p.turn(rx(7))
        p.hips((0, 0, 0.875))
        for s in SIDES:
            p.leg(s, (s * 0.152, s * 0.227, 0.09), (s * 0.2, -1, 0), rz(s * 7))
        f = Frame(p)
    else:
        f = sit(rig, lean=-6, bench=False)
        p = f.pose
        f.box((0, 0, 0.406), (0.418, 0.43, 0.068))
        f.box((0, 0.202, 0.84), (0.342, 0.073, 0.846), turn=rx(-6))
        f.post((0, 0.068, 0.04), 0.353, 0.077)
        f.post((0, 0.293, 0.04), 1.272, 0.083)
        f.box((0, 0.144, 0.034), (0.094, 0.632, 0.068), "steel")
        f.box((0, 0.33, 0.029), (0.97, 0.176, 0.058), "steel")
    shoulder = p.head("arm1")
    for s in SIDES:
        if arc:
            # The elbow travels around the shoulder with a fixed soft bend.
            phi = lerp(-2, 98, depth)
            ray = rz(s * phi) @ -Y
            lower = rz(s * (phi - 25)) @ -Y
            pivot = p.head(f"arm{s}")
            elbow = pivot + ray * p.length("arm1", "forearm1")
            wrist = elbow + lower * p.length("forearm1", "hand1")
            p.hold(s, None, lower, rz(s * (phi - 25)) @ (-X * s), ray, wrist=wrist)
        else:
            reach = lerp(0.665, 0.221, depth)
            if cables:
                grip = Vector((s * lerp(0.232, 0.373, depth), shoulder.y - reach,
                               shoulder.z - 0.091 - 0.074 * depth))
            else:
                pivot = Vector((s * 0.528, -0.264, 1.77))
                y = shoulder.y - reach
                grip = Vector((s * 0.314, y, pivot.z - math.sqrt(0.788 ** 2 - (y - pivot.y) ** 2)))
            p.hold(s, grip, -Y, -s * X if neutral or cables else -Z, (s * 1, 0.5, -1))
        grip = f.grip(s)
        if cables:
            point = pulley(f, (s * 1.03, 0.618, 1.365))
            anchor = grip.lerp(point, 0.133 / (point - grip).length)
            f.tube(point, anchor, 0.006, "chrome")
            f.tube(grip - Z * 0.086, grip + Z * 0.086, 0.014, "rubber")
            for end in SIDES:
                f.tube(grip + Z * (0.086 * end), anchor, 0.008, "rope")
        else:
            mast = Vector((s * 0.442, 0.33, 1.645))
            f.post((mast.x, mast.y, 0.035), mast.z - 0.035, 0.069)
            if arc:
                pivot = Vector((s * 0.236, shoulder.y, mast.z))
                f.tube(mast, pivot, 0.033)
                f.disc(pivot, 0.063, 0.074, "rubber", Z)
                f.tube(pivot, Vector((grip.x, grip.y, mast.z)), 0.026, "frame")
                f.tube(Vector((grip.x, grip.y, mast.z)), grip + Z * 0.094, 0.019)
                f.tube(grip - Z * 0.108, grip + Z * 0.108, 0.019, "rubber")
            else:
                # Arm pivots lie outboard of the shoulders. With the handle
                # in front of the seat, the link cannot occlude the head.
                f.tube(mast, pivot, 0.029, "frame")
                f.disc(pivot, 0.054, 0.092, "rubber")
                end = grip + s * X * 0.214
                f.tube(pivot, end, 0.022, "steel")
                if neutral:
                    f.tube(end, grip + Z * 0.1, 0.019, "frame")
                    f.tube(grip - Z * 0.1, grip + Z * 0.1, 0.017, "rubber")
                else:
                    f.tube(end, grip - s * X * 0.087, 0.017, "rubber")
    return f


add("svend press", squeeze, tool="plates", az=49, el=15, variant="plates")
add("dumbbell svend press", squeeze, tool="horizontal", az=43, el=13)
add("single dumbbell svend press", squeeze, tool="vertical", az=48, el=16)
add("kettlebell svend press", squeeze, tool="horns", az=55, el=15)
add("cable fly", horizontal, arc=True, cables=True, az=27, el=22)
add("cable chest press", horizontal, cables=True, az=36, el=16)
add("machine chest press", horizontal, az=35, el=21)
add("chest press", horizontal, neutral=True, az=44, el=17, variant="machine · neutral grip")
add("pec deck", horizontal, arc=True, az=34, el=20)
