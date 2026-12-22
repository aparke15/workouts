"""Forward and reverse footfalls, rear-foot supports and the lunge-to-press."""
import math

from mathutils import Vector
from exercises import back_squat, bulgarian_split_squat as bulgarian
from pose import Pose, ease, lerp, rep
from squats_pose import Foot, curve, trunk_lean, trunk_point

from . import add
from .common import Frame, Pin, SIDES, X, Y, Z, arm, relaxed, rx, ry, rz, stroke
from .shoulders import rack, lockout
from .squats import hold_load


def plant(p, feet, poles=None):
    """Keep feet where they land, even when a long stride limits hip height."""
    for s, (ankle, _) in feet.items():
        hip = p.head(f"thigh{s}")
        p.root.z += min(0, ankle.z + math.sqrt(0.829 ** 2 - (ankle - hip).xy.length_squared) - hip.z)
    for s, (ankle, turn) in feet.items():
        p.leg(s, ankle, poles[s] if poles else (s * 0.064, -1, 0), turn)


def split(rig, t, *, style="clasp", move="split", guided=False, hold=False, twist=False):
    press = style in ("press", "offset")
    u = min(1, t / 0.758) if press else t
    forward = move == "forward"
    step = move in ("forward", "backward", "cross")
    elevated = move in ("bench", "sling")
    p = Pose(rig)
    f = Frame(p)
    pace = min(u, 1 - u)
    if twist:
        pace = min(0.5, pace * 1.42)
    d = stroke(t, hold) if not step else ease((pace - 0.047) / 0.415)
    stride = ease((pace - 0.042) / 0.223) if step else 1
    lift = math.sin(stride * math.pi) * 0.103
    length = 0.698 if move == "cross" else 0.802 if guided else 0.862
    height = lerp(0.906 if step else 0.817 if elevated else 0.791, 0.546 if elevated else 0.508, d)
    lean = lerp(3 if step else 6, 13.7 if elevated else 9.1, d)
    back = lerp(-0.017, -length + 0.371 if forward else 0.324 if move == "cross" else 0.366,
                curve([(0.04, 0), (0.275, 0.774), (0.458, 1)], pace))
    if not step:
        back = lerp(0.325, 0.404, d)
    if guided:
        lean = lerp(3 if step else 8, 20, d)
    trunk_lean(p, lean)
    rail = None
    if guided:
        rail = 0.269 if step else 0.304
        p.hips((0, 0, 0))
        back = rail - trunk_point(p, back_squat.BAR).y
    shift = 0.034 * math.sin(stride * math.pi) * (-1 if forward else 1)
    if move == "cross":
        shift += 0.107 * stride
    if press or guided:
        shift = 0
    p.hips((shift, back, height))
    front = Foot(rig, 1, 0.117, -4)
    rear = Foot(rig, -1, 0.117 - (0.379 * stride if move == "cross" else 0), -5)
    a = front.place(-length * stride if forward else 0, lift if forward else 0)
    if elevated:
        laces = bulgarian.REAR_FOOT @ (bulgarian.LACES - p.rest("foot1"))
        y = 0.772
        if move == "bench":
            f.bench((0, y + laces.y + 0.045, 0), yaw=90)
            ankle = Vector((-0.117, y, bulgarian.PAD - laces.z))
        else:
            # Rear instep follows the pendulum of the suspension cradle.
            top = Vector((-0.117, 0.935, 1.994))
            y = lerp(0.66, 0.905, d)
            ankle = Vector((-0.117, y, top.z - math.sqrt(1.617 ** 2 - (y - top.y) ** 2)))
            heel = ankle + laces - Z * 0.025
            f.tube(top, heel + Z * 0.128, 0.016, "frame")
            for sign in SIDES:
                f.tube(heel + Z * 0.14, heel + sign * X * 0.076, 0.015, "band")
            f.tube(heel - X * 0.077, heel + X * 0.077, 0.021, "rubber")
        b = ankle, bulgarian.REAR_FOOT
    else:
        pitch = 38 * stride + 17 * d
        if forward:
            pitch = 56 * ease((pace - 0.151) / 0.28)
        b = rear.place(0 if forward else length * stride, 0 if forward else lift, pitch)
    poles = {1: (0.107, -1, 0), -1: (-0.086, -0.61, -1) if elevated else (-0.116, -1, -0.44)}
    if move == "cross":
        poles[-1] = (-0.6, -1, -0.37)
    plant(p, {1: a, -1: b}, poles)
    if twist:
        p.bend("spine", p.delta["spine"] @ rz(53 * rep(t, 0.348, 0.485, 0.547, 0.669))
               @ p.delta["spine"].transposed())
    if press:
        lock = rep(t, 0.481, 0.742, 0.793, 0.978)
        p.elevate(18 * lock)
        for s in SIDES:
            if style == "offset" and s == -1:
                p.delta["scapula-1"] = p.delta["spine"].copy()
                relaxed(p, s, spread=17)
            else:
                rack(p, s, lock, bell=True)
                lockout(p, s, lock)
                f.weight(s, "kettlebell", rx(139))
    else:
        hold_load(f, style, d, rail)
    return f


for key, style, step, length in [
    ("lunge", "empty", "forward", 69),
    ("barbell lunge", "back", "forward", 78),
    ("dumbbell lunge", "pair", "forward", 76),
    ("kettlebell goblet lunge", "kb", "forward", 74),
    ("kettlebell rotational lunge", "kb", "forward", 103),
    ("bodyweight reverse lunge", "clasp", "backward", 66),
    ("step-back lunge", "empty", "backward", 72),
    ("reverse lunge", "pair", "backward", 74),
    ("barbell reverse lunge", "back", "backward", 80),
    ("smith machine reverse lunge", "back", "backward", 80),
    ("kettlebell reverse lunge", "bells", "backward", 78),
    ("kettlebell lunge press", "press", "backward", 99),
    ("kettlebell offset reverse lunge and press", "offset", "backward", 101),
    ("curtsey lunges", "pair", "cross", 78),
    ("split squat", "clasp", "split", 69),
    ("isometric split squat", "clasp", "split", 72),
    ("dumbbell split squat", "pair", "split", 73),
    ("smith machine split squat", "back", "split", 76),
    ("barbell bulgarian split squat", "back", "bench", 76),
    ("kettlebell bulgarian split squat", "bells", "bench", 74),
    ("smith machine bulgarian split squat", "back", "bench", 78),
    ("trx lunge", "clasp", "sling", 71),
]:
    freeze = key.startswith("isometric")
    guided = key.startswith("smith")
    add(key, split, style=style, move=step, guided=guided, twist="rotational" in key, hold=freeze,
        frames=length, side=1, loop=not freeze, az=28 if step == "cross" else 43 if guided else 54,
        bilateral=["front delts"] if style == "press" else (),
        el=14, variant={"step-back lunge": "bodyweight", "curtsey lunges": "dumbbells",
                        "kettlebell lunge press": "double kettlebell"}.get(key))
