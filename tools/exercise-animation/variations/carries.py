"""Footfalls in world space, overhead and side carries, balance and halos."""
import math

from mathutils import Vector
from exercises.conditioning import shoe, step
from pose import Pose, ease, lerp, rep

from . import add
from .common import arm, relaxed, rx, ry, rz, straight_wrist
from .scene import Frame, SIDES, X, Y, Z
from .shoulders import rack, lockout


def gait(rig, t, stride=0.395, tandem=False, mobile=False):
    """Each foot stays in world space until the next heel rise.

    Take four steps, starting together and bringing the last foot even.
    For a tandem walk, start and finish heel to toe instead.
    """
    q = min(4, max(0, t * 4))
    distance = q - 0.5
    if not tandem:
        if q < 1:
            distance = q * q / 2
        if q > 3:
            distance = 3 - (4 - q) ** 2 / 2
    p = Pose(rig)
    swing = math.sin(q * math.pi)
    yaw = math.sin((q + 0.5) * math.pi) * min(1, q, 4 - q)
    p.turn(rz(-3.3 * yaw if mobile else 0))
    p.bend("spine", rz(7.2 * yaw if mobile else 0))
    p.delta["head"] = rx(2)
    p.hips(((-0.021 if tandem else -0.036) * swing, -stride * distance,
            (0.899 if tandem else 0.878 if mobile else 0.89) + 0.016 * swing ** 2))
    feet = {}
    for s in SIDES:
        start = 0 if s == 1 else 1
        u = q - start
        if u >= 2:
            u -= 2
            start += 2
        progress = ease((u - 0.069) / 0.88)
        initial = start - 1 if tandem else max(0, start - 1)
        target = start + 1 if tandem else min(3, start + 1)
        y = -stride * lerp(initial, target, progress)
        height = (0.094 if tandem else 0.079) * math.sin(math.pi * progress)
        pitch = (19 if tandem else 29) * (ease(u / 0.28) - ease((u - 0.28) / 0.48))
        width = 0.011 + 0.119 * math.sin(math.pi * progress) if tandem else 0.098
        step(p, s, width, y, height, pitch, 0 if tandem else 4)
        feet[s] = (p.head(f"foot{s}"), p.delta[f"foot{s}"])
    # Raise the hips to lengthen the stance leg, constrained by both
    # planted shoes during double support. Finish upright, knees unlocked.
    rise = 0.916 - p.head("thigh1").z
    for s, (ankle, _) in feet.items():
        hip = p.head(f"thigh{s}")
        rise = min(rise, ankle.z + math.sqrt(0.831 ** 2 - (hip - ankle).xy.length_squared) - hip.z)
    p.root.z += rise
    for s, (ankle, turn) in feet.items():
        p.leg(s, ankle, (s * 0.065, -1, 0), turn)
    return p, yaw


def walk(rig, t, *, tool="", overhead=False, one=False, tandem=False):
    loaded = tool != ""
    lower = overhead and one
    travel = min(1, t / 0.795) if lower else t
    p, yaw = gait(rig, travel, 0.285 if tandem else 0.392 if loaded else 0.438, tandem, not loaded)
    f = Frame(p)
    if tandem:
        # A narrow line makes the alternating foot placement easy to read.
        f.box((0, -0.482, 0.001), (0.048, 1.891, 0.002), "guide")
    lift = 1 - ease((t - 0.804) / 0.186) if lower else 1
    if overhead:
        p.elevate(18 * lift)
        if one:
            p.delta["scapula-1"] = p.delta["spine"].copy()
    if tool == "bag":
        center = p.point("spine", (0, -0.229, 1.237))
        f.ball(center, (0.34, 0.151, 0.186), "frame")
        for s in SIDES:
            f.ball(center + X * (s * 0.195), (0.049, 0.131, 0.16), "pad")
            p.hold(s, center + Vector((s * 0.047, -0.143, -0.021)), (-s, 0, 0.247),
                   Y, (s * 0.85, 0, -1))
        return f
    for s in SIDES:
        if tandem:
            arm(p, s, ry(-s * 38), ry(-s * 33) @ rx(-15))
        elif not loaded or one and s == -1:
            a = 4 - s * yaw * (12 if loaded else 22)
            bend = 16 + min(1, travel * 6, (1 - travel) * 6) * (10 if loaded else 23)
            arm(p, s, rx(a) @ ry(-s * 8), rx(a - bend) @ ry(-s * 5))
        elif overhead:
            rack(p, s, lift, neutral=True, bell=tool == "kettlebell")
            lockout(p, s, lift)
            f.weight(s, tool, rx(139) if tool == "kettlebell" else rx(0))
        else:
            arm(p, s, ry(-s * 8), rx(-3) @ ry(-s * 6))
            # Kettlebells hang from free handles, not in line with a tilted wrist.
            f.item(tool, f.grip(s), rz(90), f"hand{s}")
    return f


def stand(rig, t, *, kind):
    p = Pose(rig)
    f = Frame(p)
    u = ease((t - 0.047) / 0.567)
    if kind == "tandem":
        p.hips((-0.062 * math.sin(math.pi * u), -0.143 * u, 0.898))
        for s in SIDES:
            if s == 1:
                step(p, s, 0.191 - 0.18 * u, -0.286 * u, 0.095 * math.sin(math.pi * u), 0)
            else:
                step(p, s, 0.011, 0, 0, 0)
            relaxed(p, s, spread=12)
        return f
    dome = kind.startswith("dome")
    one = kind != "dome"
    base = 0.215 if dome else 0
    if dome:
        f.ball((0, 0, 0.033), (0.323, 0.323, 0.188), shape="dome")
        f.disc((0, 0, 0.022), 0.331, 0.044, "frame", Z)
    x = 0.070 if dome else 0.122
    # Shift over the stance hip before the other foot leaves the floor.
    shift = ease(t / 0.286) if one else 0.08 * math.sin(2 * math.pi * t)
    p.hips((x * shift, 0.021, base + 0.898 + 0.012 * u))
    for s in SIDES:
        lifted = u if one and s == -1 else 0
        step(p, s, x, 0.176 * lifted, base + 0.127 * lifted, 11 * lifted)
        relaxed(p, s, spread=10 + (33 if dome else 12) * u)
    if not dome:
        rail = Vector((-0.566, -0.12, 1.024))
        f.rail(rail.x, rail.y, rail.z)
        p.hold(-1, rail + 0.072 * Z, (-0.72, -0.19, -0.675), (0.6, 0, -1), (-0.28, 1, 0.09))
    return f


def leg_swing(rig, t, *, lateral=False):
    p = Pose(rig)
    f = Frame(p)
    p.hips((-0.079, 0.018, 0.908))
    step(p, -1, 0.093, 0, 0, 0)
    rail = Vector((-0.522, -0.14, 1.066))
    f.rail(rail.x, rail.y, rail.z)
    p.hold(-1, rail + Z * 0.071, (-0.65, -0.28, -0.67), (0.64, 0, -1), (-0.28, 1, 0.19))
    phase = math.sin(math.tau * t)
    if lateral:
        turn = rx(-23) @ ry(-12 - 47 * phase)
    else:
        turn = ry(-12) @ rx(-18 - 48 * phase)
    p.delta["thigh1"] = turn
    p.delta["shin1"] = turn @ rx(12)
    p.delta["foot1"] = turn @ rx(7)
    relaxed(p, 1, spread=47 if lateral else 25)
    return f


def halo(rig, t, *, bell):
    p = Pose(rig)
    f = Frame(p)
    a = math.tau * t - 0.24 * math.sin(math.tau * t)
    arc = math.sin(a)
    rear = 0.5 - 0.5 * math.cos(a)
    p.elevate(12 * rear)
    center = Vector((0.212 * arc, -0.269 + 0.489 * rear, 1.421 + 0.19 * rear + 0.231 * arc ** 2))
    across = ry(64 * arc) @ X
    width = 0.088 if bell else 0.146
    for s in SIDES:
        grip = center + s * across * width
        pole = (s * (0.85 + 0.64 * rear), -0.55, -0.91 + 1.66 * rear)
        straight_wrist(p, s, grip, pole, forearm_roll=43 * s)
    if bell:
        away = Vector((0.98 * arc, 0.31 * rear, 1 - 1.8 * rear)).normalized()
        f.ball(center + away * 0.134, 0.092, "rubber")
        for s in SIDES:
            f.tube(f.grip(s) - away * 0.056, f.grip(s) + away * 0.116, 0.016, "steel")
        f.tube(f.grip(-1) - away * 0.056, f.grip(1) - away * 0.056, 0.016, "steel")
    else:
        f.tube(f.handle(-1), f.handle(1), 0.016, "steel")
        for s in SIDES:
            f.disc(center + s * across * 0.109, 0.073, 0.058, axis=across)
    return f


for name, tool, one, overhead in (
    ("walking", "", False, False),
    ("heel-to-toe walk", "", False, False),
    ("dumbbell farmer's walk", "dumbbell", False, False),
    ("kettlebell farmer's walk", "kettlebell", False, False),
    ("suitcase carry", "kettlebell", True, False),
    ("dumbbell overhead carry", "dumbbell", True, True),
    ("double dumbbell overhead carry", "dumbbell", False, True),
    ("kettlebell overhead carry", "kettlebell", True, True),
    ("double kettlebell overhead carry", "kettlebell", False, True),
    ("sandbag carry", "bag", False, False),
):
    tandem = name == "heel-to-toe walk"
    add(name, walk, tool=tool, one=one, overhead=overhead, tandem=tandem, side=1 if one else None,
        bilateral=["obliques", "lower back"] if name == "suitcase carry" else (),
        loop=False, preview=0.4 if tandem or one and overhead else 0.5,
        frames=88 if tandem or one and overhead else 63 if not tool else 72,
        az=25 if tandem else 56 if not tool else 42, el=24 if tandem else 13)
add("tandem stance", stand, kind="tandem", loop=False, az=38, el=22)
add("balance dome stand", stand, kind="dome", loop=False, az=43, el=17)
add("balance dome single-leg stand", stand, kind="dome-one", side=1, loop=False, az=38, el=17)
add("supported single-leg stand", stand, kind="rail", side=1, loop=False, az=41, el=17)
add("front-to-back leg swing", leg_swing, side=1, az=67, el=13, frames=46)
add("lateral leg swing", leg_swing, side=1, lateral=True, az=29, el=14, frames=48)
add("halo", halo, bell=False, az=40, el=16, variant="dumbbell", frames=84)
add("kettlebell halo", halo, bell=True, az=36, el=19, frames=88)
