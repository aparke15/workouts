"""Pose and socket placement shared by the cable and dumbbell movements."""

import math

from mathutils import Matrix, Vector

from cables_props import SOCKET
from grips import bench_seat
from pose import Pose, align, lerp, rep, rotation, transform


def standing(rig, lean=0):
    pose = Pose(rig)
    pose.turn(rotation("X", lean))
    pose.hips((0, 0.038, 0.912))
    for side in (-1, 1):
        pose.leg(side, (side * 0.156, 0, 0.09), (side * 0.22, -1, 0))
    return pose


def station(y, height, base="cable-station"):
    return [(base, None, Matrix.Translation((0, y, 0))),
            ("cable-pulley", None, Matrix.Translation((0, y, height)))]


def bar(pose, center, direction, width, elbow):
    # A level bar swivels about X as the wrists turn. Both grips stay on its axis.
    for side in (-1, 1):
        grip = center + Vector((side * width / 2, 0, 0))
        palm = Vector(direction).cross(Vector((-1, 0, 0)))
        pose.hold(side, grip, direction, palm, (side * elbow[0], *elbow[1:]))
    return "cable-bar", "hand1", pose.placement("hand1", transform(Matrix.Identity(3), center))


def rope(pose, side, grip, direction, thumb, elbow, thumb_at_stop, wrist=None):
    # The thumb lies on the lateral (+/-X) end of the grip in the rest mesh.
    palm = Vector(direction).cross(Vector(thumb)) * side
    pose.hold(side, grip, direction, palm, elbow, wrist=wrist)
    axis = Vector((side if thumb_at_stop else -side, 0, 0))
    socket = pose.grip(side) - SOCKET * axis
    return ("rope-grip", f"hand{side}",
            transform(align((0, 0, 1), (0, 1, 0), axis, (0, 1, 0)), socket))


def raise_dumbbells(pose, degrees, elbow_bend):
    """Sweep laterally from vertical with a fixed forward bend in the elbows."""
    angle = math.radians(degrees)
    flex = math.radians(elbow_bend)
    for side in (-1, 1):
        arm = Vector((side * math.sin(angle), 0, -math.cos(angle)))
        forearm = arm * math.cos(flex) + Vector((0, -math.sin(flex), 0))
        palm = (-side * math.cos(angle), 0, -math.sin(angle))
        shoulder = pose.head(f"arm{side}")
        wrist = (shoulder + arm * pose.length("arm1", "forearm1")
                 + forearm * pose.length("forearm1", "hand1"))
        pose.hold(side, None, forearm, palm, (0, 1, 0), wrist=wrist)
    return [("dumbbell", f"hand{side}", Matrix.Translation(pose.grip(side))) for side in (-1, 1)]


def lateral_raise(rig, frames, *, seated=False, bodyweight=False):
    """Fixed soft elbows, hands just forward of the body and level at the top."""
    pose, furniture = bench_seat(rig) if seated else (standing(rig), [])
    for i in range(frames + 1):
        lift = rep(i / frames, bottom=0.44, rise=0.52)
        pose.elevate(5 * lift)
        angle = lerp(10 if seated else 6, 90, lift)
        weights = raise_dumbbells(pose, angle, 12 if bodyweight else 17)
        pose.key(i + 1)
    return furniture if bodyweight else furniture + weights
