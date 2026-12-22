// Load the actual viewer and GLTFLoader without mounting a browser or painting textures.
import { test, expect, vi } from 'vitest';
import { readFileSync, writeFileSync } from 'node:fs';
import { strFromU8, unzlibSync } from 'fflate';
import { Vector3, type CylinderGeometry, type InterleavedBufferAttribute, type Object3D, type SkinnedMesh, type Mesh } from 'three';
import { loadDemo } from '../../src/ui/exerciseViewer';
import catalog from '../../src/data/howtos/rig.json';

function bytes(file: string) {
  return Uint8Array.from(readFileSync('public/exercise-media/' + file)).buffer;
}
test('sample every shipped rig and its equipment for iPhone comparison', async () => {
  vi.stubGlobal('document', { createElement: () => ({}) });
  const demos: Record<string, unknown> = {};
  // The quantized body, once for each pair of open hands in use.
  const hands: Record<string, unknown> = {};
  const angles = ['front', '3/4', 'side', 'back'] as const;
  const matrix = (n: Object3D) => n.matrixWorld.toArray();
  for (const [name, item] of Object.entries(catalog.demos)) {
    const props = Object.fromEntries(item.props.map(p => [p, bytes(catalog.props[p as keyof typeof catalog.props].file)]));
    const demo = await loadDemo(bytes(catalog.mannequin), bytes(item.track), props);
    const athlete = demo.model.getObjectByName('Athlete') as SkinnedMesh;
    const { openHands = [] } = JSON.parse(strFromU8(unzlibSync(new Uint8Array(bytes(item.track)))));
    const { position, normal } = athlete.geometry.attributes as Record<string, InterleavedBufferAttribute>;
    // Both are padded to four lanes in the file. Keep the raw integers of each vector.
    hands[openHands.join()] ??= [position!, normal!].map(({ array, count, offset, data }) =>
      Array.from({ length: count * 3 }, (_, i) => array[offset + Math.floor(i / 3) * data.stride + i % 3]));
    const equipment: Object3D[] = [];
    const wires: Object3D[] = [];
    const solids: Object3D[] = [];
    const cords: Mesh[] = [];
    demo.model.traverse(n => {
      const mesh = n as Mesh;
      if (!mesh.geometry || n === athlete || mesh.geometry.type === 'CircleGeometry') return;
      if (mesh.geometry.type === 'BufferGeometry') equipment.push(n);
      // Cable lines sit directly on the model. Fixtures have their own group.
      else if (n.parent === demo.model) wires.push(n);
      else if ((mesh.geometry as CylinderGeometry).parameters.openEnded) cords.push(mesh);
      else solids.push(n);
    });
    const frames = [0, 0.143, 0.5, 0.819, 1, 1.25].map(progress => {
      demo.pose(progress);
      demo.model.updateMatrixWorld(true);
      const joints = athlete.skeleton.bones.map(matrix);
      const skin = athlete.skeleton.bones.map((bone, i) =>
        bone.matrixWorld.clone().multiply(athlete.skeleton.boneInverses[i]!).toArray());
      const lines = wires.map(n => [-0.5, 0.5].map(y => new Vector3(0,y,0).applyMatrix4(n.matrixWorld).toArray()));
      return { progress, joints, skin, parts: equipment.map(matrix), lines,
        solids: solids.map(matrix), cords: cords.map(n => [...n.geometry.getAttribute('position').array]) };
    });
    demos[name] = { frames, variant: 'variant' in item ? item.variant : null,
      preview: 'preview' in item ? item.preview : null, hands: openHands.join(),
      rise: demo.views.rise, angles: angles.map(angle => demo.views.yaw(angle)),
      loop: demo.loop, muscles: demo.muscles, view: [...demo.center.toArray(), demo.size], duration: demo.duration };
    demo.dispose();
  }
  expect(Object.keys(demos)).toHaveLength(742);
  if (process.env.DEMO_OUTPUT) {
    // A tenth of the comparison's tolerance is plenty, and keeps the file small.
    writeFileSync(process.env.DEMO_OUTPUT, JSON.stringify({ demos, hands },
      (_, value) => typeof value === 'number' ? Math.round(value * 1e5) / 1e5 : value));
  }
}, 300_000);
