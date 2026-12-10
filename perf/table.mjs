/* Medians by scenario: node perf/table.mjs <results.json>... */
import { readFileSync } from 'node:fs';
const med = (xs) => { const s = [...xs].sort((a, b) => a - b); return s.length ? (s[(s.length - 1) >> 1] + s[s.length >> 1]) / 2 : 0; };
const groups = new Map();
for (const f of process.argv.slice(2)) for (const r of JSON.parse(readFileSync(f, 'utf8'))) {
  const k = `${r.browser} ×${r.cpu} ${r.net} | ${r.scenario}`;
  (groups.get(k) ?? groups.set(k, []).get(k)).push(r);
}
console.log('| setup | what | n | total (min–max) | first | done | network | write | compute | render | req+pre | KB | server | longest task | goals redone | disturbed |');
console.log('|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|');
for (const [k, rs] of groups) {
  const m = (f) => Math.round(med(rs.map(f)));
  const t = rs.map((r) => Math.round(r.total));
  console.log(`| ${k} | ${rs.length} | ${m((r) => r.total)} (${Math.min(...t)}–${Math.max(...t)}) | ${m((r) => r.first)} | ${rs[0].done ? m((r) => r.done) : ''} | ${m((r) => r.split.network)} | ${m((r) => r.split.write)} | ${m((r) => r.split.compute)} | ${m((r) => r.split.render)} | ${m((r) => r.requests)}+${m((r) => r.preflights)} | ${m((r) => r.kb)} | ${m((r) => r.server)} | ${m((r) => r.longest)} | ${rs[0].regenerate ? m((r) => r.regenerate.ms) : ''} | ${rs.filter((r) => r.others >= 1).length} |`);
}
