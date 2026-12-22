"""Press variations about a fixed pair of toes or knees, with open palm contacts."""
import math

from mathutils import Vector
from core_pose import settle
from pose import Pose, lerp, rep, toe

from . import add
from .common import Frame, Pin, SIDES, X, Y, Z, rx, ry, rz, stroke
from .squats import platform
from .tabletop import palm


def plank(rig, height, feet=0, knees=False, y=0.681, pitch=78):
    """Place the whole straight line on its pivot at the specified shoulder height."""
    p = Pose(rig)
    turn = rx(pitch)
    if knees:
        joint = "shin1"
        base = Vector((0.108, y - 0.403, 0.0625))
    else:
        joint = "foot1"
        sole = turn @ (toe(1) - p.rest("foot1"))
        base = Vector((0.128, y, feet - sole.z))
    reach = p.rest("arm1") - p.rest(joint)
    angle = math.acos((height - base.z) / reach.yz.length) + math.atan2(reach.y, reach.z)
    p.turn(rx(math.degrees(angle)))
    p.place("thigh1" if knees else "shin1", p.rest(joint), base)
    for s in SIDES:
        if knees:
            p.delta[f"shin{s}"] = rx(117)
        p.delta[f"foot{s}"] = rx(143) if knees else turn
    return p


def support_at(rig, width, wrist=0.032, lean=0, feet=0, knees=False, reach=0.597, **kwargs):
    top = wrist + math.sqrt(reach ** 2 - (width - 0.236) ** 2 - lean ** 2)
    p = plank(rig, top, feet, knees, **kwargs)
    return top, p.head("arm1").y + lean


def dome_down(f, y):
    f.ball((0, y, 0.188), (0.326, 0.326, 0.188), turn=rx(180), shape="dome")
    f.disc((0, y, 0.205), 0.341, 0.034, axis=Z)


def rings(f, y, level, width, length=1.22, radius=0.102):
    for s in SIDES:
        grip = Vector((s * width, y, level))
        # Tilt the top of the ring away from the planted forearm.
        tilt = ry(s * 33)
        f.ball(grip + tilt @ (radius * Z), radius, "pad", tilt @ rz(90), "ring")
        top = grip + tilt @ (Z * (radius * 2))
        f.tube(top, top + Z * length, 0.012, "frame")
        f.tube(top, top + Z * 0.089, 0.014, "band")
    f.disc((0, y, level + radius * 2 + length), 0.025, width * 2 + 0.414, "chrome")


def press(rig, t, *, style="plain", width=0.309, lean=0, yaw=3, pole=0.72, hold=False):
    d = stroke(t)
    if hold:
        d = 0.55 * (1 - stroke(t, True))
    knees = style == "knee"
    feet = 0.44 if style == "decline" else 0.436 if style == "feet" else 0
    surfaces = {"blocks": 0.132, "incline": 0.44, "hands": 0.548}
    surface = surfaces.get(style, 0)
    grip = {"dome": 0.22, "rings": 0.182}.get(style)
    wrist = grip + 0.085 if grip else surface + 0.032
    low = surface + (0.089 if style == "blocks" else 0.215)
    low = {"dome": 0.433, "rings": 0.315, "hands": 0.836,
           "decline": 0.247, "feet": 0.247}.get(style, low)
    top, y = support_at(rig, width, wrist, lean, feet, knees)
    if style == "feet":
        # The contact travels up the shins as the chest lowers.
        feet += -0.005 + 0.097 * d
    p = plank(rig, lerp(top, low, d), feet, knees)
    if knees:
        # The contact rolls from the shin to the front of the knee as
        # the torso lowers. Seat it before solving the planted palms.
        settle(p, ("thigh1", "shin1"), sink=0.0003)
    f = Frame(p, hands=() if grip else SIDES)
    if style == "incline":
        f.bench((0, y - 0.076, 0), 90)
    elif style == "decline":
        f.bench((0, 0.719, 0), 90)
    elif style == "feet":
        f.ball((0, 0.551, 0.302), 0.302)
        for s in SIDES:
            p.delta[f"foot{s}"] = rx(124)
    elif style == "hands":
        f.ball((0, y - 0.031, 0.302), 0.302)
        # A wide foot plant leaves a little less length in the sagittal plane.
        p.root.y += 0.021
        for s in SIDES:
            p.leg(s, (s * 0.224, 0.681, p.head("foot1").z), (s * 0.22, 0, -1), rx(78))
    elif style == "rings":
        rings(f, y, grip, width)
    elif style == "dome":
        dome_down(f, y)
    elif style == "archer":
        # Rotate around the feet, leaving the far hand on the ground.
        ankle = p.head("foot1")
        ankle.x = 0
        p.turn(rz(10.05 * d), ankle)
        p.root.y += 0.022 * d
        for s in SIDES:
            p.leg(s, ankle + X * (s * 0.128), (s * 0.148, 0, -1), rx(78))
    for s in SIDES:
        if style == "blocks":
            platform(f, y - 0.069, surface, 0.229, 0.347, s * width)
        elbow = Vector((s * pole, 1, 0.213))
        if grip:
            p.hold(s, (s * width, y, grip), -Z, -s * X, elbow)
        elif style == "hands":
            turn = ry(s * 35) @ rx(4)
            p.hold(s, None, turn @ -Y, turn @ -Z, elbow, wrist=(s * width, y, wrist))
        else:
            palm(p, s, (s * width, y, wrist), elbow, yaw=s * yaw, pronated=width < 0.2)
    if style == "band":
        across = [(-0.22, -0.043, 1.31), (-0.21, 0.051, 1.348),
                  (-0.147, 0.109, 1.401), (-0.062, 0.138, 1.418)]
        across += [(0, 0.14, 1.418)] + [(-x, a, b) for x, a, b in reversed(across)]
        pins = [Pin(p.point("spine", v), "spine") for v in across]
        f.cord([(-width, y - 0.018, 0.012), *pins, (width, y - 0.018, 0.012)], 0.012, "band")
    return f


def wall(rig, t):
    p = Pose(rig)
    f = Frame(p, hands=SIDES)
    lean = lerp(13, 26.2, stroke(t))
    p.turn(rx(lean))
    p.place("shin1", p.rest("foot1"), (0.128, 0, 0.09))
    f.box((0, -0.948, 0.931), (0.934, 0.039, 1.862), "guide")
    for s in SIDES:
        p.delta[f"foot{s}"] = rx(0)
        p.hold(s, None, rx(4) @ Z, rx(4) @ -Y, (s * 0.83, 0.4, -1),
               wrist=(s * 0.298, -0.896, 1.374))
    return f


for key, style, width, lean, yaw, pole, az in [
    ("archer push ups", "archer", 0.535, 0.062, 42, 0.32, 24),
    ("balance dome push-up", "dome", 0.334, 0, 0, 0.86, 49),
    ("balance dome plank", "dome", 0.334, 0, 0, 0.86, 64),
    ("banded push-up", "band", 0.313, 0, 5, 0.69, 122),
    ("close grip push ups", "plain", 0.183, 0.049, 2, 0.296, 39),
    ("decline push-up", "decline", 0.311, 0, 4, 0.86, 59),
    ("deficit push ups", "blocks", 0.337, 0, 7, 0.73, 57),
    ("diamond push ups", "plain", 0.13, 0.102, -29, 0.305, 35),
    ("incline plank hold", "incline", 0.246, 0, 0, 0.56, 66),
    ("incline push-up", "incline", 0.312, 0, 4, 0.742, 61),
    ("knee push ups", "knee", 0.304, 0, 7, 0.784, 64),
    ("pseudo planche push ups", "plain", 0.297, 0.252, 51, 0.404, 69),
    ("ring push-up", "rings", 0.291, 0, 0, 0.812, 59),
    ("ring plank", "rings", 0.265, 0, 0, 0.729, 65),
    ("stability ball push-up", "feet", 0.312, 0, 5, 0.818, 58),
    ("stability ball push-up (hands on ball)", "hands", 0.173, -0.083, 0, 0.52, 52),
    ("wide grip push ups", "plain", 0.484, 0.034, 22, 1.61, 42),
]:
    still = "plank" in key
    add(key, press, style=style, width=width, lean=lean, yaw=yaw, pole=pole, az=az,
        side=1 if style == "archer" else None, el=23 if style == "archer" else 15,
        loop=not still, hold=still, frames=76 if style == "archer" else 68)
add("wall push ups", wall, az=72, el=15)
