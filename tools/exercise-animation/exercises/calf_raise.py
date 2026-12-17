"""Standing calf raise with two dumbbells, rolling over a raised forefoot support."""

import math

from mathutils import Matrix, Vector

from hips_props import AXLE, CROWN
from pose import Pose, lerp, rep, rotation, transform

NAME = "calf raise"
VARIANT = "dumbbells"
FRAMES = 72
ACTIVE = {"calves"}


def animate(rig):
    attachments = [("calf-block", None, Matrix.Identity(4))]
    for frame in range(1, FRAMES + 2):
        lift = rep((frame - 1) / FRAMES, start=0.08, bottom=0.41, rise=0.53, end=0.94)
        angle = lerp(-13, 30, lift)
        shoe = rotation("X", angle)
        # Match sole travel to arc length. The support moves from the ball
        # toward the toes as the heel rises, without sliding along the rubber.
        contact = Vector((0, 0, AXLE)) + shoe @ Vector((0, 0, CROWN))
        sole = Vector((0, -0.135 - CROWN * math.radians(angle), -0.09))
        ankle = contact - shoe @ sole
        pose = Pose(rig)
        # Balance over the block as the ankle moves forward. The knees stay long.
        pose.turn(rotation("X", lerp(7, 5.75, lift)))
        pose.bend("head", rotation("X", -5))
        pose.place("shin1", pose.rest("foot1"), (0.128, ankle.y, ankle.z))
        for side in (-1, 1):
            pose.delta[f"foot{side}"] = shoe
            joint = f"hand{side}"
            grip = pose.head(f"arm{side}") + Vector((side * 0.093, 0, -0.672))
            pose.hold(side, grip, (0, 0, -1), (-side, 0, 0), (side * 0.2, 1, 0))
            if frame == 1:
                bell = transform(rotation("Z", 90), grip)
                attachments.append(("dumbbell", joint, pose.placement(joint, bell)))
        pose.key(frame)
    return attachments
