"""Two hands under one dumbbell head, elbows high and slightly forward."""

import math

from mathutils import Vector

from cables import standing
from pose import lerp, rep, rotation, transform

NAME = "overhead tricep extension"
VARIANT = "dumbbell"
ACTIVE = {"triceps"}
FRAMES = 76


def animate(rig):
    for frame in range(1, FRAMES + 2):
        press = rep((frame - 1) / FRAMES, bottom=0.43, rise=0.51)
        pose = standing(rig)
        # The elbow and the lateral offset of each grip are fixed. The fists
        # and bell describe one arc about the common elbow axis.
        sweep = rotation("X", -lerp(106, 0, press))
        # Let the load hang slightly below the forearm behind the head.
        shaft = rotation("X", -lerp(82, 0, press))
        upper = pose.length("arm1", "forearm1")
        lower = pose.length("forearm1", "hand1")
        for side in (-1, 1):
            arm = Vector((-side * 0.026, -0.031, math.sqrt(upper ** 2 - 0.026 ** 2 - 0.031 ** 2)))
            elbow = pose.head(f"arm{side}") + arm
            reach = Vector((-side * 0.39, 0, 0.921)).normalized()
            direction = shaft @ reach
            wrist = elbow + sweep @ reach * lower
            pose.hold(side, None, direction, (-side, 0, 0), arm, wrist=wrist)
        pose.key(frame)
        if frame == 1:
            grip = pose.point("hand1", pose.grip(1))
            grip.x = 0
            # The closed fingers meet the underside of the upper plate.
            bell = transform(shaft @ rotation("Y", -90), grip - shaft @ Vector((0, 0, 0.037)))
            attachment = ("dumbbell", "hand1", pose.placement("hand1", bell))
    return [attachment]
