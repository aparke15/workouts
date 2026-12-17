"""Overhand bent-over row from above mid-foot to the lower ribs.

Elbow path reference: https://www.onepeloton.com/blog/bent-over-barbell-row
"""

import math

from mathutils import Matrix, Vector

from pose import Pose, lerp, rep, rotation, transform
from pulls import grasp, reach

NAME = "barbell row"
FRAMES = 72
ACTIVE = {"upper back", "lats"}

GRIP = 0.285
HINGE = 61


def animate(rig):
    attachments = None
    for i in range(FRAMES + 1):
        lift = rep(i / FRAMES, start=0.04, bottom=0.4, rise=0.51, end=0.94)
        pose = Pose(rig)
        for side in (-1, 1):
            pose.bend(f"scapula{side}", rotation("Z", side * lerp(-4, 7, lift)))
        pose.turn(rotation("X", HINGE))
        pose.hips((0, 0.305, 0.82))
        # The hip hinge is fixed. Open the upper chest slightly into the squeeze.
        pose.bend("spine", rotation("X", -2 * lift))
        for side in (-1, 1):
            pose.leg(side, (side * 0.135, 0, 0.09), (side * 0.18, -1, 0))

        hand = rotation("X", 2 - 25 * lift - 13 * math.sin(math.pi * lift)) @ rotation("Z", 180)
        offset = hand @ (pose.grip(1) - pose.rest("hand1"))
        shoulder = pose.head("arm1")
        wrist = Vector((GRIP, -0.09, 0)) - offset
        drop = (reach(pose) ** 2 - (wrist.x - shoulder.x) ** 2 - (wrist.y - shoulder.y) ** 2) ** 0.5
        bottom = Vector((0, -0.09, shoulder.z - drop + offset.z))
        top = pose.point("spine", (0, -0.133, 1.25))
        bar = bottom.lerp(top, lift)
        for side in (-1, 1):
            grasp(pose, side, bar + Vector((side * GRIP, 0, 0)), hand, (side * 0.43, 1, 0.25))
        pose.key(i + 1)
        if attachments is None:
            world = transform(Matrix.Identity(3), bar)
            attachments = [("barbell", "hand1", pose.placement("hand1", world))]
    return attachments
