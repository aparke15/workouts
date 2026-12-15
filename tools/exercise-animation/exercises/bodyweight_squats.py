"""Air squat: no load, arms reaching forward as a counterbalance."""

import math

from mathutils import Vector

from pose import lerp, rep
from squats_pose import SIDES, STANDING, squat

NAME = "bodyweight squats"
FRAMES = 52  # a brisk but controlled 2.6 s rep
ACTIVE = {"quads", "glutes"}

BOTTOM = 0.455


def animate(rig):
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.04, bottom=0.46, rise=0.52, end=0.94)

        def arms(pose):
            raised = math.radians(lerp(62, 90, depth))
            for side in SIDES:
                direction = Vector((-side * 0.09, -math.sin(raised), -math.cos(raised))).normalized()
                pose.hold(side, None, direction, (-side, 0, 0), (side * 0.6, 0.1, -1),
                          wrist=pose.head(f"arm{side}") + direction * 0.585)

        pose = squat(rig, lerp(STANDING, BOTTOM, depth), lerp(3, 37, depth), arms, stance=0.205, toe_out=14)
        pose.key(frame)
    return []
