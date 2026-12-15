"""Front squat with arms crossed, bar on the front delts and both elbows high."""

from mathutils import Vector

from pose import lerp, rep, rotation, transform
from squats_pose import SIDES, STANDING, squat, trunk_point

NAME = "front squat"
VARIANT = "arms crossed"
FRAMES = 72
ACTIVE = {"quads", "glutes"}

BAR = Vector((0, -0.105, 1.58))  # trunk frame, above the front delts and below the chin
LOAD = 50  # kg
BOTTOM = 0.465


def animate(rig):
    def arms(pose):
        trunk = pose.delta["spine"]
        pose.bend("head", rotation("X", -5))
        for side in SIDES:
            # Bring both shoulders forward under the bar in the trunk's frame.
            blade = rotation("Z", -side * 20) @ rotation("Y", side * lerp(3.5, 10, depth))
            pose.bend(f"scapula{side}", trunk @ blade @ trunk.transposed())
            # Stack the wrists and lift the elbows relative to the trunk
            # as it inclines, keeping them just above the bar throughout.
            if side < 0:
                rise, slope, lift = 0.05, 0.2, lerp(0.25, 0.95, depth)
            else:
                rise, slope, lift = 0.11, -0.15, lerp(0.1, 0.85, depth)
            grip = trunk_point(pose, BAR + Vector((-side * 0.075, -0.045, rise)))
            pose.hold(side, grip, trunk @ Vector((-side * 0.85, 0.9, slope)),
                      trunk @ Vector((0, 0, -1)), trunk @ Vector((side * 0.6, -1, lift)))

    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.05, bottom=0.46, rise=0.53, end=0.93)
        pose = squat(rig, lerp(STANDING, BOTTOM, depth), lerp(1, 24, depth), arms, stance=0.21, toe_out=15,
                     loads=lambda pose: [(LOAD, trunk_point(pose, BAR))])
        pose.key(frame)
        if attachments is None:
            # The shoulders carry the bar. The hands only keep it there.
            bar = transform(pose.delta["spine"], trunk_point(pose, BAR))
            attachments = [("barbell", "spine", pose.placement("spine", bar))]
    return attachments
