import math

NAME = "bicep curl"
VARIANT = "dumbbells"
FRAMES = 72
ACTIVE = {"biceps"}


def animate(rig):
    from mathutils import Matrix

    import equipment

    for frame in range(1, FRAMES + 2):
        phase = (frame - 1) / FRAMES
        progress = min(1, phase / 0.46, (1 - phase) / 0.48)
        squeeze = 0.5 - 0.5 * math.cos(math.pi * progress)
        for side in (-1, 1):
            bone = rig.pose.bones[f"forearm{side}"]
            rest = bone.bone.matrix_local.to_3x3()
            flex = Matrix.Rotation(math.radians(-8 - 106 * squeeze), 3, "X")
            twist = Matrix.Rotation(math.radians(-side * (59 - 57 * squeeze)), 3, "Z")
            bone.rotation_quaternion = (
                rest.inverted()
                @ Matrix.Rotation(-side * 0.19 * squeeze, 3, "Z")
                @ flex
                @ twist
                @ rest
            ).to_quaternion()
            bone.keyframe_insert("rotation_quaternion", frame=frame)
    return [("dumbbell", f"hand{side}", Matrix.Translation(equipment.handle(rig, side)))
            for side in (-1, 1)]
