"""Fixed knee flexion, planted feet and a rigid pelvis-to-head hinge."""

import math

from mathutils import Matrix, Vector

NAME = "romanian deadlift"
VARIANT = "barbell"
FRAMES = 72
ACTIVE = {"hamstrings", "glutes"}


def animate(rig):
    bones = rig.pose.bones
    hip = bones["thigh1"].bone.head_local
    knee = bones["shin1"].bone.head_local
    ankle = bones["foot1"].bone.head_local
    shoulder = bones["arm1"].bone.head_local
    handle = bones["hand1"].bone.head_local + Vector((0.006, -0.003, -0.085))

    def rotate(name, angle):
        bone = bones[name]
        rest = bone.bone.matrix_local.to_3x3()
        bone.rotation_quaternion = (
            rest.inverted() @ rotation(angle) @ rest
        ).to_quaternion()
        bone.keyframe_insert("rotation_quaternion", frame=frame)

    def rotation(angle):
        return Matrix.Rotation(angle, 3, "X")

    for frame in range(1, FRAMES + 2):
        depth = (1 - math.cos(math.tau * (frame - 1) / FRAMES)) / 2
        shin = math.radians(6 - 12 * depth)
        thigh = shin - math.radians(18)
        hinge = math.radians(5 + 66 * depth)
        pelvis = bones["pelvis"]
        # Solve up from the ankle, then pivot the trunk about the femoral heads.
        pivot = ankle + rotation(shin) @ (knee - ankle) + rotation(thigh) @ (hip - knee)
        origin = pivot + rotation(hinge) @ (pelvis.bone.head_local - hip)
        basis = pelvis.bone.matrix_local.to_3x3()
        pelvis.location = basis.inverted() @ (origin - pelvis.bone.head_local)
        pelvis.keyframe_insert("location", frame=frame)
        rotate("pelvis", hinge)
        joint = pivot + rotation(hinge) @ (shoulder - hip)
        reach = handle - shoulder
        bar_y = -0.12 + 0.056 * depth**3 + 0.023 * math.sin(math.pi * depth) ** 2
        arm = math.asin((bar_y - joint.y) / math.hypot(reach.y, reach.z)) - math.atan2(
            reach.y, -reach.z
        )
        for side in (-1, 1):
            rotate(f"thigh{side}", thigh - hinge)
            rotate(f"shin{side}", shin - thigh)
            rotate(f"foot{side}", -shin)
            rotate(f"arm{side}", arm - hinge)
    # One level bar follows the right hand.
    return [("barbell", "hand1", Matrix.Translation((0, handle.y, handle.z)))]
