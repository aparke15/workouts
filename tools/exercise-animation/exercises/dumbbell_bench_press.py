"""Flat dumbbell bench press: bells from beside the chest to a close lockout over the shoulders."""

import math

from mathutils import Matrix, Vector

from pose import rep, transform
from presses_pose import mirrored, overhead, press, supine

NAME = "dumbbell bench press"
FRAMES = 72
ACTIVE = {"chest"}

TUCK = 50  # upper arm away from the trunk at the bottom, seen from above
DIP = 27  # upper arm below horizontal, bringing the bells level with the chest
TOP = 0.205  # half the distance between the grips, leaving the bells apart


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.04, bottom=0.46, rise=0.53, end=0.9)
        pose = supine(rig)
        shoulder = pose.head("arm1")
        tuck, dip = math.radians(TUCK), math.radians(DIP)
        down = Vector((math.sin(tuck) * math.cos(dip), -math.cos(tuck) * math.cos(dip), -math.sin(dip)))
        top = Vector((TOP, shoulder.y - 0.03, 0))
        top.z = overhead(pose, top.x, top.y)
        grip, arm = press(pose, down, top, depth)
        placed = []
        for side in (-1, 1):
            point = mirrored(side, grip)
            pose.hold(side, point, (0, 0, 1), (0, -1, 0), mirrored(side, arm))
            placed.append((side, transform(Matrix.Identity(3), point)))
        pose.key(frame)
        if attachments is None:
            attachments = [("bench", None, Matrix.Identity(4))]
            attachments += [("dumbbell", f"hand{side}", pose.placement(f"hand{side}", world))
                            for side, world in placed]
    return attachments
