"""Barbell skull crusher: upper arms fixed just past vertical while the forearms fold behind the head."""

import math

from mathutils import Matrix, Vector

from pose import lerp, rep, transform
from presses_pose import mirrored, supine

NAME = "skull crusher"
VARIANT = "barbell"
FRAMES = 72
ACTIVE = {"triceps"}

TILT = 13  # upper arms toward the head from vertical, the same in every frame
BEND = (10, 110)  # elbow flexion at the top (inside the solver's straight-arm limit) and bottom


def toward_head(degrees):
    a = math.radians(degrees)
    return Vector((0, math.sin(a), math.cos(a)))


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.05, bottom=0.48, rise=0.54, end=0.92)
        pose = supine(rig)
        elbow = pose.head("arm1") + toward_head(TILT) * pose.length("arm1", "forearm1")
        fold = TILT + lerp(*BEND, depth)
        along = toward_head(fold)
        palm = toward_head(fold - 90)
        wrist = elbow + along * pose.length("forearm1", "hand1")
        for side in (-1, 1):
            pose.hold(side, None, along, palm, (0, -1, 0.3), wrist=mirrored(side, wrist))
        bar = pose.point("hand1", pose.grip(1))
        bar.x = 0
        pose.key(frame)
        if attachments is None:
            attachments = [("bench", None, Matrix.Identity(4)),
                           ("barbell", "hand1", pose.placement("hand1", transform(Matrix.Identity(3), bar)))]
    return attachments
