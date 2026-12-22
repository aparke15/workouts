"""Fixed bar grips, assisted stations, and alternating pulls."""

import math
from mathutils import Vector

from pose import Pose, ease, lerp, rep
from pulls import grasp, hang, legs, reach, station
from pulls_props import BAR
from . import add
from .common import Frame, SIDES, X, Y, Z, rx, ry, rz, stroke


def belt(f):
    """A dip belt and a suspended plate, with the chain clear of both thighs."""
    p = f.pose
    center = p.head("spine") - Z * 0.025
    f.ball(center, (0.18, 0.139, 0.063), "pad")
    weight = center - Z * 0.389 - Y * 0.224
    f.disc(weight, 0.147, 0.049, axis=Y)
    f.disc(weight, 0.051, 0.054, "steel", Y)
    f.disc(weight, 0.024, 0.057, axis=Y)
    for s in SIDES:
        f.tube(center + s * X * 0.121 - Y * 0.088, weight - s * Y * 0.032, 0.008, "chrome")


def knee_platform(f, *, dip=False):
    p = f.pose
    for s in SIDES:
        p.delta[f"shin{s}"] = rx(89)
        p.delta[f"foot{s}"] = rx(121) @ rz(-s * 8)
    knee = (p.head("shin1") + p.head("shin-1")) / 2
    height = knee.z - 0.064
    # The sled follows the knees on a vertical track. Each centimetre
    # it rises releases the same length of cable at the weight stack.
    top = 1.115 if dip else 1.55
    f.box((0, 0.079, height - 0.039), (0.41, 0.352, 0.078))
    f.box((0, -0.055, height - 0.108), (0.717, 0.065, 0.061), "steel")
    for s in SIDES:
        x = s * 0.34
        f.rail(x, -0.055, top - 0.01)
        f.box((x, -0.055, height - 0.108), (0.1, 0.095, 0.202), "rubber")
        f.box((s * 0.48, 0.105, 0.35), (0.192, 0.258, 0.055), "rubber")
        f.post((s * 0.48, 0.105, 0), 0.33)
    f.rail(-0.518, -0.276, top)
    f.box((-0.518, -0.276, top - height), (0.205, 0.153, 0.201), "rubber")
    f.tube((-0.518, -0.276, top - 0.03), (-0.34, -0.055, top - 0.03), 0.014)


def pull(rig, t, *, mode):
    flex = mode == "flex"
    a = rep(t, 0.032, 0.308, 0.626, 0.966) if mode in ("pause", "flex") else stroke(t)
    p = hang(rig, a, underhand=flex, down=0.52 + 0.48 * ease(a * 4))
    legs(p)
    f = Frame(p, station())
    if mode == "weighted":
        belt(f)
    if mode == "assist":
        knee_platform(f)
    if mode == "band":
        p.delta["thigh1"] = rx(-20)
        p.delta["shin1"] = rx(-13)
        p.delta["foot1"] = rx(10) @ rz(-8)
        sole = p.head("foot1") + rx(10) @ Vector((0, -0.095, -0.099))
        f.disc((0.126, 0, BAR), 0.028, 0.046, "band")
        for s in SIDES:
            f.tube((0.126 + 0.016 * s, -0.015, BAR), sole + X * (s * 0.069), 0.011, "band")
        f.tube(sole - X * 0.069, sole + X * 0.069, 0.011, "band")
    return f


def lengthwise_bar(f, width):
    """Either two parallel grips, or a single rail running front to back."""
    if width:
        for s in SIDES:
            f.rail(s * 0.525, 0.465, BAR, 1.25)
            f.tube((s * width, -0.19, BAR), (s * width, 0.467, BAR))
            f.tube((s * width, -0.142, BAR), (s * width, 0.142, BAR), 0.019, "rubber")
        f.box((0, 0.465, BAR), (1.087, 0.049, 0.053), "steel")
    else:
        for s in SIDES:
            f.post((0, s * 0.714, 0), BAR, 0.044)
            f.box((0, s * 0.714, 0.019), (1, 0.1, 0.038), "steel")
        f.tube((0, -0.719, BAR), (0, 0.719, BAR))


def special(rig, t, *, width, mode="overhand"):
    p = Pose(rig)
    alternate = mode in ("archer", "commando")
    parallel = mode in ("parallel", "commando")
    behind = mode == "behind"
    a = stroke((2 * t) % 1) if alternate else stroke(t)
    lead = 1 if t < 0.5 else -1
    arc = math.sin(a * math.pi)
    for s in SIDES:
        p.bend(f"scapula{s}", rz(s * 10 * a) @ ry(s * (2 + 4 * a)))
    # Measure the lowest possible hang from the actual wrist offset. In
    # commando grip, stagger the hands and keep the shoulders centred.
    hand = ry(180) @ rz(90 if parallel else 0)
    spacing = 0.064 if mode == "commando" else 0
    wrist = Vector((width, -spacing, BAR)) - hand @ (p.grip(1) - p.rest("hand1"))
    shoulder = p.head("arm1")
    y0 = -0.084 if behind else 0 if spacing else 0.06
    bottom = wrist.z - math.sqrt(reach(p) ** 2 - (wrist.x - shoulder.x) ** 2 - (wrist.y - y0) ** 2)
    y1, z1 = 0.323, BAR - 0.103
    shift = 0
    pitch = -4 - 16 * a - 8 * arc
    nod = 11 * a + 5 * arc
    if behind:
        y1, z1 = -0.119, BAR - 0.012
        pitch, nod = 1 + 6 * a, 19 * a + 9 * arc
    elif mode == "commando":
        # Move past the rail before the crown reaches it.
        shift = 0.174 * lead * ease(a * 1.95)
        y1, z1 = 0.158, BAR - 0.119
        pitch, nod = -1 - 8 * a, 5 * a
    elif mode == "archer":
        # Solve the lateral travel so the far arm straightens at the top.
        y1, z1 = 0.189, BAR - 0.123
        far = math.sqrt((reach(p) - 0.005) ** 2 - (y1 + 0.022) ** 2 - (wrist.z - z1) ** 2)
        shift = lead * (far + shoulder.x - wrist.x) * a
        pitch, nod = -4 - 8 * a, 5 * a
    p.turn(rx(-4))
    p.bend("spine", rx(pitch + 4))
    p.bend("head", rx(nod))
    center = Vector((shift, lerp(y0, y1, a) + (-0.052 if behind else 0.059) * arc,
                     lerp(bottom, z1, a)))
    p.place("scapula1", p.rest("arm1"), center + X * shoulder.x)
    for s in SIDES:
        if parallel:
            grip = ry(180) @ rz(s * 90)
        else:
            grip = rx((19 if behind else -17) * a) @ ry(180)
        pole = (s * (0.38 if width < 0.26 else 0.99), 0.025 if behind else -0.67, -0.31 - a)
        grasp(p, s, (s * width, -s * spacing, BAR), grip, pole, pronated=mode == "overhand" and width < 0.236,
              unwind=(0.55, 1.1) if behind else (0, 0.18))
    legs(p)
    f = Frame(p, [] if parallel else station())
    if parallel:
        lengthwise_bar(f, width)
    return f


add("pause pull-up", pull, mode="pause", frames=95, az=157, el=9)
add("flexed arm hang", pull, mode="flex", frames=101, until=0.62, az=41, el=9)
add("weighted pull-up", pull, mode="weighted", frames=84, az=37, el=11)
add("assisted pull ups", pull, mode="assist", frames=85, az=151, el=9)
add("band assisted pull ups", pull, mode="band", frames=80, az=147, el=12)
add("wide grip pull ups", special, width=0.491, az=164, el=9)
add("close-grip pull-ups", special, width=0.146, az=38, el=9)
add("neutral grip pull ups", special, width=0.277, mode="parallel", az=152, el=12)
add("behind-the-neck pull-up", special, width=0.395, mode="behind", az=153, el=10)
add("commando pull-up", special, width=0, mode="commando", frames=124, az=148, el=11)
add("archer pull ups", special, width=0.53, mode="archer", frames=128, az=179, el=8)
