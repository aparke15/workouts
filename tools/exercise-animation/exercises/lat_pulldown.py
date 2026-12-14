"""Seated lat pulldown: a straight bar on a vertical cable, from overhead to the upper chest."""

import math

from mathutils import Matrix, Vector

from pose import Pose, lerp, rep, rotation, transform

NAME = "lat pulldown"
FRAMES = 72
ACTIVE = {"lats"}

LEAN = 10  # degrees back from vertical, held through the rep
HIPS = Vector((0, 0.03, 0.585))  # hip joints just above the 0.48 m seat
GRIP = 0.42
BAR_Y = -0.03  # the cable hangs in front of the upper chest
CHEST = 1.08  # bar height at the bottom, level with the upper chest


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.05, bottom=0.42, rise=0.5, end=0.92)
        pose = Pose(rig)
        pose.turn(rotation("X", -LEAN))
        pose.hips(HIPS)
        for side in (-1, 1):
            # Thighs forward under the rollers, feet flat ahead of the knees.
            pose.leg(side, (side * 0.15, -0.43, 0.09), (side * 0.2, -0.6, 1), rotation("Z", side * 8))
        shoulder = pose.head("arm1")
        reach = (pose.length("arm1", "forearm1") + pose.length("forearm1", "hand1")) * 0.972
        top = shoulder.z + math.sqrt(reach ** 2 - (GRIP - shoulder.x) ** 2 - (shoulder.y - BAR_Y) ** 2) + 0.085
        bar = Vector((0, BAR_Y, lerp(top, CHEST, depth)))
        for side in (-1, 1):
            pose.hold(side, bar + Vector((side * GRIP, 0, 0)), (0, 0, 1), (0, -1, 0),
                      (side, 0.45, -0.35))
        pose.key(frame)
        if attachments is None:
            attachments = [("pulldown-seat", None, Matrix.Identity(4)),
                           ("lat-bar", "hand1", pose.placement("hand1", transform(Matrix.Identity(3), bar)))]
    return attachments
