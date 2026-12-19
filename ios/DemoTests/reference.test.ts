// Load the actual viewer and GLTFLoader without mounting a browser or painting textures.
import { test, expect, vi } from 'vitest';
import { readFileSync, writeFileSync } from 'node:fs';
import { Vector3, type Object3D, type SkinnedMesh, type Mesh } from 'three';
import { loadDemo } from '../../src/ui/exerciseViewer';
import catalog from '../../src/data/howtos/rig.json';

function bytes(file: string) {
  return Uint8Array.from(readFileSync('public/exercise-media/' + file)).buffer;
}
test('sample every shipped rig and its equipment for iPhone comparison', async () => {
  vi.stubGlobal('document', { createElement: () => ({}) });
  const result: Record<string, unknown> = {};
  const matrix = (n: Object3D) => n.matrixWorld.toArray();
  for (const [name, item] of Object.entries(catalog.demos)) {
    const props = Object.fromEntries(item.props.map(p => [p, bytes(catalog.props[p as keyof typeof catalog.props].file)]));
    const demo = await loadDemo(bytes(catalog.mannequin), bytes(item.track), props);
    const athlete = demo.model.getObjectByName('Athlete') as SkinnedMesh;
    const equipment: Object3D[] = [];
    const wires: Object3D[] = [];
    demo.model.traverse(n => {
      if ((n as Mesh).geometry?.type === 'CylinderGeometry') wires.push(n);
      if ((n as Mesh).geometry?.type === 'BufferGeometry' && n !== athlete) equipment.push(n);
    });
    const frames = [0, 0.143, 0.5, 0.819, 1, 1.25].map(progress => {
      demo.pose(progress);
      demo.model.updateMatrixWorld(true);
      const joints = athlete.skeleton.bones.map(matrix);
      const skin = athlete.skeleton.bones.map((bone, i) =>
        bone.matrixWorld.clone().multiply(athlete.skeleton.boneInverses[i]!).toArray());
      const lines = wires.map(n => [-0.5, 0.5].map(y => new Vector3(0,y,0).applyMatrix4(n.matrixWorld).toArray()));
      return { progress, joints, skin, parts: equipment.map(matrix), lines };
    });
    result[name] = { frames, variant: 'variant' in item ? item.variant : null,
      loop: demo.loop, muscles: demo.muscles, view: [...demo.center.toArray(), demo.size], duration: demo.duration };
    demo.dispose();
  }
  expect(Object.keys(result)).toHaveLength(64);
  if (process.env.DEMO_OUTPUT) writeFileSync(process.env.DEMO_OUTPUT, JSON.stringify(result));
}, 30_000);
