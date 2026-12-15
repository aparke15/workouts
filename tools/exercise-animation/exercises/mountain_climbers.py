"""Mountain climber: alternate knee drives under a steady straight-arm plank."""

from mathutils import Vector

from core_pose import TUCK, HighPlank
from pose import ease, rotation

NAME = "mountain climbers"
FRAMES = 32  # one brisk drive per side
ACTIVE = {"abs"}

HANDS = 0.25
FEET = 0.15
TRAVEL = 0.1  # tucked ankle behind the hip joint
CLEAR = 0.035  # toes skim the floor on the way through
PITCH = 1.5  # the trunk gives a little with each drive


def drive(phase):
    """0 planted, 1 with the knee under the chest. The foot lands before the other leaves."""
    if phase < 0.21:
        return ease(phase / 0.21)
    return 1 - ease((phase - 0.24) / 0.22)


def animate(rig):
    plank = HighPlank(rig, HANDS, FEET, hands_y=-0.5)
    for frame in range(1, FRAMES + 2):
        phase = (frame - 1) / FRAMES % 1
        working = -1 if phase < 0.5 else 1
        amount = drive(phase % 0.5)
        pose = plank.trunk(plank.incline - PITCH * amount)
        plank.arms(pose)
        plank.legs(pose, (-working,))
        hip = pose.head(f"thigh{working}")
        planted = plank.ankles[working]
        tucked = Vector((working * 0.11, hip.y + TRAVEL, planted.z + CLEAR))
        ankle = planted.lerp(tucked, amount)
        # Peel straight off the toes before travelling.
        ankle.z = planted.z + CLEAR * min(1, amount * 4) ** 0.5
        pose.leg(working, ankle, (working * 0.05, -0.25 * amount, -1 + 0.4 * amount),
                 rotation("X", 4 * amount) @ TUCK)
        pose.key(frame)
    return []
