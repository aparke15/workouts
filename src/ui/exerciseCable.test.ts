import { readFileSync } from 'node:fs';
import { CylinderGeometry, Mesh, Vector3, type Object3D } from 'three';
import { afterEach, expect, test, vi } from 'vitest';
import rig from '../data/howtos/rig.json';
import { loadDemo } from './exerciseViewer';

const media = (file: string) => new Uint8Array(readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url))).buffer;
const position = (node: Object3D) => node.getWorldPosition(new Vector3());
const end = (line: Object3D, y: number) => line.localToWorld(new Vector3(0, y, 0));

afterEach(() => vi.unstubAllGlobals());

for (const key of ['seated cable row', 'face pull', 'tricep pushdown', 'cable crunch'] as const) {
  test(key + ' keeps the line taut through interpolated poses and the loop seam', async () => {
    // Parse the published assets and sample the actual viewer without mounting a renderer.
    vi.stubGlobal('document', { createElement: () => ({}) });
    const entry = rig.demos[key];
    const props = Object.fromEntries(entry.props.map((name) => [name, media(rig.props[name as keyof typeof rig.props].file)]));
    const demo = await loadDemo(media(rig.mannequin), media(entry.track), props);
    try {
      const { model } = demo;
      const joint = (name: string) => model.getObjectByName(name)!;
      const bar = model.getObjectByName('cable-bar');
      const grips = model.getObjectsByProperty('name', 'rope-grip');
      const lines = model.children.filter((node) => node instanceof Mesh && node.geometry instanceof CylinderGeometry);
      expect(lines).toHaveLength(bar ? 1 : 4);
      const anchor = position(joint('cable-pulley'));
      demo.pose(0);
      const start = position(joint('hand1'));
      const elbow = position(joint('forearm1'));
      const hips = position(joint('pelvis'));
      const shoulders = () => [-1, 1].map((side) => joint('spine').worldToLocal(position(joint('arm' + side))).z);
      const reach = shoulders();
      const spread: number[] = [];
      for (let ms = 0; ms < demo.duration; ms += 25) {
        demo.pose(ms / demo.duration);
        const wire = lines.find((line) => end(line, -0.5).distanceTo(anchor) < 0.0001)!;
        const junction = end(wire, 0.5);
        expect(wire.scale.y).toBeGreaterThan(0.1);
        if (bar) {
          expect(junction.distanceTo(position(bar))).toBeLessThan(0.0001);
        } else {
          for (const grip of grips) {
            const strand = lines.find((line) => end(line, 0.5).distanceTo(position(grip)) < 0.0001)!;
            expect(end(strand, -0.5).distanceTo(junction)).toBeLessThan(0.0001);
            expect(strand.scale.y).toBeCloseTo(0.38, 4);
          }
          spread.push(position(grips[0]!).distanceTo(position(grips[1]!)));
        }
        expect(position(joint('pelvis')).distanceTo(hips)).toBeLessThan(0.001);
        if (key === 'tricep pushdown') expect(position(joint('forearm1')).distanceTo(elbow)).toBeLessThan(0.001);
      }
      // Last interpolated half-frame leads into the same resting grip.
      expect(position(joint('hand1')).distanceTo(start)).toBeLessThan(0.001);
      if (key === 'seated cable row' || key === 'face pull') {
        demo.pose(0.5);
        for (const [i, z] of shoulders().entries()) expect(reach[i]! - z).toBeGreaterThan(0.025);
      }
      if (key === 'face pull') expect(Math.max(...spread) - Math.min(...spread)).toBeGreaterThan(0.25);
      if (key === 'cable crunch') {
        expect(Math.max(...spread) - Math.min(...spread)).toBeLessThan(0.001);
        demo.pose(0.5);
        expect(joint('spine').rotation.x).toBeGreaterThan(0.7);
      }
    } finally {
      demo.dispose();
    }
  });
}
