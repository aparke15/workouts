// Validate a batch of encoded videos against the shipped motion tracks.
// Keep older hashes on disk for open tabs that have not reloaded yet.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readFileSync, readdirSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { inflateSync } from 'node:zlib';
import rig from '../../src/data/howtos/rig.json' with { type: 'json' };

const directory = process.argv[2];
assert(directory, 'usage: node register-clips.mjs <directory of MP4s>');
const media = new URL('../../public/exercise-media/', import.meta.url);
const manifest = new URL('../../src/data/howtos/animations.json', import.meta.url);
const current = JSON.parse(readFileSync(manifest, 'utf8'));
const input = readdirSync(directory).filter(file => file.endsWith('.mp4'));
assert(input.length > 0, 'No MP4s found');

for (const file of input) {
  const path = join(directory, file);
  const slug = file.slice(0, -4);
  const matches = Object.keys(rig.demos).filter(name => rig.demos[name].track.split('.')[0] === slug);
  assert.equal(matches.length, 1, 'Expected a single demo for ' + file);
  const name = matches[0];
  const demo = rig.demos[name];
  const track = JSON.parse(inflateSync(readFileSync(new URL(demo.track, media))));
  const { streams, format } = JSON.parse(execFileSync('ffprobe', [
    '-v', 'error', '-count_frames', '-show_streams', '-show_format', '-of', 'json', path,
  ]));
  assert.equal(streams.length, 1, file);
  const { codec_type, codec_name, pix_fmt, width, height, r_frame_rate, nb_read_frames } = streams[0];
  assert.deepEqual([codec_type, codec_name, pix_fmt, width, height, r_frame_rate],
    ['video', 'h264', 'yuv420p', 480, 480, '20/1'], file);
  assert.equal(Number(nb_read_frames) * 50, track.durationMs, file);
  assert.equal(Math.round(Number(format.duration) * 1000), track.durationMs, file);
  const data = readFileSync(path);
  assert(data.length <= 2_000_000, 'Over the clip size budget: ' + file);
  const hash = createHash('sha256').update(data).digest('hex').slice(0, 16);
  const asset = slug + '.' + hash + '.mp4';
  writeFileSync(new URL(asset, media), data);
  current.clips[name] = { file: asset, variant: demo.variant, bytes: data.length,
    durationMs: track.durationMs, loop: track.loop };
  console.log(asset, data.length, 'bytes');
}
// The position shown before playback comes from the exporter. Copying it for the
// whole catalog covers a change that leaves the video itself untouched.
for (const [name, clip] of Object.entries(current.clips)) clip.preview = rig.demos[name].preview;
const pending = new URL('animations.json.part', manifest);
writeFileSync(pending, JSON.stringify(current, null, 2) + '\n');
renameSync(pending, manifest);
