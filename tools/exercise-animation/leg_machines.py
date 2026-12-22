"""Seated machine kinematics in the chair frame. Rotations are in degrees."""

import math

from mathutils import Matrix, Vector

from leg_machines_props import GRIP_ANGLE, HANDLE, LEAN, LEVER, SEATED
from pose import Pose, align, lerp, rep, rotation, transform

FRAMES = 72


def sit(rig, height=SEATED, recline=0, short=False):
    chair = rotation("X", -recline)
    hips = Vector((0, 0, height))
    pose = Pose(rig)
    pose.turn(chair @ rotation("X", -LEAN))
    pose.hips(hips)
    grip = chair @ rotation("X", GRIP_ANGLE)
    for side in (-1, 1):
        center = hips + chair @ Vector((side * HANDLE.x, HANDLE.y, HANDLE.z))
        pose.hold(side, center, grip @ Vector((0, 0, -1)), (-side, 0, 0),
                  chair @ Vector((side * 0.38, 1, 0)))
    seat = transform(chair, hips)
    cushion = seat @ transform(rotation("X", 4), (0, 0.045, 0)) if short else seat
    return pose, [("leg-seat", None, seat), ("seat-pad", None, cushion)]


def seated(rig, short=False):
    pose, parts = sit(rig, short=short)
    # Level thighs. Remove the small sagittal knee offset in the rest pose.
    femur = pose.rest("shin1") - pose.rest("thigh1")
    level = rotation("X", math.degrees(math.atan2(femur.z, -femur.y)))
    for side in (-1, 1):
        pose.delta[f"thigh{side}"] = level
    parts.append(("leg-base", None, Matrix.Identity(4)))
    return pose, parts


def squeeze(frame):
    # Brief squeeze at full travel, then a longer, controlled eccentric.
    return rep((frame - 1) / FRAMES, start=0.03, bottom=0.42, rise=0.51, end=0.97)


def knee_pose(rig, curl, amount, single=False):
    # Retract the cushion for the backward sweep of the calves.
    pose, parts = seated(rig, short=curl)
    pivot = pose.head("shin1")
    pivot.x = 0
    mount = pivot + Vector((-0.268, 0.218, -0.099))
    parts.append(("leg-link", None, transform(rotation("X", -24.4), mount)))
    if curl:
        # A second arm locked to the opposite side of the seat holds the thighs down.
        lap = Vector((0, -0.245, SEATED + 0.143))
        arm = rotation("Z", 180) @ rotation("X", 157)
        parts.append(("knee-arm", None, transform(arm, lap + arm @ Vector((0, 0, LEVER)))))

    calf = pose.rest("foot1") - pose.rest("shin1")
    neutral = -math.degrees(math.atan2(calf.y, -calf.z))
    # Offset to the shin/calf surface plus the roller radius. The
    # arm's origin stays on the knee axis as it crosses the entire arc.
    offset = 0.097 if curl else -0.087
    pad_angle = math.degrees(math.asin(offset / LEVER))
    bend = lerp(8, 112, amount) if curl else lerp(92, 1, amount)
    swing = rotation("X", bend - 90)
    for side in (-1, 1):
        turn = rotation("X", 17) if single and side < 0 else swing
        pose.delta[f"shin{side}"] = turn @ rotation("X", neutral)
        pose.delta[f"foot{side}"] = turn
    lever = transform(swing @ rotation("X", pad_angle), pivot)
    parts.append(("knee-arm", "shin1", pose.placement("shin1", lever)))
    return pose, parts


def knee_machine(rig, curl):
    for frame in range(1, FRAMES + 2):
        pose, parts = knee_pose(rig, curl, squeeze(frame))
        if frame == 1:
            attachments = parts
        pose.key(frame)
    return attachments


def hip_machine(rig, outward):
    pose, parts = seated(rig, short=True)
    level = pose.delta["thigh1"]
    shins = {}
    for side in (-1, 1):
        calf = pose.rest(f"foot{side}") - pose.rest(f"shin{side}")
        # Centre each sole on the reversible footrest, ankle slightly behind knee.
        shins[side] = align(calf, (0, -1, 0), (0, 0.13, -1), (0, -1, 0))
    for frame in range(1, FRAMES + 2):
        width = squeeze(frame)
        for side in (-1, 1):
            # Rotate the whole bent leg around its own hip, keeping the
            # platform under the foot. Inner pad backs meet at zero yaw.
            yaw = rotation("Z", side * 36 * (width if outward else 1 - width))
            thigh = f"thigh{side}"
            pose.delta[thigh] = yaw @ level
            pose.delta[f"shin{side}"] = yaw @ shins[side]
            pose.delta[f"foot{side}"] = yaw
            if frame == 1:
                pad_side = side if outward else -side
                side_pad = yaw if pad_side == 1 else yaw @ rotation("Z", 180)
                pad = transform(side_pad, pose.head(f"shin{side}"))
                arm = transform(yaw, pose.head(thigh) + yaw @ Vector((0, -0.22, -0.55)))
                parts.append(("leg-link", thigh, pose.placement(thigh, arm)))
                parts.append(("hip-pad", thigh, pose.placement(thigh, pad)))
        pose.key(frame)
    return parts
