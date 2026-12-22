import bpy

from figure import chart_for, smoothstep


def shoulder_blend(point):
    """Position along head (-1), spine (0), shoulder blade (1), upper arm (2).

    A continuous transition along the chain keeps every vertex on at most
    two adjacent bones, even where the elevated collar meets the neck.
    """
    x, z = abs(point.x), point.z
    # Keep the blade's full influence high on the back. Below the shoulder
    # that boundary moves out to the armpit. Otherwise crossing the arms
    # pulls the lower ribs across the sternum during a front squat.
    margin = 0.064 * (1 - smoothstep((z - 1.26) / 0.18))
    if 1.242 < z < 1.59 and x > 0.126:
        inner = 0.126 + 0.014 * smoothstep((point.y - 0.035) / 0.055)
        outer = 0.278 + 0.103 * smoothstep((z - 1.287) / 0.246)
        chest = smoothstep((x - inner - margin) / (outer - inner - margin))
        cap = smoothstep((x - inner) / (outer - inner))
        shoulder = chest + (cap - chest) * smoothstep((x - 0.17) / 0.02)
        # Let the two sides of the armpit follow their own bones once
        # the surfaces separate.
        underarm = smoothstep((x - 0.189) / 0.012)
        arm = underarm + (shoulder - underarm) * smoothstep((z - 1.242) / 0.131)
        if arm > 0:
            return 1 + arm

    back = smoothstep((point.y + 0.04) / 0.12) * smoothstep((1.54 - z) / 0.07)
    across = min(1, max(0, (x - 0.01) / (0.116 + margin - 0.025 * back)))
    ribs = smoothstep((z - 1.18) / 0.19)
    side = smoothstep((x - 0.144) / 0.048) * smoothstep((z - 1.18) / 0.08)
    across *= ribs + (1 - ribs) * side
    # Taper the collar across the neck and ease into head motion through
    # the spine, so tucking the chin and shrugging don't fold the nape.
    neck = smoothstep((1.64 - z) / 0.05)
    collar = min(1, max(0, (x - 0.024) / 0.102)) * neck
    blade = across + (collar - across) * smoothstep((z - 1.48) / 0.08)
    head = smoothstep((z - 1.54) / 0.1) * (1 - smoothstep((x - 0.058) / 0.092) * neck)
    return blade - head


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
        shoulder = shoulder_blend(point) if 1.18 < point.z < 1.64 else 0
        if shoulder > 1:
            names = [f"scapula{side}", f"arm{side}"]
            transitions = [shoulder - 1]
        elif region == "arm":
            names = [f"arm{side}", f"forearm{side}", f"hand{side}"]
            transitions = [
                smoothstep((1.237 - point.z) / 0.134),
                smoothstep((0.932 - point.z) / 0.074),
            ]
        elif region == "leg":
            # A vertex on the welded midline belongs to neither thigh.
            # Fade into the pelvis there, and distribute the stretch over
            # more of the rear hip than the fold at the front of the joint.
            back = smoothstep((point.y + 0.045) / 0.122)
            medial = (1 - smoothstep(abs(point.x) / 0.052)) * smoothstep((point.z - 0.716) / 0.107)
            hip = smoothstep((0.982 + 0.031 * back - point.z) / (0.188 + 0.125 * back))
            names = ["pelvis", f"thigh{side}", f"shin{side}", f"foot{side}"]
            transitions = [
                hip * (1 - medial),
                smoothstep((0.59 - point.z) / 0.16),
                smoothstep((0.14 - point.z) / 0.086),
            ]
        elif 1.18 < point.z < 1.64:
            names = ["spine", f"scapula{side}" if shoulder > 0 else "head"]
            transitions = [abs(shoulder)]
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
