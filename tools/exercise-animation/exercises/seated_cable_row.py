"""Low pulley, feet braced, a brief squeeze at the lower ribs."""

from mathutils import Matrix, Vector

from cables import bar, station
from cables_props import ANKLE, LOW, SOLE
from pose import Pose, lerp, rep, rotation

NAME = "seated cable row"
VARIANT = "straight bar"
ACTIVE = {"upper back", "lats"}
FRAMES = 76
PULLEY = -1.03


def animate(rig):
    equipment = station(PULLEY, LOW, "row-platform")
    equipment.append(("bench", None, Matrix.Translation((0, 0.28, 0))))
    for frame in range(1, FRAMES + 2):
        pull = rep((frame - 1) / FRAMES, bottom=0.42, rise=0.54)
        pose = Pose(rig)
        # Reach from the shoulder blades and draw them back before solving
        # the two arms to the bar. The seat and foot contacts stay fixed.
        for side in (-1, 1):
            pose.bend(f"scapula{side}", rotation("Z", side * lerp(-4, 13, pull)))
        pose.hips((0, 0, 0.583))  # seated skin meets the 440 mm pad
        # Small reach through the upper trunk. Hips stay seated over the pad.
        pose.bend("spine", rotation("X", lerp(4, -2, pull)))
        for side in (-1, 1):
            ankle = (side * ANKLE.x, PULLEY + ANKLE.y, ANKLE.z)
            pose.leg(side, ankle, (side * 0.14, 0, 1), SOLE)
        center = Vector((0, lerp(-0.685, -0.21, pull), 0.89))
        direction = (0, -1, lerp(-0.26, 0.16, pull))
        handle = bar(pose, center, direction, 0.44, (0.1, 0, -1))
        pose.key(frame)
        if frame == 1:
            equipment.append(handle)
    return equipment
