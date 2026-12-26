/*
 * Builds the app for the browser tests into a folder and serves it. The build is skipped if the
 * folder already holds one of the same files and settings: editing only specs shouldn't cost a
 * rebuild every run. CI always builds. Started by e2e/serve.ts: node e2e/site.ts dist 4173
 */
import { createHash } from 'node:crypto';
import { existsSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { build, preview } from 'vite';

const [outDir, port] = process.argv.slice(2);
if (!outDir || !port) throw new Error('usage: node e2e/site.ts <outDir> <port>');

/** Everything a build reads: the app, its config and dependencies, and the VITE_ settings. */
function fingerprint(): string {
  const hash = createHash('sha256');
  const add = (path: string) => {
    if (statSync(path).isDirectory()) {
      for (const name of readdirSync(path).sort()) add(join(path, name));
      return;
    }
    hash.update(`\0${path}\0`);
    // Published media (65 MB) is named after a hash of its contents, so the name is enough.
    const hashedName = /[\\/]exercise-media[\\/].+\.[\da-f]{16}\.\w+$/.test(path);
    hash.update(hashedName ? String(statSync(path).size) : readFileSync(path));
  };
  const env = readdirSync('.').filter((name) => name.startsWith('.env')).sort();
  for (const path of ['src', 'public', 'index.html', 'vite.config.ts', 'tsconfig.json', 'package.json', 'pnpm-lock.yaml', ...env]) add(path);
  for (const key of Object.keys(process.env).filter((name) => name.startsWith('VITE_')).sort()) hash.update(`\0${key}=${process.env[key]}`);
  return hash.digest('hex');
}

// Vite empties the folder before it builds, so any other build, or one cut short, leaves no stamp.
const stamp = join(outDir, '.e2e-build');
const wanted = fingerprint();
if (!process.env['CI'] && existsSync(stamp) && readFileSync(stamp, 'utf8') === wanted) {
  console.log(`${outDir} is up to date`);
} else {
  await build({ build: { outDir } });
  writeFileSync(stamp, wanted);
}

await preview({ build: { outDir }, preview: { port: Number(port), strictPort: true } });
process.send?.('ready');
