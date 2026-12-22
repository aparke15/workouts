"""Two hands under one dumbbell head, elbows high and slightly forward."""

import math

from mathutils import Vector

from cables import standing
from grips import arm_arc
from pose import REST_PALM, align, lerp, rep, rotation, transform

NAME = "overhead tricep extension"
VARIANT = "dumbbell"
ACTIVE = {"triceps"}
FRAMES = 76


def animate(rig):
    for frame in range(1, FRAMES + 2):
        press = rep((frame - 1) / FRAMES, bottom=0.43, rise=0.51)
        pose = standing(rig)
        pose.elevate(18)
        # The elbow and the lateral offset of each grip are fixed. The fists
        # and bell describe one arc about the common elbow axis.
        sweep = rotation("X", -lerp(106, 0, press))
        # Let the load hang slightly below the forearm behind the head.
        shaft = rotation("X", -lerp(82, 0, press))
        upper = pose.length("arm1", "forearm1")
        for side in (-1, 1):
            arm = Vector((side * 0.21 - pose.head(f"arm{side}").x, -0.031, 0))
            arm.z = math.sqrt(upper ** 2 - arm.length_squared)
            reach = Vector((-side * 0.39, 0, 0.921)).normalized()
            # Solving the elbow from the changing wrist direction would
            # roll the triceps at lockout. Keep the whole upper arm fixed.
            shoulder = align((0, 0, -1), REST_PALM, arm, (-side * 2, 1, 0))
            forearm = align((0, 0, -1), REST_PALM, reach, (-side, 0, 0))
            hand = pose.hand_rotation(side, shaft @ reach, (-side, 0, 0))
            arm_arc(pose, side, shoulder, sweep @ forearm, hand)
        pose.key(frame)
        if frame == 1:
            grip = pose.point("hand1", pose.grip(1))
            grip.x = 0
            # The closed fingers meet the underside of the upper plate.
            bell = transform(shaft @ rotation("Y", -90), grip - shaft @ Vector((0, 0, 0.037)))
            attachment = ("dumbbell", "hand1", pose.placement("hand1", bell))
    return [attachment]
