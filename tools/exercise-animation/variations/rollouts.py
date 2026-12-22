"""Kneeling rollouts, forearm transitions and feet on a traveling stability ball."""
import math
from functools import lru_cache

import numpy as np

from mathutils import Vector
from equipment import SHOE_PROFILE, SHOE_YAW
from pose import Pose, lerp, rep
from skin import Skin
from squats_pose import curve

from . import add
from .common import Frame, SIDES, X, rx, ry, rz, stroke
from .planks import ground, line, trunk
from .tabletop import palm


def roll(rig, t, *, bar=False):
    p = Pose(rig)
    f = Frame(p)
    depth = rep(t, 0.034, 0.493, 0.557, 0.965)
    radius, width = (0.205, 0.251) if bar else (0.116, 0.123)
    angle = lerp(-6, 71, depth)
    chest = lerp(49 if bar else 62, 73, depth)
    p.turn(rx(angle))
    p.bend("spine", rx(chest - angle + 3))
    p.bend("head", rx(8))
    p.place("thigh1", p.rest("shin1"), (0.108, 0, 0.064))
    shoulder = p.head("arm1")
    along = math.sqrt(0.674 ** 2 - (shoulder.z - radius) ** 2 - (width - shoulder.x) ** 2)
    center = Vector((0, shoulder.y - along, radius))
    for s in SIDES:
        p.delta[f"shin{s}"] = rx(87.5)
        p.delta[f"foot{s}"] = rx(146.7)
        grip = center + X * (s * width)
        direction = (grip - p.head(f"arm{s}")).normalized()
        p.hold(s, grip, direction, (0, -direction.z, direction.y), (s * 0.35, 1, -1),
               forearm_roll=71 * s)
    if bar:
        f.bar(center)
    else:
        f.disc(center, 0.019, 0.402, "rubber")
        f.disc(center, radius, 0.071, "pad")
        f.disc(center, 0.076, 0.078, "steel")
        f.disc(center, 0.04, 0.088, "rubber")
    return f


def military(rig, t):
    # One sequence with each arm leading. During a transfer, roll just enough
    # to keep the other elbow bearing weight until its own palm is planted.
    u = (t * 2) % 1
    lead = 1 if t < 0.5 else -1
    moves = {lead: rep(u, 0.005, 0.206, 0.526, 0.736),
             -lead: rep(u, 0.227, 0.432, 0.764, 0.971)}
    twist = moves[1] - moves[-1]
    height = 0.393 + 0.229 * (moves[1] + moves[-1]) / 2 + 0.012 * twist ** 2
    p = line(rig, 0.239, height)
    p.root.y += 0.806 - p.head("foot1").y
    roll = ry(-math.degrees(math.asin(twist * 0.229 / 0.472)))
    p.bend("spine", roll)
    for s in SIDES:
        d = moves[s]
        up = math.sin(d * math.pi)
        wrist = Vector((s * (0.243 + 0.056 * up), -0.565 - 0.2785 * (1 - d), 0.032 + 0.077 * up))
        palm(p, s, wrist, (s * (0.043 + 0.4 * d), 1, -1 + d), forearm_roll=s * 79)
    return Frame(p, hands=SIDES)


def rolling_pose(rig, d, pike, ankle_z):
    # The shoulders stay over the palms. Fold about the hips for the pike,
    # and allow a small rise of the hips as the knees roll underneath.
    p = trunk(rig, (0, -0.566, 0.627), lerp(-0.4, -67 if pike else -30, d))
    f = Frame(p, hands=SIDES)
    if pike:
        pitch = 124 - 50 * d
        hip = p.head("thigh1")
        ankle_y = hip.y + math.sqrt(0.83 ** 2 - (ankle_z - hip.z) ** 2 - 0.043 ** 2)
        y = ankle_y - 0.13 * (1 - d * d)
    else:
        pitch = 124 + 22 * d
        hip = p.head("thigh1")
        bend = math.radians(11 + 110 * d)
        length2 = 0.414 ** 2 + 0.420 ** 2 + 2 * 0.414 * 0.42 * math.cos(bend)
        ankle_y = hip.y + math.sqrt(length2 - (ankle_z - hip.z) ** 2 - 0.043 ** 2)
        y = ankle_y - 0.13 + 0.278 * d ** 1.7
    f.ball((0, y, 0.302), 0.302)
    for s in SIDES:
        ground(p, s, -0.566)
        p.leg(s, (s * 0.128, ankle_y, ankle_z), (s * 0.049, -0.25 * d if not pike else 0, -1),
              rx(pitch))
    return f


@lru_cache(maxsize=2)
def contacts(rig, pike):
    """Fit a support-height curve to the skinned shins and rigid soles.

    As the ball rolls off the shins, the contact moves onto the shoes.
    Solve both surfaces against the same sphere, including the change in
    ankle pitch. Only the resulting joint and ball paths ship in a track.
    """
    skin = Skin(rig)
    sole = np.array([rz(math.degrees(SHOE_YAW)) @ Vector((x + a * math.cos(u), y + b * math.sin(u), z - 0.09))
                     for z, x, y, a, b in SHOE_PROFILE for u in np.arange(16) * math.pi / 8])
    shape = []
    for d in np.linspace(0, 1, 25):
        low, high = 0.51, 0.852
        for _ in range(11):
            height = (low + high) / 2
            f = rolling_pose(rig, float(d), pike, height)
            p = f.pose
            shoes = sole @ np.array(p.delta["foot1"]).T + np.array(p.head("foot1"))
            center = np.array(f.parts[0]["a"].position)
            points = np.concatenate((shoes, skin.posed(p)))
            if np.min(np.linalg.norm(points - center, axis=1)) < 0.302:
                low = height
            else:
                high = height
        shape.append((float(d), high))
    return shape


def ball_work(rig, t, *, pike=False):
    depth = stroke(t)
    return rolling_pose(rig, depth, pike, curve(contacts(rig, pike), depth))


add("ab wheel rollout", roll, az=63, el=16, frames=86)
add("barbell ab rollout", roll, bar=True, az=56, el=20, frames=88)
add("military plank", military, frames=112, az=49, el=24)
add("ball pike", ball_work, pike=True, az=66, el=14, frames=83)
add("stability ball knee tuck", ball_work, az=71, el=17)
