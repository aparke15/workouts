"""Plank supports with fixed wrists and held or alternating foot positions."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp, rep, toe
from squats_pose import curve

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, straight_wrist, stroke
from .standing_legs import seated
from .tabletop import palm


def trunk(rig, center, angle):
    p = Pose(rig)
    p.turn(rx(90 - angle))
    p.place("spine", (0, 0, 1.49), center)
    return p


def line(rig, feet, height, y=-0.565, floor=0, pitch=78, length=0.831):
    rest = Pose(rig)
    shoe = rx(pitch)
    sole = shoe @ (toe(1) - rest.rest("foot1"))
    ankle_z = floor - sole.z
    leg = math.sqrt(length ** 2 - (feet - 0.085) ** 2)
    angle = math.asin((height - ankle_z) / (0.567 + leg))
    p = trunk(rig, (0, y, height), math.degrees(angle))
    back = y + math.cos(angle) * (0.567 + leg)
    for s in SIDES:
        p.leg(s, (s * feet, back, ankle_z), (0, 0, -1), shoe)
    return p


def ground(p, s, y=-0.565, width=0.244, height=0.032):
    palm(p, s, (s * width, y, height), yaw=s * 4)


def high(rig, t, *, single=False):
    p = line(rig, 0.355 if single else 0.119, 0.627)
    if not single:
        # Leave space under the knees while stepping back out of the kneel.
        start = 1 - ease((t - 0.33) / 0.317)
        targets = {s: p.head(f"foot{s}") for s in SIDES}
        p.turn(rx(2.02 * start), Vector((0, -0.565, 0.627)))
    if single:
        # The shoulder stays over the supporting hand while the feet are spread.
        ground(p, 1)
        hand = p.point("spine", (-0.064, 0.192, 1.197))
        d = stroke(t, True)
        wrist = Vector((-0.244, -0.565, 0.032)).lerp(hand - Y * 0.069, d)
        around = math.sin(math.pi * d)
        wrist.x -= 0.321 * around
        wrist.z += 0.04 * around
        turn = rz(123 * d) @ rx(4 - 36 * d)
        p.hold(-1, None, turn @ -Y, turn @ -Z, (-0.73, 1, 0.3), wrist=wrist, forearm_roll=-63)
    else:
        for s in SIDES:
            ground(p, s)
            phase = t * 2.85 - (0 if s == 1 else 0.91)
            step = ease(phase)
            end = targets[s]
            end.y -= 0.418 * (1 - step)
            end.z += math.sin(step * math.pi) * 0.078
            p.leg(s, end, (s * 0.057, -0.682, -1), rx(78))
    return Frame(p, hands=SIDES)


def alternating(rig, t, *, twist=False, pilates=False):
    p = line(rig, 0.078 if pilates else 0.164, 0.622)
    if not pilates:
        drive = rep((t * 2) % 1, 0.024, 0.433, 0.551, 0.969)
        brace = 1 if t < 0.5 else -1
        target = p.head(f"foot{brace}")
        planted = p.head(f"foot{-brace}")
        p.turn(rx(4 * drive ** 0.67), Vector((0, -0.565, 0.622)))
        if twist:
            p.delta["pelvis"] = ry(-12 * brace * drive) @ p.delta["pelvis"]
        p.leg(-brace, planted, (-0.116 * brace * drive, -0.142 * drive, -1), rx(78))
    if pilates:
        # Rock around the planted toes without translating the palms.
        phase = (t * 2) % 1
        angle = curve([(0, 0), (0.358, -4), (0.651, 7), (1, 0)], phase)
        p.root += (rx(78) @ (toe(1) - p.rest("foot1"))
                   - rx(78 + angle) @ (toe(1) - p.rest("foot1")))
        for s in SIDES:
            p.delta[f"foot{s}"] = rx(78 + angle)
    for s in SIDES:
        ground(p, s)
        d = rep(t * 2 - (0 if s == 1 else 1), 0.024, 0.433, 0.551, 0.969)
        if d > 0:
            if pilates:
                p.bend(f"thigh{s}", rx(24 * d))
                p.delta[f"foot{s}"] = rx(78 + angle + 61 * d)
            else:
                start = target
                hip = p.head(f"thigh{s}")
                end = Vector((s * (0.064 if twist else 0.124), hip.y + 0.065, 0.246))
                ankle = start.lerp(end, d)
                ankle.z += 0.046 * math.sin(math.pi * d)
                pole = (s * (-0.871 if twist else 0.119) * d, -0.625 * d, -1)
                p.leg(s, ankle, pole, rx(78 + 8 * d))
    return Frame(p, hands=SIDES)


def jack(rig, t):
    d = rep(t, 0.051, 0.425, 0.541, 0.915)
    lift = math.sin(d * math.pi) ** 0.68
    spread = lerp(0.064, 0.399, d)
    # Both soles leave the floor together. The wrists stay put as the knees
    # soften and the feet follow a shorter lengthwise arc out to the sides.
    p = line(rig, spread, 0.616, floor=0.078 * lift, length=0.826 - 0.009 * lift)
    for s in SIDES:
        ground(p, s)
    return Frame(p, hands=SIDES)


def back_row(rig, t, *, hip=False):
    p = line(rig, 0.368 if hip else 0.31, 0.747)
    f = Frame(p)
    for s in SIDES:
        d = rep(t * 2 - (0 if s == 1 else 1), 0.048, 0.419, 0.53, 0.95)
        hand = Vector((s * 0.267, -0.565, 0.074))
        goal = p.point("spine", (s * 0.338, -0.123, 1.112 if hip else 1.248))
        hand = hand.lerp(goal, d)
        p.hold(s, hand, -Z, -s * X, (s * 0.254, 1, 0.478))
        f.item("dumbbell", hand, rz(90), f"hand{s}")
    return f


def low_arm(p, s, y=-0.565, level=0.066):
    # The forearm rests on the floor with the elbow directly under the shoulder.
    elbow = Vector((s * 0.236, y, level))
    wrist = elbow + Vector((s * 0.007, -0.2785, -0.034))
    palm(p, s, wrist, (0.025 * s, 1, -1))


def low(rig, t, *, straps=False):
    height = 0.388
    floor = 0.194 if straps else 0.44
    p = line(rig, 0.135, height, floor=floor)
    f = Frame(p, hands=SIDES)
    support_y = p.head("foot1").y
    if straps:
        f.disc((0, support_y, 1.74), 0.021, 0.422, "chrome")
    else:
        f.bench((0, support_y + 0.046, 0), 90)
    # Start slightly flexed with the same feet and elbows, then extend fully.
    d = 1 - stroke(t, True)
    targets = [p.head(f"foot{s}") for s in SIDES]
    origin = Vector((0, -0.565, height))
    p.turn(rx(-5 * d), origin)
    for s, foot in zip(SIDES, targets):
        foot.y -= (0.2 if straps else 0.098) * d
        if straps:
            foot.z += 1.343 - math.sqrt(1.343 ** 2 - (foot.y - support_y) ** 2)
        p.leg(s, foot, (0, 0, -1), rx(78))
        low_arm(p, s)
        if straps:
            top = Vector((s * 0.051, support_y, 1.74))
            knot = top.lerp(foot, 0.781)
            f.tube(top, knot, 0.014, "frame")
            f.tube(knot, knot + 0.075 * Z, 0.016, "band")
            rest = foot + Vector((0, -0.012, -0.135))
            for j in SIDES:
                f.tube(knot, rest + X * (j * 0.073), 0.011, "frame")
            f.tube(rest - X * 0.073, rest + X * 0.073, 0.015, "rubber")
    return f


def pull_apart(rig, t):
    return seated(rig, curve([(0, 0), (0.31, 0.408), (0.49, 0.51), (1, 1)], t))


add("high plank", high, loop=False, az=62, el=16)
add("single-arm plank", high, single=True, loop=False, side=1, az=111, el=27)
add("plank jack", jack, frames=25, az=130, el=31)
add("plank knee tuck", alternating, az=65, el=14, frames=90)
add("twisted mountain climbers", alternating, twist=True, az=39, el=15, frames=44)
add("pilates leg pull front", alternating, pilates=True, az=118, el=16, frames=92)
add("plank row", back_row, az=131, el=24, frames=105)
add("renegade row", back_row, hip=True, az=119, el=21, frames=110)
add("bench decline plank hold", low, loop=False, az=64, el=16)
add("trx plank", low, straps=True, loop=False, az=72, el=14)
add("leg pull apart", pull_apart, az=26, el=31, frames=76)
