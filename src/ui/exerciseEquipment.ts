import { InterpolateLinear, Mesh, type BufferGeometry, type MeshStandardMaterial } from 'three';
import type { GLTF } from 'three/addons/loaders/GLTFLoader.js';

/** Clone equipment per attachment, sharing its geometry and materials across instances. */
export function equipmentFor(names: string[], sources: GLTF[]) {
  const geometry = new Set<BufferGeometry>();
  const materials = new Set<MeshStandardMaterial>();
  const mechanisms: ((phase: number) => void)[] = [];
  const props = new Map(names.map((name, i) => {
    const source = sources[i]!;
    source.scene.traverse((part) => {
      if (!(part instanceof Mesh)) return;
      geometry.add(part.geometry);
      const material = part.material as MeshStandardMaterial;
      material.vertexColors = true;
      material.metalness = 0.24;
      material.roughness = 0.45;
      materials.add(material);
    });
    return [name, source];
  }));

  return {
    instance(name: string | undefined) {
      const source = name && props.get(name);
      if (!source) throw new Error('Missing prop ' + name);
      const item = source.scene.clone();
      const [clip] = source.animations;
      if (!clip) return item;
      // Each independent mechanism has one glTF clip per body cycle. Use
      // the loader's linear/SLERP interpolants so seeks need no second clock.
      for (const channel of clip.tracks) {
        const [node, property] = channel.name.split('.');
        const part = node && item.getObjectByName(node);
        if (!part || channel.getInterpolation() !== InterpolateLinear ||
            (property !== 'position' && property !== 'quaternion' && property !== 'scale')) {
          throw new Error('Invalid equipment channel');
        }
        const sampler = channel.InterpolantFactoryMethodLinear();
        mechanisms.push((phase) => part[property].fromArray(sampler.evaluate(phase * clip.duration)));
      }
      return item;
    },
    pose(phase: number) {
      for (const sample of mechanisms) sample(phase);
    },
    dispose() {
      for (const mesh of geometry) mesh.dispose();
      for (const material of materials) material.dispose();
    },
  };
}
