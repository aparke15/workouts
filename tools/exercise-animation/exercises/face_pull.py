"""Split the rope toward the ears, rotating the forearms back as the hands rise."""

import math

from mathutils import Vector

from cables import rope, standing, station
from pose import lerp, rep, rotation

NAME = "face pull"
VARIANT = "cable rope"
ACTIVE = {"rear delts", "upper back"}
FRAMES = 76


def animate(rig):
    equipment = station(-1.21, 1.735)
    for frame in range(1, FRAMES + 2):
        pull = rep((frame - 1) / FRAMES, bottom=0.44, rise=0.52)
        pose = standing(rig)
        sweep = math.radians(lerp(-4, 50, pull))
        upper = pose.length("arm1", "forearm1")
        lower = pose.length("forearm1", "hand1")
        drop = 0.021 + 0.074 * math.sin(math.pi * pull)
        span = math.sqrt(upper ** 2 - drop ** 2)
        for side in (-1, 1):
            # The shoulder blades draw together as the forearms rotate up.
            pose.bend(f"scapula{side}", rotation("Z", side * lerp(-4, 10, pull)))
            arm = Vector((side * span * math.sin(sweep), -span * math.cos(sweep), -drop))
            # At the finish the knuckles travel slightly behind the elbows.
            direction = Vector((-side * lerp(0.28, 0.46, pull), lerp(-0.96, 0.13, pull),
                                lerp(0.07, 0.88, pull))).normalized()
            elbow = pose.head(f"arm{side}") + arm
            thumb = Vector((0, 1, 1 - 0.9 * pull))
            handle = rope(pose, side, None, direction, thumb, arm, thumb_at_stop=True,
                          wrist=elbow + direction * lower)
            if frame == 1:
                equipment.append(handle)
        pose.key(frame)
    return equipment
