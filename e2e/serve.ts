/*
 * Everything the browser tests need, started at the same time: the stand-in Supabase, the synced
 * build, the build without sync, and a typecheck (which covers the specs). Playwright starts a list
 * of web servers one after another, so it waits for this one instead: once all four are done, the
 * port after theirs answers. Started by playwright.config.ts: node e2e/serve.ts <first port>
 */
import { fork, spawn, type ChildProcess } from 'node:child_process';
import { createServer } from 'node:http';
import { join } from 'node:path';

const first = Number(process.argv[2]);
if (!first) throw new Error('usage: node e2e/serve.ts <first port>');
const supabase = `http://localhost:${first + 2}`;
const contact = 'privacy@example.test';

const children: ChildProcess[] = [];
function fail(message: string): never {
  console.error(message);
  for (const child of children) child.kill();
  process.exit(1);
}

/** Runs a server from e2e/ until it reports that it's ready. It must stay up from then on. */
function server(file: string, args: string[], env: Record<string, string>): Promise<void> {
  const child = fork(join(import.meta.dirname, file), args, { env: { ...process.env, ...env } });
  children.push(child);
  child.on('exit', (code) => fail(`${file} ${args.join(' ')} stopped (${code})`));
  return new Promise((ready) => child.once('message', () => ready()));
}

function typecheck(): Promise<void> {
  const child = spawn(process.execPath, ['node_modules/typescript/bin/tsc', '-b'], { stdio: 'inherit' });
  children.push(child);
  return new Promise((done) => child.on('exit', (code) => (code === 0 ? done() : fail('typecheck failed'))));
}

await Promise.all([
  typecheck(),
  server('fake-supabase.ts', [], { FAKE_SUPABASE_PORT: String(first + 2) }),
  server('site.ts', ['dist', String(first)], {
    VITE_TURNSTILE_SITE_KEY: '', VITE_SUPABASE_URL: supabase, VITE_SUPABASE_ANON_KEY: 'fake-anon-key', VITE_GOOGLE_SIGN_IN: 'true', VITE_APPLE_SIGN_IN: 'true',
    VITE_GOOGLE_CLIENT_ID: 'fake-client-id.apps.googleusercontent.com', VITE_CONTACT_EMAIL: contact,
  }),
  // Built into its own folder, so the two builds don't overwrite each other.
  server('site.ts', ['dist-local', String(first + 1)], { VITE_SUPABASE_URL: '', VITE_SUPABASE_ANON_KEY: '', VITE_CONTACT_EMAIL: contact }),
]);
createServer((_, res) => res.end('ready')).listen(first + 3);
