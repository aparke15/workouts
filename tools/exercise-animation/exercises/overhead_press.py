"""Standing barbell overhead press: past the face, then stacked over the mid-foot."""

from mathutils import Matrix, Vector

from pose import Pose, ease, lerp, rep, rotation, transform
from presses_pose import overhead

NAME = "overhead press"
VARIANT = "barbell"
FRAMES = 72
ACTIVE = {"front delts", "side delts"}

STANCE = 0.13
GRIP = 0.37
RACK = Vector((0, -0.105, 1.562))  # bar across the front shoulders, below the chin
TOP_Y = -0.03  # over the shoulders and mid-foot
LEAN = 4  # trunk back of vertical while the bar passes the face


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.02, bottom=0.48, rise=0.52, end=0.98)
        # The bar drifts back only once it has cleared the forehead, and the
        # head makes room for it on the way up and the way down.
        clear = ease((depth - 0.1) / 0.5)
        pose = Pose(rig)
        pose.turn(rotation("X", -LEAN * clear))
        pose.bend("head", rotation("X", lerp(3, -13, clear)))
        pose.elevate(11 * (1 - depth))
        pose.hips((0, -0.015 * clear, 0.918))
        for side in (-1, 1):
            pose.leg(side, (side * STANCE, 0, 0.09), (side * 0.15, -1, 0), rotation("Z", side * 4))
        top = overhead(pose, GRIP, TOP_Y)
        bar = Vector((0, lerp(TOP_Y, RACK.y, clear), lerp(top, RACK.z, depth)))
        for side in (-1, 1):
            # Wrists stay stacked, with a slight set back under the bar at the shoulders.
            pose.hold(side, bar + Vector((side * GRIP, 0, 0)), (0, 0.28 * depth, 1), (0, -1, 0),
                      (side * 0.7, -0.75, -0.8))
        pose.key(frame)
        if attachments is None:
            attachments = [("barbell", "hand1", pose.placement("hand1", transform(Matrix.Identity(3), bar)))]
    return attachments
