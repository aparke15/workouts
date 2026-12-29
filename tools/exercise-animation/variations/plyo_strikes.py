"""A heavy bag shoved away and caught, and a sledgehammer swung onto a tire."""
import math

from mathutils import Vector
from pose import align
from squats_pose import curve, hermite

from .common import X, Y, Z, rx, rz
from .flight import REST, Act, free_arms, scripts

script = scripts(__name__)

# Heavy bag

HANGER, BAG = Vector((0.04, -0.6, 2.42)), 0.165
PALM = 1.3  # height of the hand on the bag


def bag_face(t):
    """Near face of the bag at hand height: shoved, swinging freely, then caught."""
    keys = [(0.12, -0.24, 0), (0.5, -0.62, -1.75), (0.86, -0.94, 0), (1.22, -0.62, 1.75), (1.76, -0.24, 0)]
    if t <= keys[0][0] or t >= keys[-1][0]:
        return keys[0][1]
    a, b = next((a, b) for a, b in zip(keys, keys[1:]) if t <= b[0])
    return hermite(a[:2], b[:2], a[2], b[2], t)


def shove(f, act, t):
    p = f.pose
    free_arms(f, act, t, (-1,))
    face = bag_face(t)
    # The bag is a pendulum from its hanger, so its face tips as it travels.
    turn = rx(math.degrees(math.atan2(face - BAG - HANGER.y, HANGER.z - PALM)))
    axis = turn @ -Z
    top, bottom = HANGER + axis * 0.42, HANGER + axis * 1.52
    f.tube(top, bottom, BAG, "rubber")
    f.tube(top + axis * 0.1, top + axis * 0.14, BAG + 0.004, "steel")
    f.tube(HANGER, top, 0.012, "chrome")
    f.box(HANGER + Z * 0.03, (0.5, 0.09, 0.06), "frame")
    contact = Vector((HANGER.x, face, PALM))
    # The open hand waits at arm's length while the bag is out of reach.
    waiting = min(1, max(0, (t - 0.5) / 0.12)) * min(1, max(0, (1.22 - t) / 0.12))
    wrist = contact + Vector((0, 0.05, -0.045))
    wrist.y = max(wrist.y, -0.575) if waiting else wrist.y
    far = wrist - p.head("arm1")
    if far.length > 0.596:
        wrist = p.head("arm1") + far * (0.596 / far.length)
    p.hold(1, None, turn @ rx(6) @ Z, turn @ rx(6) @ -Y, (0.75, 0.55, -0.7), wrist=wrist, forearm_roll=70)
    f.open_hands = (-1, 1)


def thrust():
    guard, back = {1: REST, -1: (-44, 92, 14)}, {1: REST, -1: (-14, 96, 16)}
    a = Act({1: (0.17, 0.27), -1: (-0.17, -0.2)}, z=0.83, hip=(0.02, 0.1), lean=4, yaw=24, arms=guard)

    def key(dt, *, z, hip, lean, yaw, twist, heel, arms):
        a.to(dt, z, hip=hip, lean=lean, yaw=yaw, twist=twist, arms=arms)
        a.set("heel1", heel)
        a.set("spin1", yaw * 0.5 - 12)
    loaded = dict(z=0.82, hip=(0.02, 0.12), lean=2, yaw=26, twist=24, heel=0, arms=guard)
    a.set("twist", 24)
    a.set("spin1", 1)
    key(0.12, **loaded)
    key(0.38, z=0.85, hip=(0.0, -0.03), lean=10, yaw=0, twist=-20, heel=26, arms=back)
    key(0.36, z=0.85, hip=(0.0, -0.03), lean=9, yaw=-2, twist=-20, heel=26, arms=back)
    key(0.36, z=0.85, hip=(0.0, -0.02), lean=9, yaw=0, twist=-18, heel=22, arms=back)
    key(0.54, **loaded)
    return a.close(0.14)


# Sledgehammer

TIRE = Vector((0, -1.25, 0))


def swinging(f, act, t):
    """`end` is the lower hand, `angle` the handle above forward and `slide` the gap to the upper hand."""
    p = f.pose
    angle, side = math.radians(act.value("angle", t)), act.value("tilt", t)
    end = Vector([act.value(f"end{k}", t) for k in "xyz"])
    way = rz(side) @ Vector((0, -math.cos(angle), math.sin(angle)))
    lower = end + way * 0.05
    for s in (-1, 1):
        grip = lower if s < 0 else lower + way * act.value("slide", t)
        reach = grip - p.head(f"arm{s}")
        if reach.length > 0.655:
            grip = p.head(f"arm{s}") + reach * (0.655 / reach.length)
        # Fingers across the handle and both thumbs toward the head.
        fingers = (reach - way * reach.dot(way) * 0.999).normalized()
        p.hold(s, grip, fingers, (way * -s).cross(fingers), (s * 0.75, 0.35, -0.7))
        if s < 0:
            lower = f.grip(s)
    f.swivel(-1, "sledgehammer", align(Z, X, way, X))
    f.item("tire", TIRE)


def hammer():
    a = Act({1: (0.21, 0.17), -1: (-0.2, -0.1)}, z=0.86, lean=8, out=8)

    def key(dt, end, angle, slide, *, tilt=0, z=0.86, lean=8, gaze=0.35, **options):
        a.to(dt, z, lean=lean, gaze=gaze, **options)
        for name, value in dict(zip(("endx", "endy", "endz"), end), angle=angle, slide=slide, tilt=tilt).items():
            a.set(name, value)
    ready = ((-0.1, -0.33, 0.93), 52, 0.5)
    key(0, *ready, tilt=24)
    key(0.15, *ready, tilt=24)
    key(0.34, (-0.03, -0.42, 1.38), 84, 0.4, tilt=14, z=0.89, lean=2)
    key(0.28, (0, -0.16, 1.78), 128, 0.2, z=0.905, lean=-5, gaze=0.2)
    key(0.05, (0, -0.16, 1.78), 128, 0.18, z=0.905, lean=-5, gaze=0.2)
    key(0.17, (0, -0.52, 1.42), 58, 0.12, z=0.83, lean=22)
    key(0.13, (0, -0.265, 0.69), -31, 0.1, z=0.66, lean=48, gaze=0.45)
    key(0.13, (0, -0.28, 0.7), -20, 0.1, z=0.67, lean=46)
    key(0.13, (0, -0.265, 0.69), -31, 0.1, z=0.67, lean=46)
    key(0.72, *ready, tilt=24)
    return a.close(0.05)


script("heavy bag thrust", thrust(), upper=shove, side=1, az=62, el=12)
script("sledgehammer swing", hammer(), upper=swinging, az=60, el=13)
