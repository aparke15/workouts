import bpy


def matte(name, color, texture=None, rim=0.16):
    material = bpy.data.materials.new(name)
    material.use_nodes = True
    nodes = material.node_tree.nodes
    nodes.clear()

    def node(kind, **inputs):
        shader = nodes.new("ShaderNode" + kind)
        for key, value in inputs.items():
            socket = shader.inputs[int(key[1:]) if key.startswith("_") else key]
            if isinstance(value, bpy.types.NodeSocket):
                material.node_tree.links.new(value, socket)
            else:
                socket.default_value = value
        return shader

    geometry = node("NewGeometry").outputs

    def dot(direction):
        product = node("VectorMath", _0=geometry["Normal"], _1=direction)
        product.operation = "DOT_PRODUCT"
        return product.outputs["Value"]

    def ramp(value, start, end, low, high):
        mapping = node("MapRange", _0=value, _1=start, _2=end, _3=low, _4=high)
        mapping.interpolation_type = "SMOOTHSTEP"
        return mapping.outputs[0]

    light = ramp(dot((0.46, -0.65, 0.60)), -1, 1, 0.53, 1.05)
    facing = dot(geometry["Incoming"])
    edge = ramp(facing, 0.02, 0.47, rim, 0)
    if texture:
        image = node("TexImage")
        image.image = bpy.data.images.load(str(texture))
        # As in the viewer, fade ink on a grazing surface into the base skin.
        base = (0.0185, 0.0185, 0.02315, 1)  # atlas #25252a, scene linear
        color = node("MixRGB", _0=ramp(facing, 0.12, 0.38, 0, 1), _1=base, _2=image.outputs[0]).outputs[0]
    shaded = node("MixRGB", _0=1, _1=color, _2=light)
    shaded.blend_type = "MULTIPLY"
    mixed = node("MixRGB", _0=edge, _1=shaded.outputs[0], _2=(0.42, 0.44, 0.49, 1))
    node("OutputMaterial", Surface=node("Emission", Color=mixed.outputs[0]).outputs[0])
    return material


def studio(supports):
    """Soft floor contact under shoes, equipment or a grounded upper body."""
    floor = bpy.data.materials.new("Floor")
    floor.use_nodes = True
    tree = floor.node_tree
    tree.nodes.clear()

    def shader(kind, *values):
        node = tree.nodes.new("ShaderNode" + kind)
        for socket, value in zip(node.inputs, values):
            if isinstance(value, bpy.types.NodeSocket):
                tree.links.new(value, socket)
            else:
                socket.default_value = value
        return node

    position = shader("NewGeometry").outputs["Position"]
    strength = None
    for x, y, width, length in supports:
        scaled = shader("VectorMath", position, (1 / width, 1 / length, 1))
        scaled.operation = "MULTIPLY"
        distance = shader("VectorMath", scaled.outputs[0], (x / width, y / length, 0))
        distance.operation = "DISTANCE"
        fade = shader("MapRange", distance.outputs["Value"], 0.15, 1.25, 0.18, 1)
        fade.interpolation_type = "SMOOTHSTEP"
        if strength is None:
            strength = fade.outputs[0]
        else:
            merged = shader("Math", strength, fade.outputs[0])
            merged.operation = "MINIMUM"
            strength = merged.outputs[0]
    emission = shader("Emission", (0.006995, 0.006995, 0.00857, 1), strength)
    shader("OutputMaterial", emission.outputs[0])
    bpy.ops.mesh.primitive_plane_add(size=200, location=(0, 0, -0.0001))
    bpy.context.object.data.materials.append(floor)
