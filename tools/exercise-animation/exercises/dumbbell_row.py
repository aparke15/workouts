"""One-arm row with the opposite knee and knuckles braced on the flat bench.

Bench support: https://www.acefitness.org/resources/everyone/exercise-library/126/single-arm-row/
Elbow path: https://barbend.com/barbell-row/ (Dumbbell Row section)
"""

import math

from mathutils import Matrix, Vector

from pose import Pose, lerp, rep, rotation
from pulls import grasp, neutral_dumbbell

NAME = "dumbbell row"
VARIANT = "bench support"
FRAMES = 72
ACTIVE = {"upper back", "lats"}
WORKING_SIDE = 1

PAD = 0.44
BENCH = (-0.175, -0.235, 0)
# Bottom of the closed knuckles, measured from the grip at this wrist angle.
BRACE = (-0.218, -0.478, PAD + 0.0507)
HIPS = (0, 0.125, 0.879)


def support(pose):
    # The shin rests lengthwise on the pad and the shoe hangs over its end.
    hip = pose.head("thigh-1")
    knee = Vector((-0.144, 0, PAD + 0.0615))
    knee.y = hip.y - math.sqrt(pose.length("thigh-1", "shin-1") ** 2
                               - (knee.x - hip.x) ** 2 - (knee.z - hip.z) ** 2)
    shin = Vector((0, 1, 0.06)).normalized() * pose.length("shin-1", "foot-1")
    pose.leg(-1, knee + shin, knee - hip, rotation("X", 83))
    pose.leg(1, (0.295, 0.24, 0.09), (0.45, -1, 0), rotation("Z", 8))
    grasp(pose, -1, BRACE, rotation("X", -14) @ rotation("Z", 90), (-0.24, 1, 0))


def animate(rig):
    for i in range(FRAMES + 1):
        lift = rep(i / FRAMES, start=0.04, bottom=0.41, rise=0.52, end=0.94)
        pose = Pose(rig)
        # Reach down and draw back on the rowing side only. The brace stays put.
        pose.bend("scapula1", rotation("Z", lerp(-5, 6, lift)))
        pose.turn(rotation("X", 62))
        pose.hips(HIPS)
        pose.bend("spine", rotation("X", -1.25 * lift))
        support(pose)
        # Lead back with the elbow. The forearm and bell hang in line below
        # it, the upper arm passing close by the ribs without opening the hips.
        upper = rotation("X", 4 + 103 * lift) @ rotation("Y", -8)
        lower = rotation("X", -6 + 4 * lift - 8 * math.sin(math.pi * lift)) @ rotation("Y", -4)
        bell = neutral_dumbbell(pose, 1, upper, lower)
        pose.key(i + 1)
    return [("bench", None, Matrix.Translation(BENCH)), bell]
