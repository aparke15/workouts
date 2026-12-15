"""Contacts and cadence shared by the conditioning exercises. Blender metres, forward -Y."""

import math

from mathutils import Vector

from pose import IDENTITY, Pose, periodic, rotation, transform

SIDES = (-1, 1)
TOE_OUT = math.degrees(0.16)  # baked into the rigid trainers
# The toe of the flat sole, measured from the ankle before the baked toe-out.
TOE = Vector((0, -0.193, -0.09))


def cycle(rig, frames, movement):
    """Key both ends and bind any carried equipment on the first sample."""
    for i in range(frames + 1):
        pose = Pose(rig)
        props = movement(pose, i / frames)
        pose.key(i + 1)
        if i == 0:
            attachments = [(prop, joint, pose.placement(joint, world) if joint else world)
                           for prop, joint, world in props]
    return attachments


def fixed(prop):
    return prop, None, transform(IDENTITY, (0, 0, 0))


def opposite(t, side):
    return (t + (0.5 if side < 0 else 0)) % 1


def stride_curve(keys, frames, t):
    return periodic([(i / frames, value) for i, value in keys], t)


def shoe(side, pitch=0, yaw=0):
    return rotation("Z", side * yaw) @ rotation("X", pitch) @ rotation("Z", -side * TOE_OUT)


def step(pose, side, x, y, height, pitch, yaw=0):
    """Roll about a fixed forefoot. x/y are the flat ankle station."""
    turn = rotation("Z", side * yaw)
    ankle = Vector((side * x, y, height)) + turn @ (Vector((0, TOE.y, 0)) - rotation("X", pitch) @ TOE)
    pose.leg(side, ankle, turn @ Vector((0, -1, 0)), shoe(side, pitch, yaw))


def pump(pose, side, swing):
    """A relaxed 90-degree elbow with a thumb-up fist. Positive swing travels forward."""
    upper = rotation("X", -swing)
    lower = upper @ rotation("X", -88)
    pose.delta[f"arm{side}"] = upper
    pose.delta[f"forearm{side}"] = lower @ rotation("Z", -side * 39)
    pose.delta[f"hand{side}"] = lower @ rotation("Z", -side * 82)


def stride(pose, phase, lean, height):
    """Counter-rotation and a small weight shift onto the stance leg."""
    pose.turn(rotation("X", lean))
    pose.bend("spine", rotation("Z", 6 * math.cos(math.tau * phase)))
    pose.delta["head"] = rotation("X", lean * 0.2)
    pose.hips((0.018 * math.sin(math.tau * phase), 0, height))
