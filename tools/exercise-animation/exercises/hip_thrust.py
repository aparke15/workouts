"""Padded barbell hip thrust. The shoulder blades pivot over the edge of a flat bench."""

import math

from mathutils import Vector

from hips_props import FOAM_RADIUS
from pose import IDENTITY, Pose, lerp, rep, rotation, transform

NAME = "hip thrust"
VARIANT = "barbell"
FRAMES = 72
ACTIVE = {"glutes"}

# The flat top begins 14 mm behind the front of the chamfered bench pad.
EDGE = Vector((0, 0.014, 0.44))
BACK = Vector((0, 0.127, 1.39))
GRIP = 0.295


def animate(rig):
    for frame in range(1, FRAMES + 2):
        lift = rep((frame - 1) / FRAMES, start=0.045, bottom=0.405, rise=0.54, end=0.96)
        pose = Pose(rig)
        angle = lerp(-44, -83.5, lift)
        pose.turn(rotation("X", angle))
        pose.place("spine", BACK, EDGE)
        pose.bend("head", rotation("X", lerp(17, 39, lift)))
        for side in (-1, 1):
            pose.leg(side, (side * 0.16, -0.868, 0.09), (side * 0.14, -0.4, 1))

        # Seat the roller in the crease, tangent to both the thigh and
        # the abdomen. It rolls farther from the joint as the hip folds.
        hip = pose.head("thigh1")
        thigh = pose.head("shin1") - hip
        fold = math.atan2(thigh.z, -thigh.y) + math.radians(angle + 90)
        radius = (0.106 + FOAM_RADIUS) / math.cos(fold / 2)
        normal = rotation("X", angle + 90 - math.degrees(fold / 2)) @ Vector((0, 0, 1))
        bar = Vector((0, hip.y, hip.z)) + radius * normal
        for side in (-1, 1):
            grip = bar + Vector((side * GRIP, 0, 0))
            pose.hold(side, grip, (0, -1, -0.2), (0, 0, -1), (side, 0.25, -0.2))
        pose.key(frame)
        if frame == 1:
            held = pose.placement("hand1", transform(IDENTITY, bar))
    return [("bench", None, transform(rotation("Z", 90), (0, 0.14, 0))),
            ("barbell", "hand1", held), ("foam-roller", "hand1", held)]
