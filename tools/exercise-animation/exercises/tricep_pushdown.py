"""A short pronated bar. Each wrist circles a fixed elbow beside the ribs."""

from mathutils import Vector

from cables import bar, standing, station
from pose import lerp, rep, rotation

NAME = "tricep pushdown"
VARIANT = "straight bar"
FRAMES = 68
ACTIVE = {"triceps"}


def animate(rig):
    equipment = station(-0.8, 1.99)
    for frame in range(1, FRAMES + 2):
        press = rep((frame - 1) / FRAMES, bottom=0.43, rise=0.51)
        pose = standing(rig, 10)
        upper = rotation("X", -8) @ Vector((0, 0, -pose.length("arm1", "forearm1")))
        elbow = pose.head("arm1") + upper
        direction = rotation("X", -lerp(119, 17.5, press)) @ Vector((0, 0, -1))
        wrist = elbow + direction * pose.length("forearm1", "hand1")
        hand = pose.hand_rotation(1, direction, direction.cross(Vector((-1, 0, 0))))
        grip = wrist + hand @ (pose.grip(1) - pose.rest("hand1"))
        handle = bar(pose, Vector((0, grip.y, grip.z)), direction, 2 * grip.x, upper)
        pose.key(frame)
        if frame == 1:
            equipment.append(handle)
    return equipment
