import { readFileSync } from 'node:fs';
import { strFromU8, strToU8, unzlibSync, zlibSync } from 'fflate';
import { Vector3, type SkinnedMesh } from 'three';
import { afterEach, expect, test, vi } from 'vitest';
import rig from '../data/howtos/rig.json';
import { stillPosition } from '../domain/exerciseAnimation';
import type { OpenSpan } from './exerciseHands';
import { loadDemo } from './exerciseViewer';

type Key = keyof typeof rig.demos;
interface Track { version: number; loop?: false; openHands?: number[]; openSpans?: OpenSpan[]; root: number[][] }

const media = (file: string) => Uint8Array.from(readFileSync(new URL('../../public/exercise-media/' + file, import.meta.url))).buffer;
const trackOf = (key: Key): Track => JSON.parse(strFromU8(unzlibSync(new Uint8Array(media(rig.demos[key].track)))));
afterEach(() => vi.unstubAllGlobals());

async function load(key: Key, changes: Partial<Track> = {}) {
  vi.stubGlobal('document', { createElement: () => ({}) });
  const { props: names } = rig.demos[key];
  const props = Object.fromEntries(names.map((name) => [name, media(rig.props[name as keyof typeof rig.props].file)]));
  const track = { ...trackOf(key), ...changes };
  const demo = await loadDemo(media(rig.mannequin), Uint8Array.from(zlibSync(strToU8(JSON.stringify(track)))).buffer, props);
  const athlete = demo.model.getObjectByName('Athlete') as SkinnedMesh;
  const joints = athlete.geometry.getAttribute('skinIndex');
  const fingers = ([-1, 1] as const).map((side) => ({
    side, vertices: Array.from({ length: joints.count }, (_, i) => i)
      .filter((i) => athlete.skeleton.bones[joints.getX(i)]!.name === 'hand' + side),
  }));
  /** The sides with straight fingers, read from the mesh. A fist ends 13 cm below the wrist, an open hand 18 cm. */
  const open = () => fingers.filter(({ side, vertices }) => {
    const position = athlete.geometry.getAttribute('position');
    const wrist = athlete.skeleton.boneInverses[athlete.skeleton.bones.findIndex((b) => b.name === 'hand' + side)]!;
    const low = Math.min(...vertices.map((i) => new Vector3().fromBufferAttribute(position, i).applyMatrix4(wrist).y));
    return low < -0.155;
  }).map(({ side }) => side);
  return { demo, athlete, open, track };
}

const changing = (Object.keys(rig.demos) as Key[]).filter((key) => trackOf(key).openSpans);

test('the pull-ups with a release and the rope climb are the demos whose hands change', () => {
  expect(changing.sort()).toEqual(['clap pull-up', 'plyo pull-up', 'rope climb']);
});

test.each(changing)('%s shows the listed hands at any position, in any order', async (key) => {
  const { demo, open, track } = await load(key);
  try {
    const n = track.root.length;
    const expected = (sample: number) => [-1, 1].filter((side) =>
      track.openSpans!.some(([s, from, to]) => s === side && from <= sample % n && sample % n < to));
    // Forward as in the video, where i / n * n can fall just short of i. Then backward, as a slider can.
    const samples = Array.from({ length: 2 * n + 1 }, (_, i) => i);
    for (const i of [...samples, ...samples.toReversed()]) {
      demo.pose(i / n);
      expect(open(), 'sample ' + i).toEqual(expected(i));
      demo.pose((i + 0.5) / n);
      expect(open(), 'after sample ' + i).toEqual(expected(i));
    }
    // Reduced motion opens with a grip, and so does a replay.
    for (const progress of [stillPosition({ loop: demo.loop }), 0, 1]) {
      demo.pose(progress);
      expect(open(), 'position ' + progress).toEqual([]);
    }
    // The muscle view stands with closed hands, and leaving it restores the pose.
    const [side, from] = track.openSpans![0]!;
    demo.pose(from / n);
    expect(open()).toContain(side);
    demo.pose(from / n, true);
    expect(open()).toEqual([]);
    demo.pose(from / n);
    expect(open()).toContain(side);
  } finally {
    demo.dispose();
  }
});

test.each(changing)('%s closes a hand on the bar or rope and opens it once clear', async (key) => {
  const { demo, athlete, open, track } = await load(key);
  try {
    // Rest grip centres from pose.py, in glTF axes. The rope hangs on the vertical axis.
    const rope = key === 'rope climb';
    const grip = (side: number) => athlete.skeleton.getBoneByName('hand' + side)!.localToWorld(new Vector3(side * 0.006, -0.085, 0.003));
    demo.pose(0);
    demo.model.updateMatrixWorld();
    const bar = grip(1);
    const n = track.root.length;
    for (let i = 0; i < n; i++) {
      demo.pose(i / n);
      demo.model.updateMatrixWorld();
      for (const side of [-1, 1]) {
        const p = grip(side);
        const away = rope ? Math.hypot(p.x, p.z) : Math.hypot(p.y - bar.y, p.z - bar.z);
        const at = `sample ${i}, side ${side}, ${away.toFixed(3)} m away`;
        // A flat hand is about 4 cm thick with the bar.
        if (away < 0.04) expect(open(), at).not.toContain(side);
        if (away > 0.11) expect(open(), at).toContain(side);
      }
    }
  } finally {
    demo.dispose();
  }
});

test('the palms meet in the clap', async () => {
  const { demo, athlete, open, track } = await load('clap pull-up');
  try {
    const [, from, to] = track.openSpans![0]!;
    const gaps = Array.from({ length: to - from }, (_, i) => {
      demo.pose((from + i) / track.root.length);
      demo.model.updateMatrixWorld();
      const [a, b] = [-1, 1].map((side) => athlete.skeleton.getBoneByName('hand' + side)!.localToWorld(new Vector3(side * 0.006, -0.085, 0.003)));
      return { gap: a!.distanceTo(b!), hands: open() };
    });
    const clap = gaps.reduce((a, b) => (a.gap < b.gap ? a : b));
    expect(clap.gap).toBeLessThan(0.05);
    expect(clap.hands).toEqual([-1, 1]);
  } finally {
    demo.dispose();
  }
});

test('one hand can stay open to the end of a movement that plays once', async () => {
  const n = trackOf('clap pull-up').root.length;
  const { demo, open } = await load('clap pull-up', { loop: false, openSpans: [[1, n - 3, n]] });
  try {
    for (const [progress, sides] of [[1, [1]], [1.2, [1]], [(n - 3) / (n - 1), [1]], [(n - 3.5) / (n - 1), []], [0, []]] as const) {
      demo.pose(progress);
      expect(open(), 'position ' + progress).toEqual(sides);
    }
  } finally {
    demo.dispose();
  }
});

test.each([['bench press', []], ['push-up', []], ['plyo push-up', [-1, 1]], ['bench calf stretch', [1]]] as const)(
  '%s keeps one mesh for the whole movement', async (key, sides) => {
    const { demo, athlete, open } = await load(key);
    try {
      const { geometry } = athlete;
      const { version } = (geometry.getAttribute('position') as unknown as { data: { version: number } }).data;
      for (const progress of [0, 0.3, 0.7, 1]) {
        demo.pose(progress);
        expect(athlete.geometry).toBe(geometry);
        expect(open()).toEqual(sides);
      }
      expect((geometry.getAttribute('position') as unknown as { data: { version: number } }).data.version).toBe(version);
    } finally {
      demo.dispose();
    }
  },
);

test.each([{ span: [0, 1, 2] }, { span: [1, -1, 2] }, { span: [1, 4, 4] }, { span: [1, 4, 999] }])(
  'hand timing $span is rejected', async ({ span }) => {
    await expect(load('clap pull-up', { openSpans: [span as OpenSpan] })).rejects.toThrow('Invalid hand timing');
  },
);
