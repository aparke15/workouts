"""Pose the mannequin for authoring, rendering and export as in exerciseSkinning.ts."""

import bpy
import numpy as np
from mathutils import Quaternion


class Skin:
    """Rest skin and up to two bone weights per vertex."""

    def __init__(self, rig):
        body = next(o for o in bpy.data.objects if o.type == "MESH"
                    and any(m.type == "ARMATURE" and m.object == rig for m in o.modifiers))
        names = [group.name for group in body.vertex_groups]
        count = len(body.data.vertices)
        self.rest = np.empty((count, 3))
        self.weights = {name: np.zeros(count) for name in names}
        for i, vertex in enumerate(body.data.vertices):
            self.rest[i] = vertex.co
            for group in vertex.groups:
                self.weights[names[group.group]][i] = group.weight
        self.names = names
        self.owner = np.stack([self.weights[name] for name in names]).argmax(0)

    def posed(self, pose):
        """An authored pose, before keying."""
        shifts = {name: pose.head(name) - pose.delta[name] @ pose.rest(name) for name in self.names}
        return self._blend(pose.delta, shifts)

    def transformed(self, bones):
        """Rest-to-posed transforms from a keyed Blender frame."""
        return self._blend({k: m.to_3x3() for k, m in bones.items()}, {k: m.translation for k, m in bones.items()})

    def _blend(self, turns, shifts):
        real = np.zeros((len(self.rest), 4))  # w, x, y, z
        dual = np.zeros_like(real)
        chord = np.zeros_like(self.rest)
        base = {name: turns[name].to_quaternion() for name in self.weights}
        for name, weight in self.weights.items():
            turn = base[name]
            shift = shifts[name]
            chord += weight[:, None] * (self.rest @ np.array(turns[name]).T + np.array(shift))
            half = Quaternion((0, *shift)) @ turn * 0.5
            # Each vertex blends one bone pair, aligned to its owner's hemisphere.
            sign = np.where(np.array([base[owner].dot(turn) < 0 for owner in self.names])[self.owner], -1, 1)
            amount = (weight * sign)[:, None]
            real += amount * np.array(turn)
            dual += amount * np.array(half)
        size = np.linalg.norm(real, axis=1, keepdims=True)
        real /= size
        dual /= size
        w, axis = real[:, :1], real[:, 1:]
        turned = self.rest + 2 * np.cross(axis, np.cross(axis, self.rest) + w * self.rest)
        blended = turned + 2 * (w * dual[:, 1:] - dual[:, :1] * axis + np.cross(axis, dual[:, 1:]))
        # Match the viewer's soft limit on bulging at a bent joint.
        excess = blended - chord
        return chord + excess / np.sqrt(1 + np.sum(excess ** 2, axis=1, keepdims=True) / 0.06 ** 2)
