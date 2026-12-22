"""Olympic barbell lifts. One uninterrupted pull, catch and recovery."""
import math

from mathutils import Vector
from pose import Pose, ease, lerp, rep
from squats_pose import Foot, curve, trunk_lean

from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz
from .deadlifts import straight_grip
from .lunges import plant


def lock_height(p, width, y):
    """Maximum height of a level shaft above softly locked arms."""
    wrist = p.hand_rotation(1, Z, -Y) @ (p.grip(1) - p.rest("hand1"))
    shoulder = p.head("arm1")
    span = (width - wrist.x - shoulder.x) ** 2 + (y - wrist.y - shoulder.y) ** 2
    return shoulder.z + math.sqrt(0.601 ** 2 - span) + wrist.z


def turnover(p, width, pull, rack, overhead, through, finish, snatch=False):
    """The hands roll around a horizontal bar, maintaining a constant spacing."""
    high = ease(through / 0.55)
    roll = ease((through - 0.29) / 0.71)
    catch = ease((through - 0.27) / 0.73)
    peak = Vector((0, p.head("arm1").y - 0.224, p.head("arm1").z - (0.156 if snatch else 0.021)))
    target = overhead if snatch else rack
    center = pull.lerp(peak, high).lerp(target, catch)
    # The bar goes around the face as the elbows turn under.
    center.y -= (0.101 if snatch else 0.19) * math.sin(catch * math.pi)
    center = center.lerp(overhead, finish)
    center.y -= 0.175 * math.sin(finish * math.pi)
    angle = lerp(-180 if snatch else -203, -180, finish) * roll
    hand = rx(angle)
    for s in SIDES:
        a = Vector((s * 0.473, 1, 0)).lerp(Vector((s * 1.264, 0.175, 0.91)), high)
        b = Vector((s * 0.374, -1, -0.047)).lerp(Vector((s * 1.227, -0.784, -0.76)),
                                              1 if snatch else finish)
        pole = a.lerp(b, roll)
        twist = None
        if snatch:
            pole.y += 0.886 * math.sin(math.pi * roll)
        else:
            # Lead up and back with the elbows, then turn them under the
            # shaft before they come forward. This keeps the wrists clear
            # as the hands move from an overhand grip into the rack.
            pole += Vector((s * 0.39, -0.09, -1.56)) * math.sin(math.pi * roll)
            pole += Vector((s * 0.13, 1.23, 0.4)) * math.sin(math.tau * roll)
            pole += Vector((-s * 0.4, 0.3, 0.8)) * math.sin(math.pi * finish)
            twist = s * curve([(0, 77), (0.456, 32), (0.876, 49), (1, 52)], through)
            twist += s * (8 * finish + 16 * math.sin(math.pi * finish))
        p.hold(s, center + s * width * X, hand @ -Z, hand @ Y, pole,
               pronated=True, forearm_roll=twist, unwind=(0.35, 0.7))
    return center


def jerk_stance(rig, u, split, wide=0.184, lower=False, turnout=None):
    """Drive through the heels, catch, then step in without sliding a shoe.

    `turnout` is the starting foot angle if it differs from the split. The
    shoes and knees only turn in while the feet are off the floor.
    """
    p = Pose(rig)
    leg = ease((u - 0.27) / 0.144)
    front = leg - 0.56 * ease((u - 0.537) / 0.146) - 0.44 * ease((u - 0.822) / 0.109)
    rear = leg - ease((u - 0.688) / 0.145)
    dip = rep(u, 0.046, 0.187, 0.193, 0.289)
    catch = rep(u, 0.291, 0.443, 0.533, 0.788)
    rise = rep(u, 0.219, 0.288, 0.297, 0.394)
    recovery = ease((u - 0.786) / 0.193) if lower else 0
    extension = ease((u - 0.232) / 0.212) - recovery
    lean = 1 + 3 * dip + (4 if split else 11) * catch
    trunk_lean(p, lean)
    x = 0.021 * (rear - front) if split else 0
    p.hips((x, 0.028 * dip + (-0.024 if split else 0.101) * catch,
            0.904 - 0.117 * dip + 0.077 * rise - 0.166 * catch - 0.052 * math.sin(recovery * math.pi)))
    feet = {}
    for s in SIDES:
        distance = (-0.347 * front if s == 1 else 0.473 * rear) if split else 0
        pitch = 27 * rise + (43 * rear if split and s == -1 else 0)
        lift = 0.058 * math.sin(math.pi * leg)
        if split:
            lift += 0.061 * (math.sin(math.pi * ease((u - 0.537) / 0.146))
                             + math.sin(math.pi * ease((u - 0.822) / 0.109)) if s == 1 else
                             math.sin(math.pi * ease((u - 0.688) / 0.145)))
        yaw = -1 if split else 6
        if turnout is not None:
            yaw = lerp(turnout, yaw, leg)
        foot = Foot(rig, s, wide + (0 if split else 0.041 * catch), yaw)
        feet[s] = foot.place(distance, lift, pitch)
    out = 0.064 if turnout is None else lerp(0.261, 0.064, leg)
    plant(p, feet, {s: (s * out, -1, 0) for s in SIDES})
    return p, extension


def explode(rig, t, *, hanging=False, snatch=False, power=False, muscle=False, jerk=None):
    width = 0.553 if snatch else 0.302
    second = jerk in ("push", "split") or jerk == "both" and t >= 0.552
    finish = 0
    if second:
        u = (t - 0.552) / 0.448 if jerk == "both" else t
        # After a clean, dip and drive from the stance it finished in.
        stance = dict(wide=0.203, turnout=12) if jerk == "both" else {}
        p, finish = jerk_stance(rig, u, jerk != "push", **stance)
        through = 1
    else:
        u = t / 0.552 if jerk == "both" else t
        p = Pose(rig)
        pull = ease((u - 0.029) / 0.359)
        if hanging:
            pull = 1 - 0.56 * rep(u, 0.025, 0.204, 0.24, 0.389)
        through = min(1, max(0, (u - 0.337) / 0.266))
        drive = rep(u, 0.317, 0.402, 0.412, 0.482) if not muscle else 0
        depth = rep(u, 0.416, 0.62, 0.679, 0.948) if not muscle else 0
        angle = 64 if not snatch else 61
        back = 0.313
        p.turn(rx(angle))
        p.hips((0, back, 0))
        start = 0.205 - straight_grip(p, 1, width, -0.119).z
        lean = angle * (1 - pull ** 1.51) - 6 * drive + depth * (31 if snatch else 16 if power else 21)
        p = Pose(rig)
        trunk_lean(p, lean)
        h = lerp(start, 0.904, pull) + 0.067 * drive - (0.191 if power else 0.453) * depth
        y = back * math.sin((1 - pull) * math.pi * 0.5) - 0.092 * drive
        p.hips((0, y + (0.232 if snatch else 0.152) * depth, h))
        feet = {}
        for s in SIDES:
            shift = ease((u - 0.421) / 0.098)
            foot = Foot(rig, s, 0.155 + (0 if muscle else 0.048 * shift), 5 + (0 if muscle else 7 * shift))
            feet[s] = foot.place(0, 0.063 * math.sin(math.pi * shift) if not muscle else 0, 32 * drive)
        plant(p, feet, {s: (s * (0.261 + 0.13 * depth), -1, 0) for s in SIDES})
    f = Frame(p)
    lift = through if snatch else finish
    p.elevate(14 * lift + 9 * math.sin(through * math.pi))
    if not snatch:
        position = ease((through - 0.462) / 0.538) * (1 - finish)
        # Protract the shoulder blades under the shaft. With the shoulders
        # too far back, the elbow solver can only point the elbows upwards.
        trunk = p.delta["spine"]
        for s in SIDES:
            reach = rz(-s * 31 * position) @ ry(s * 4.5 * position)
            p.bend(f"scapula{s}", trunk @ reach @ trunk.transposed())
    shoulder = p.head("arm1")
    y = -0.119 if not second else shoulder.y - 0.148
    # The initial pull ends at the hip crease. The rack stays just in front
    # of the clavicles and the overhead position stays above the midfoot.
    ready = straight_grip(p, 1, width, y)
    pull = Vector((0, y, ready.z))
    rack = p.point("spine", (0, -0.098, 1.574))
    overhead_y = -0.046 if not second else shoulder.y + 0.01
    overhead = Vector((0, overhead_y, lock_height(p, width, overhead_y)))
    center = turnover(p, width, pull, rack, overhead, through, finish, snatch)
    f.bar(center)
    return f


for name, options, frames in [
    ("clean", {}, 70),
    ("hang clean", dict(hanging=True), 69),
    ("hang power clean", dict(hanging=True, power=True), 63),
    ("clean and jerk", dict(jerk="both"), 119),
    ("push jerk", dict(jerk="push"), 61),
    ("split jerk", dict(jerk="split"), 69),
    ("snatch", dict(snatch=True), 71),
    ("hang snatch", dict(snatch=True, hanging=True), 70),
    ("muscle snatch", dict(snatch=True, muscle=True), 65),
]:
    add(name, explode, frames=frames, az=42 if options.get("snatch") else 52, el=13, loop=False, **options)
