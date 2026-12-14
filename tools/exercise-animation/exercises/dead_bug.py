"""Dead bug: supine, reach one arm overhead while the opposite leg lowers, then switch."""

import math

from mathutils import Vector

from pose import Pose, ease, rotation

NAME = "dead bug"
FRAMES = 96  # two slow reps, one per side
ACTIVE = {"abs"}

SUPINE = rotation("X", -90)  # chest up, head toward +Y
PELVIS = Vector((0, -0.3, 0.142))  # bone line above the floor, back flat
OVERHEAD = 76  # arm angle from vertical toward the head, hovering above the floor
HIP = 74  # thigh angle from vertical toward the feet at full extension
KNEE = 90  # knee flexion in the start position


def extension(phase):
    """0 at the start position, 1 with the limbs long, for one side's half of the cycle."""
    if phase < 0.25:
        return ease(phase / 0.21)
    return 1 - ease((phase - 0.29) / 0.19)


def animate(rig):
    for frame in range(1, FRAMES + 2):
        phase = (frame - 1) / FRAMES
        pose = Pose(rig)
        pose.turn(SUPINE)
        pose.root = PELVIS.copy()
        thigh = pose.length("thigh1", "shin1")
        shin = pose.length("shin1", "foot1")
        arm = (pose.length("arm1", "forearm1") + pose.length("forearm1", "hand1")) * 0.97
        for side in (-1, 1):
            # The right arm works with the left leg, then the reverse.
            own = phase % 0.5 if (phase < 0.5) == (side == 1) else None
            reach = extension(own) if own is not None else 0
            other = phase % 0.5 if (phase < 0.5) != (side == 1) else None
            stretch = extension(other) if other is not None else 0
            angle = math.radians(OVERHEAD * reach)
            shoulder = pose.head(f"arm{side}")
            direction = Vector((0, math.sin(angle), math.cos(angle)))
            pose.hold(side, None, direction, (-side, 0, 0), (side * 0.3, -math.cos(angle), math.sin(angle)),
                      wrist=shoulder + direction * arm)
            hip_angle = math.radians(HIP * stretch)
            knee = math.radians(KNEE * (1 - stretch))
            hip = pose.head(f"thigh{side}")
            ankle = (hip + Vector((side * 0.02, -math.sin(hip_angle), math.cos(hip_angle))) * thigh * 0.999
                     + Vector((0, -math.sin(hip_angle + knee), math.cos(hip_angle + knee))) * shin * 0.999)
            pose.leg(side, ankle, (0, -math.sin(hip_angle) * 0.3, 1), None)
        pose.key(frame)
    return []
