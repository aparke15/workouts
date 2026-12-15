import { readFileSync } from 'node:fs';
import { Box3, Vector3 } from 'three';
import { expect, test, vi } from 'vitest';
import rig from '../data/howtos/rig.json';
import { loadDemo } from './exerciseViewer';

function media(file: string) {
  return Uint8Array.from(readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url))).buffer;
}

test('seeking and wrapping drive the rope and the athlete on the same clock', async () => {
  // Sample the real GLBs without a renderer. Canvas painting happens later, in theme().
  vi.stubGlobal('document', { createElement: () => ({}) });
  try {
    const demo = await loadDemo(media(rig.mannequin), media(rig.demos['jump rope'].track), {
      'skipping-rope': media(rig.props['skipping-rope'].file),
    });
    const pivot = demo.model.getObjectByName('ropeAxle')!;
    const sample = (t: number) => {
      demo.pose(t);
      demo.model.updateMatrixWorld();
      const bounds = new Box3().setFromObject(pivot, true);
      const ankle = demo.model.getObjectByName('foot1')!.getWorldPosition(new Vector3());
      const grip = demo.model.getObjectByName('hand1')!.localToWorld(new Vector3(0.006, -0.085, 0.003));
      // Grip at 333 mm along the axle, on the same small orbit as the handles.
      expect(grip.distanceTo(pivot.localToWorld(new Vector3(0.333, -0.024, 0)))).toBeLessThan(0.002);
      return { bounds, ankle };
    };
    const start = sample(0);
    expect(start.bounds.min.y).toBeGreaterThan(0);
    expect(start.bounds.min.y).toBeLessThan(0.02);
    expect(start.ankle.y).toBeGreaterThan(0.15);
    const top = sample(0.5);
    expect(top.bounds.max.y).toBeGreaterThan(1.9);
    expect(top.ankle.y).toBeLessThan(0.11);
    // Scrub backwards, seek to exactly 100%, then advance through the seam.
    expect(sample(0.25).bounds.min.z).toBeLessThan(-0.8);
    expect(sample(1)).toEqual(start);
    for (const t of [0.999, 0.001]) {
      const near = sample(t);
      expect(near.ankle.distanceTo(start.ankle)).toBeLessThan(0.002);
      expect(near.bounds.min.distanceTo(start.bounds.min)).toBeLessThan(0.01);
    }
    demo.dispose();
  } finally {
    vi.unstubAllGlobals();
  }
});
