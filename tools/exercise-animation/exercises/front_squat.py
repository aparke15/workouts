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


def arms(pose, depth):
    trunk = pose.delta["spine"]
    pose.bend("head", rotation("X", -5))
    for side in SIDES:
        # The elbows rise relative to the trunk as it leans forward.
        # Lower the shoulder joints along that arc to keep both front
        # delts tangent to the shaft. The upper wrist needs a little
        # more room than the one crossing underneath it.
        drop = 2.35 + 8.9 * depth + 4 * depth ** 2 + side * lerp(0.65, 0.95, depth)
        blade = rotation("Z", -side * 20) @ rotation("Y", side * drop)
        pose.bend(f"scapula{side}", trunk @ blade @ trunk.transposed())
        # Turn the two closed hands against the bar from different
        # angles so both touch it without the forearms intersecting.
        if side < 0:
            offset = (0.098, -0.055, 0.017)
            direction, palm = (0.85, 0.57, 0.18), (-1.5, 0, -1)
            lift = lerp(0.25, 1.075, depth)
        else:
            offset = (-0.08, -0.037, 0.063)
            direction, palm = (-0.85, 0.84, -0.41), (-0.7, 0, -1)
            lift = lerp(0.12, 0.98, depth)
        grip = trunk_point(pose, BAR + Vector(offset))
        pose.hold(side, grip, trunk @ Vector(direction), trunk @ Vector(palm),
                  trunk @ Vector((side * 0.6, -1, lift)))


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        depth = rep((frame - 1) / FRAMES, start=0.05, bottom=0.46, rise=0.53, end=0.93)
        pose = squat(rig, lerp(STANDING, BOTTOM, depth), lerp(1, 24, depth), lambda p: arms(p, depth), stance=0.21, toe_out=15,
                     loads=lambda pose: [(LOAD, trunk_point(pose, BAR))])
        pose.key(frame)
        if attachments is None:
            # The shoulders carry the bar. The hands only keep it there.
            bar = transform(pose.delta["spine"], trunk_point(pose, BAR))
            attachments = [("barbell", "spine", pose.placement("spine", bar))]
    return attachments
