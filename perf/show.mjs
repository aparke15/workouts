/* Prints one result in detail: node perf/show.mjs [file] <index> */
import { readFileSync } from 'node:fs';
const [file, i] = process.argv.length > 3 ? process.argv.slice(2) : [new URL('./.out/results.json', import.meta.url), process.argv[2] ?? 0];
const all = JSON.parse(readFileSync(file, 'utf8'));
const r = all.at(Number(i));
const { timeline, screens, ...rest } = r;
console.log(JSON.stringify(rest, (k, v) => (typeof v === 'number' ? Math.round(v) : v)));
for (const [a, b, n] of timeline) console.log(String(a).padStart(6), String(b).padStart(6), String(b - a).padStart(6), n);
for (const [t, s] of screens) console.log(String(t).padStart(6), s);
