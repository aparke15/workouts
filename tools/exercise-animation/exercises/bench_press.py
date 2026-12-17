"""Flat barbell bench press: supine on the bench, feet planted, bar from lockout to the chest."""

from mathutils import Matrix, Vector

from pose import Pose, lerp, rep, rotation, transform

NAME = "bench press"
FRAMES = 72
ACTIVE = {"chest"}

SUPINE = rotation("X", -90)  # chest up, head toward +Y
# The back of the rib cage sits 0.137 m behind the bone line, on a 0.44 m pad.
PELVIS = Vector((0, -0.42, 0.577))
GRIP = 0.4
CHEST = Vector((0, -0.02, 0.712))  # bar centre touching the lower chest
LOCKOUT = 0.965  # fraction of full arm length at the top


def animate(rig):
    attachments = None
    for frame in range(1, FRAMES + 2):
        # Lower under control, press a little faster.
        depth = rep((frame - 1) / FRAMES, start=0.04, bottom=0.46, rise=0.52, end=0.88)
        pose = Pose(rig)
        pose.turn(SUPINE)
        pose.root = PELVIS.copy()
        for side in (-1, 1):
            hip = pose.head(f"thigh{side}")
            pose.leg(side, hip + Vector((side * 0.22, -0.4, -0.487)), (side * 0.55, -0.35, 1),
                     rotation("Z", side * 10))
        shoulder = pose.head("arm1")
        reach = (pose.length("arm1", "forearm1") + pose.length("forearm1", "hand1")) * LOCKOUT
        top = Vector((0, shoulder.y - 0.02,
                      shoulder.z + ((reach ** 2 - (GRIP - shoulder.x) ** 2 - 0.02 ** 2) ** 0.5) + 0.085))
        bar = Vector((0, lerp(top.y, CHEST.y, depth ** 1.25), lerp(top.z, CHEST.z, depth)))
        for side in (-1, 1):
            pose.hold(side, bar + Vector((side * GRIP, 0, 0)), (0, 0, 1), (0, -1, 0),
                      (side * 0.75, -0.55, -1))
        pose.key(frame)
        if attachments is None:
            attachments = [("bench", None, Matrix.Identity(4)),
                           ("barbell", "hand1", pose.placement("hand1", transform(Matrix.Identity(3), bar)))]
    return attachments
