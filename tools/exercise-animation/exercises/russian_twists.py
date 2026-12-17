"""Russian twist: a seated lean with the heels down, turning the ribs over a steady pelvis."""

import math

from mathutils import Vector

from core_pose import settle
from pose import Pose, about, rotation

NAME = "russian twists"
VARIANT = "heels down"
FRAMES = 72  # one controlled turn to each side
ACTIVE = {"abs", "obliques"}

LEAN = 42  # trunk back from vertical
TURN = 42  # rib cage turn over the pelvis
ANKLES = -0.56  # ahead of the hips, for knees bent near a right angle
FEET = 0.13
TOES_UP = 12
HEEL = Vector((0.128, 0.08, 0))  # rest point on the back of the sole
CHEST = Vector((0, -0.4, 1.23))  # the fists ahead of the breastbone, rest-pose trunk frame
HIP = Vector((0.072, -0.34, 1.036))  # and beside the hip, at the end of a turn to the left
FISTS = 0.056  # each grip centre from the middle of the joined fists


def swing(phase):
    """A sine held a little longer at each end, for the pause beside the hip."""
    value = math.sin(math.tau * phase)
    return math.sin(math.pi / 2 * value)


def animate(rig):
    rest = Pose(rig)
    foot = rotation("X", -TOES_UP)
    for frame in range(1, FRAMES + 2):
        side_turn = swing((frame - 1) / FRAMES)
        pose = Pose(rig)
        pose.turn(rotation("X", -LEAN))
        pose.hips((0, 0, 0.15))
        axis = pose.delta["spine"] @ Vector((0, 0, 1))
        pose.bend("spine", about(axis, TURN * side_turn))
        for _ in range(3):  # the folded hips and the seat height settle together
            for side in (-1, 1):
                heel = Vector((side * HEEL.x, HEEL.y, HEEL.z)) - rest.rest(f"foot{side}")
                ankle = Vector((side * FEET, ANKLES, -(foot @ heel).z))
                pose.leg(side, ankle, (side * 0.08, -0.2, 1), foot)
            settle(pose, ("pelvis", "thigh-1", "thigh1"))
        trunk = pose.delta["spine"]
        centre = pose.point("spine", CHEST.lerp(Vector((math.copysign(HIP.x, side_turn), *HIP.yz)), side_turn ** 2))
        for side in (-1, 1):
            grip = centre + trunk @ Vector((side * FISTS, 0, 0))
            pose.hold(side, grip, trunk @ Vector((-side * 0.25, -1, -0.15)), trunk @ Vector((-side, -0.25, 0)),
                      trunk @ Vector((side * 0.7, 0.2, -1)))
        pose.key(frame)
    return []
