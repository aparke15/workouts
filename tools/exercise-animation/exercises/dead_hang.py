"""Step off the side of a bench into a quiet, straight-arm hold."""

import math

from mathutils import Matrix, Vector

from grips import straight_hang
from pose import ease, lerp, rotation
from pulls import station

NAME = "dead hang"
FRAMES = 91
LOOP = False
ACTIVE = {"forearms"}

BENCH = -0.37  # clear of the left upright and the hanging shoe
PAD = 0.44


def animate(rig):
    for i in range(FRAMES):
        t = i / 20
        # Transfer weight to the hands, clear the pad, then lengthen into the hold.
        pose = straight_hang(rig, 0.75 * (1 - ease((t - 0.55) / 1.45)))
        for side in (-1, 1):
            hip = pose.head(f"thigh{side}")
            reach = 0.995 * (pose.length("thigh1", "shin1") + pose.length("shin1", "foot1"))
            ankle = Vector((side * 0.112, 0.014, 0))
            ankle.z = hip.z - math.sqrt(reach ** 2 - (ankle - hip).xy.length_squared)
            toes = 12
            if side == -1:
                extend = ease((t - 1.1) / 0.95)
                ankle.x = lerp(BENCH, ankle.x, ease((t - 0.45) / 0.75))
                raised = PAD + 0.09 + 0.075 * ease((t - 0.15) / 0.45)
                ankle.z = lerp(raised, ankle.z, extend)
                toes *= extend
            pose.leg(side, ankle, (0, -1, 0), rotation("X", toes) @ rotation("Z", -side * 9))
        pose.key(i + 1)
    return [*station(), ("bench", None, Matrix.Translation((BENCH, -0.042, 0)))]
