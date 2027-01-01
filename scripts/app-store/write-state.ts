/*
 * Writes the made-up accounts for the simulator (see ios/AppStore/README.md).
 *   node scripts/app-store/write-state.ts <server.json> <now in ms>
 */
import { writeFileSync } from 'node:fs';
import { load } from './load.ts';

const [out, at] = process.argv.slice(2);
const now = Number(at);
if (!out || !Number.isSafeInteger(now)) throw new Error('Usage: node scripts/app-store/write-state.ts <server.json> <now in ms>');
const { buildDemo } = await load<typeof import('./demo-data')>('demo-data.ts');
const { syntheticState } = await load<typeof import('./synthetic-state')>('synthetic-state.ts');
writeFileSync(out, JSON.stringify(syntheticState(buildDemo(now), now)));
