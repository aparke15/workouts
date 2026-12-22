// Render selected motion tracks to silent H.264 or quick review stills.
// Usage: node render-clips.mjs out/batch [--stills] [--all | --missing | "name" ...]
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath } from 'node:url';
import { chromium } from '@playwright/test';
import { build } from 'vite';
import rig from '../../src/data/howtos/rig.json' with { type: 'json' };
import videos from '../../src/data/howtos/animations.json' with { type: 'json' };

// Degrees from front, degrees above horizontal. The sign picks a working
// side. Unless specified, the video uses the live demo's initial camera.
const shots = {
  'dumbbell back squat': [62, 12],
  'walking lunge': [65, 12],
  'step-up': [-69, 12],
  'bodyweight squats': [60, 12],
  'jump squats': [59, 11],
  'dumbbell thrusters': [49, 12],
  'hip thrust': [105, 11, true],
  'glute hyperextension': [119, 16],
  'leg extension': [57, 21],
  'leg curl': [75, 12],
  'abduction machine': [53, 27, true],
  'adduction machine': [23, 29],
  'dip': [60, 14],
  'skull crusher': [56, 25],
  'side plank': [70, 15],
  'hollow body hold': [67, 27],
  'crunches': [62, 26],
  'mountain climbers': [66, 13],
  'high-plank shoulder taps': [61, 15],
  'burpees': [61, 11],
  'face pull': [114, 20],
  'tricep pushdown': [116, 11],
  'cable crunch': [72, 12],
  'stationary bike': [60, 13],
  treadmill: [64, 11],
  'rowing machine': [114, 16],
  'stair climber': [125, 13],
  elliptical: [60, 13],
};

const [directory, ...options] = process.argv.slice(2);
const stills = options.includes('--stills');
const phases = options.find(option => option.startsWith('--phases='))?.slice(9).split(',').map(Number);
assert(!phases || stills && phases.every(p => p >= 0 && p <= 1), 'Use normalized phases with --stills');
const view = options.find(option => option.startsWith('--view='))?.slice(7).split(',').map(Number);
assert(!view || stills && view.length === 2 && view.every(Number.isFinite) && Math.abs(view[1]) < 90,
  'Use --view=azimuth,elevation (degrees) with --stills');
const missing = options.includes('--missing');
const all = options.includes('--all');
const entries = options.filter(name => !name.startsWith('--'));
assert(directory && Number(all) + Number(missing) + Number(entries.length > 0) === 1,
  'Choose a directory and exactly one of --all, --missing or a list of exercise names');
const names = all || missing ? Object.keys(rig.demos).filter(name => all || !videos.clips[name]) : entries;
if (!names.length) {
  console.log('All motion tracks already have a video.');
  process.exit(0);
}
const media = new URL('../../public/exercise-media/', import.meta.url);
const asset = file => readFileSync(new URL(file, media)).toString('base64');
const body = asset(rig.mannequin);
mkdirSync(directory, { recursive: true });

async function encode(pending, frames) {
  const ffmpeg = spawn('ffmpeg', ['-nostdin', '-loglevel', 'error', '-xerror', '-y',
    '-f', 'image2pipe', '-framerate', '20', '-vcodec', 'png', '-i', 'pipe:0',
    '-vf', 'scale=480:480:flags=lanczos', '-an', '-c:v', 'libx264', '-preset', 'medium',
    '-pix_fmt', 'yuv420p', '-crf', '17', '-movflags', '+faststart', '-f', 'mp4', pending],
  { stdio: ['pipe', 'inherit', 'inherit'] });
  // A decoding error can close stdin mid-frame. Always wait for both the
  // producer and FFmpeg to finish before reusing the canvas or output file.
  const [exit, input] = await Promise.allSettled([once(ffmpeg, 'close'), pipeline(frames(), ffmpeg.stdin)]);
  if (exit.status === 'rejected') throw exit.reason;
  if (input.status === 'rejected') throw input.reason;
  assert.equal(exit.value[0], 0, 'Encoding failed for ' + pending);
}

const bundle = await build({
  configFile: false, logLevel: 'error', build: {
    write: false, lib: { entry: fileURLToPath(new URL('video-stage.mjs', import.meta.url)), name: 'Stage', formats: ['iife'] },
  },
});
const browser = await chromium.launch({ args: ['--enable-unsafe-swiftshader'] });
try {
  const page = await browser.newPage();
  page.on('console', m => { if (m.type() === 'error') console.error(m.text()); });
  await page.setContent(`<html data-scheme="dark"><style>
    :root { --color-raised:#25252a; --color-line:#29292e; --color-hit:#a3e635;
            --color-faint:#58585f; --color-panel:#141416; }
  </style></html>`);
  await page.evaluate(() => { window.process = { env: { NODE_ENV: 'production' } }; });
  await page.addScriptTag({ content: bundle[0].output[0].code });
  const capture = async phase => Buffer.from(await page.evaluate(p => Stage.capture(p), phase), 'base64');
  for (const name of names) {
    const start = Date.now();
    const demo = rig.demos[name];
    assert(demo, 'Unknown demo ' + name);
    const prefix = join(directory, demo.track.split('.')[0]);
    if (!stills && existsSync(prefix + '.mp4') && options.includes('--resume')) continue;
    const props = Object.fromEntries(demo.props.map(prop => [prop, asset(rig.props[prop].file)]));
    const { count, loop, detail, least } = await page.evaluate(args => Stage.setup(args), {
      body, props, track: asset(demo.track), camera: view ?? shots[name], quick: stills, size: stills ? 480 : 960,
    });
    if (stills) {
      for (const [i, phase] of (phases ?? [0, 0.25, 0.5, 0.75, loop ? 0.9 : 1]).entries()) {
        writeFileSync(prefix + '-' + i + '.png', await capture(phase));
      }
    } else {
      const pending = prefix + '.part';
      async function* frames() {
        for (let i = 0; i < count; i++) {
          yield await capture(i / (loop ? count : count - 1));
        }
      }
      try {
        await encode(pending, frames);
      } catch (error) {
        if (error.code === 'ENOENT') throw error;
        console.warn('Retrying ' + name + ' from frame one after ' + error.message);
        await encode(pending, frames);
      }
      renameSync(pending, prefix + '.mp4');
    }
    console.log(name, count, 'frames', least, 'highlight pixels', detail ? '+ detail' : '', (Date.now() - start) / 1000, 's');
  }
} finally {
  await browser.close();
}
