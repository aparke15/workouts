import { BufferGeometry, type InterleavedBufferAttribute, type SkinnedMesh } from 'three';

type Side = -1 | 1;
/** A side, the first sample with that hand open, and the sample at which it is closed again. */
export type OpenSpan = [side: Side, from: number, to: number];

/**
 * Give the figure its open or closed hands. The GLB holds sparse changes from a fist to an open
 * hand, which are added to the mesh here so that playing needs no extra vertex work.
 *
 * Most demos keep one shape throughout, and get nothing back. If a hand lets go or catches, the
 * figure swaps between ready-made meshes, chosen from the position alone. Seeking and looping
 * need no special care.
 */
export function handShapes(athlete: SkinnedMesh, samples: number, track: { openHands?: Side[]; openSpans?: OpenSpan[] }) {
  const closed = athlete.geometry;
  const { morphAttributes: changes, morphTargetsRelative: relative } = closed;
  closed.morphAttributes = {};
  function open(geometry: BufferGeometry, sides: Side[]) {
    for (const side of sides) {
      const index = athlete.morphTargetDictionary?.[side === 1 ? 'openRight' : 'openLeft'];
      if (index === undefined || !relative) throw new Error('Missing hand shape');
      for (const name of ['position', 'normal'] as const) {
        const base = geometry.getAttribute(name);
        const delta = changes[name]![index]!;
        for (let i = 0; i < base.count; i++) {
          const x = delta.getX(i), y = delta.getY(i), z = delta.getZ(i);
          if (x || y || z) base.setXYZ(i, base.getX(i) + x, base.getY(i) + y, base.getZ(i) + z);
        }
      }
    }
  }
  const { openSpans: spans } = track;
  if (!spans) {
    open(closed, track.openHands ?? []);
    return;
  }
  if (spans.some(([side, from, to]) => Math.abs(side) !== 1 || !(from >= 0 && from < to && to <= samples))) {
    throw new Error('Invalid hand timing');
  }
  const shapes = new Map<string, BufferGeometry>([['', closed]]);
  const timeline = Array.from({ length: samples }, (_, i) => {
    const sides = ([-1, 1] as const).filter(side => spans.some(([s, from, to]) => s === side && from <= i && i < to));
    let shape = shapes.get(sides.join());
    if (!shape) {
      // Share everything but the positions and normals, on the GPU too.
      shape = new BufferGeometry();
      for (const [name, attribute] of Object.entries(closed.attributes)) {
        shape.setAttribute(name, name === 'position' || name === 'normal'
          ? (attribute as InterleavedBufferAttribute).clone({}) : attribute);
      }
      shape.setIndex(closed.index);
      open(shape, sides);
      shapes.set(sides.join(), shape);
    }
    return shape;
  });
  return {
    /** Each sample keeps its shape until the next one. Allow for rounding just below a whole sample. */
    pose(frame: number) { athlete.geometry = timeline[Math.floor(frame + 0.001) % samples]!; },
    close() { athlete.geometry = closed; },
    dispose() { for (const shape of shapes.values()) shape.dispose(); },
  };
}
