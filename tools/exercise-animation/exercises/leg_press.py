"""45 degree linear leg press. Both soles stay flat on one rigid sled."""

import math

from mathutils import Matrix, Vector

from leg_machines import FRAMES, sit
from leg_machines_props import CANT, GUIDE, PRESS, RAIL, STANCE
from pose import lerp, rep, rotation, transform

NAME = "leg press"
VARIANT = "45° sled"
ACTIVE = {"quads", "glutes"}

SHOE = GUIDE @ rotation("X", CANT)


def animate(rig):
    pose, parts = sit(rig, PRESS, recline=38)
    for side in (-1, 1):
        parts.append(("press-frame", None, Matrix.Translation((side * RAIL, 0, 0))))
    femur = pose.length("thigh1", "shin1")
    tibia = pose.length("shin1", "foot1")
    lateral = STANCE - pose.head("thigh1").x
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.035, bottom=0.49, rise=0.54, end=0.95)
        # Easing the knee angle slows the sled near extension. The law of
        # cosines gives hip-to-ankle reach, including the lateral stance.
        bend = math.radians(lerp(14, 100, depth))
        travel = math.sqrt(femur**2 + tibia**2 + 2 * femur * tibia * math.cos(bend) - lateral**2)
        center = Vector((0, 0, PRESS)) + GUIDE @ Vector((0, 0, -travel))
        for side in (-1, 1):
            ankle = center + Vector((side * STANCE, 0, 0))
            pose.leg(side, ankle, (side * 0.25, 1, 1), SHOE)
        if frame == 1:
            parts.append(("press-sled", "foot1", pose.placement("foot1", transform(SHOE, center))))
        pose.key(frame)
    return parts
