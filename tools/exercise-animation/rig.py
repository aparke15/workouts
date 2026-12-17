import bpy

from figure import chart_for


def smoothstep(value):
    value = min(1, max(0, value))
    return value * value * (3 - 2 * value)


def bind(body):
    skeleton = bpy.data.armatures.new("Skeleton")
    rig = bpy.data.objects.new("Rig", skeleton)
    bpy.context.collection.objects.link(rig)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.mode_set(mode="EDIT")

    def bone(name, head, tail, parent=None):
        joint = skeleton.edit_bones.new(name)
        joint.head = head
        joint.tail = tail
        joint.parent = parent
        return joint

    pelvis = bone("pelvis", (0, 0, 0.88), (0, 0, 1.03))
    spine = bone("spine", pelvis.tail, (0, 0, 1.54), pelvis)
    bone("head", spine.tail, (0, 0, 1.83), spine)
    for side in (-1, 1):
        # Pivot at shoulder height on the midline. Match the spine's axes
        # and tail to preserve the old arm binds and neutral track samples.
        blade = bone(f"scapula{side}", (0, 0, 1.49), spine.tail, spine)
        upper = bone(
            f"arm{side}", (0.236 * side, 0, 1.49), (0.278 * side, 0, 1.17), blade
        )
        lower = bone(f"forearm{side}", upper.tail, (0.30 * side, -0.01, 0.89), upper)
        bone(f"hand{side}", lower.tail, (0.307 * side, -0.013, 0.80), lower)
        thigh = bone(
            f"thigh{side}",
            (0.085 * side, 0, 0.923),
            (0.108 * side, -0.023, 0.51),
            pelvis,
        )
        shin = bone(f"shin{side}", thigh.tail, (0.128 * side, 0, 0.09), thigh)
        bone(f"foot{side}", shin.tail, (0.15 * side, -0.15, 0.045), shin)
    bpy.ops.object.mode_set(mode="OBJECT")
    groups = {
        joint.name: body.vertex_groups.new(name=joint.name) for joint in skeleton.bones
    }
    for vertex in body.data.vertices:
        point = vertex.co
        side = 1 if point.x > 0 else -1
        region = chart_for(point)
        arm = 0
        if 1.25 < point.z < 1.59 and abs(point.x) > 0.16:
            # Blend across the UV boundary. The narrow gap at the armpit
            # widens into the deltoid cap, with the inner arm free below it.
            cap = smoothstep((point.z - 1.26) / 0.2)
            center = 0.19 + 0.05 * cap
            width = 0.04 + 0.12 * cap
            arm = smoothstep(0.5 + (abs(point.x) - center) / width)
        if arm:
            names = [f"scapula{side}", f"arm{side}"]
            transitions = [arm]
        elif region == "arm":
            names = [f"arm{side}", f"forearm{side}", f"hand{side}"]
            transitions = [
                smoothstep((1.237 - point.z) / 0.134),
                smoothstep((0.932 - point.z) / 0.074),
            ]
        elif region == "leg":
            names = ["pelvis", f"thigh{side}", f"shin{side}", f"foot{side}"]
            transitions = [
                smoothstep((0.989 - point.z) / 0.177),
                smoothstep((0.59 - point.z) / 0.16),
                smoothstep((0.14 - point.z) / 0.086),
            ]
        elif 1.17 < point.z < 1.59 and (point.z <= 1.54 or abs(point.x) > 0.07):
            # Carry the blade across the back, fading out at the midline,
            # neck and lower ribs. Keep the sternum still. Meet the cap at
            # full weight so each vertex needs only one adjacent bone pair.
            back = smoothstep((point.y + 0.04) / 0.12) * smoothstep((1.54 - point.z) / 0.07)
            across = min(1, max(0, (abs(point.x) - 0.07 + 0.06 * back) / 0.09))
            ribs = min(1, (point.z - 1.17) / 0.15)
            names = ["spine", f"scapula{side}"]
            transitions = [across * ribs]
        else:
            names = ["pelvis", "spine", "head"]
            transitions = [
                smoothstep((point.z - 1.015) / 0.15),
                smoothstep((point.z - 1.54) / 0.1),
            ]
        for name, start, end in zip(names, [1] + transitions, transitions + [0]):
            if start > end:
                groups[name].add([vertex.index], start - end, "REPLACE")
    modifier = body.modifiers.new("Skin", "ARMATURE")
    modifier.object = rig
    modifier.use_deform_preserve_volume = True
    return rig
