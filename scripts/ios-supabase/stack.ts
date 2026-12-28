import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { copyFile, mkdir, mkdtemp, readFile, realpath, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { isAbsolute, join, resolve } from 'node:path';
import { promisify } from 'node:util';
import { setTimeout as delay } from 'node:timers/promises';

export const repo = resolve(import.meta.dirname, '../..');
export const cliVersion = '3.8.0';
export const expirySeconds = 30;

// Only throw this for runner diagnostics that contain no request or session data.
export class TestFailure extends Error {}

// No project ref, server URL or key is an input. The only supported
// destination is a new CLI stack with a private home and captured mail.
export interface LocalStack { api: string; mail: string; publicKey: string }
export type Scenario = 'workouts' | 'goals';

export function localOrigin(raw: string | undefined): string {
  const match = /^http:\/\/(?:127\.0\.0\.1|localhost):([1-9][0-9]{0,4})\/?$/.exec(raw ?? '');
  if (!match || Number(match[1]) < 1024 || Number(match[1]) > 65535) throw new TestFailure('Expected a local service');
  return 'http://127.0.0.1:' + match[1];
}

export function localConnection(output: string): LocalStack {
  const values = new Map<string, string>();
  for (const line of output.split(/\r?\n/)) {
    // Native CLI 3.8.0 emits single-quoted values. Never evaluate the shell output.
    const pair = /^([A-Z_0-9]+)=(['"])([^'"]*)\2$/.exec(line);
    if (pair) values.set(pair[1]!, pair[3]!);
  }
  const api = localOrigin(values.get('API_URL'));
  const mail = localOrigin(values.get('MAILPIT_URL') ?? values.get('INBUCKET_URL'));
  const publicKey = values.get('ANON_KEY') ?? values.get('PUBLISHABLE_KEY');
  if (!publicKey || publicKey.startsWith('sb_secret_') || api === mail) throw new TestFailure('Missing local client configuration');
  return { api, mail, publicKey };
}

export function config(project: string) {
  const template = { content_path: './supabase/templates/code.html', subject: 'Workout verification' };
  return {
    project_id: project, experimental: { stack: { enabled: true } },
    db: { seed: { enabled: false } }, local_smtp: { enabled: true },
    auth: {
      rate_limit: { email_sent: 100 },
      email: {
        enable_confirmations: true, max_frequency: '1s', otp_length: 6, otp_expiry: expirySeconds,
        template: { confirmation: template, magic_link: template },
      },
    },
  };
}

export function cliEnvironment(home: string): NodeJS.ProcessEnv {
  // Do not inherit user auth, service URLs, SMTP, Docker contexts or proxy settings.
  return {
    PATH: process.env.PATH, HOME: home, TMPDIR: tmpdir(), LANG: 'en_US.UTF-8',
    SUPABASE_HOME: join(home, '.supabase'), SUPABASE_EXPERIMENTAL_STACK_ENABLED: '1',
    SUPABASE_TELEMETRY_DISABLED: '1', DO_NOT_TRACK: '1', NO_COLOR: '1',
  };
}

// Derive readiness from the two clients in this checkout. A flag stating
// that a version is ready cannot substitute for a missing or older client.
export async function goalMigration() {
  const { rehearsalSQL } = await import('../../src/sync/goal-draft/install.ts');
  const { webProtocol } = await import('../../src/sync/goal-draft/version.ts');
  const swift = await readFile(join(repo, 'ios/WorkoutKit/Sources/WorkoutDomain/ManualGoals.swift'), 'utf8');
  const versions = [...swift.matchAll(/^\s*package static let protocolVersion: Int = ([0-9]+)\s*$/gm)];
  if (versions.length !== 1) throw new TestFailure('Missing iPhone goal protocol');
  return rehearsalSQL({ web: webProtocol, iphone: Number(versions[0]![1]) });
}

export async function withStack(run: (stack: LocalStack, scratch: string) => Promise<void>, scenario: Scenario = 'workouts') {
  const cli = process.env.WORKOUT_SUPABASE_CLI || 'supabase';
  if (cli !== 'supabase' && !isAbsolute(cli)) throw new TestFailure('Set WORKOUT_SUPABASE_CLI to an absolute executable path');
  const scratch = await mkdtemp(join(tmpdir(), 'workout-isolated-'));
  const name = 'wg-' + randomUUID();
  const env = cliEnvironment(scratch);
  const dir = join(scratch, 'supabase');
  async function command(step: string, ...args: string[]) {
    try {
      const result = await promisify(execFile)(cli, args, {
        cwd: scratch, env, timeout: 360_000, maxBuffer: 8 * 1024 * 1024, encoding: 'utf8',
      });
      return result.stdout;
    } catch (error) {
      // CLI stdout and stderr can both contain database credentials.
      const code = (error as NodeJS.ErrnoException).code;
      throw new TestFailure(`Local Supabase ${step} failed (${code ?? 'no exit status'})`);
    }
  }
  let started = false;
  try {
    if ((await command('version', '--version')).trim() !== cliVersion) throw new TestFailure('Use Supabase CLI ' + cliVersion);
    if (process.env.WORKOUT_SUPABASE_CACHE) {
      // Only the CLI's verified download cache may be shared between runs.
      const cache = await realpath(process.env.WORKOUT_SUPABASE_CACHE);
      await mkdir(env.SUPABASE_HOME!, { recursive: true });
      await symlink(cache, join(env.SUPABASE_HOME!, 'cache'), 'dir');
    }
    await mkdir(join(dir, 'templates'), { recursive: true });
    await mkdir(join(dir, 'migrations'));
    await writeFile(join(dir, 'config.jsonc'), JSON.stringify(config(name)));
    await writeFile(join(dir, 'templates', 'code.html'), '<p>Workout code {{ .Token }}</p>');
    await copyFile(join(repo, 'supabase/schema.sql'), join(dir, 'migrations/20261227000000_workouts.sql'));
    if (scenario === 'goals') {
      await writeFile(join(dir, 'migrations/20261227000001_goals.sql'), await goalMigration());
    }
    const scope = ['--stack', name, '--workdir', scratch];
    console.log('Starting a fresh local Supabase stack with captured email');
    started = true;
    await command('start', 'start', '--runtime', 'native', '--eager',
      '--exclude', 'realtime,storage,functions,studio,analytics,pooler', ...scope);
    const stack = localConnection(await command('status', 'status', '--env', ...scope));
    await run(stack, scratch);
  } finally {
    if (started) {
      try {
        await command('cleanup', 'stack', 'destroy', '--stack', name, '--workdir', scratch, '--yes');
        console.log('Removed the isolated stack');
      } catch {
        // Keep the private home so this particular stack can be stopped safely.
        throw new TestFailure(`Check cleanup for ${name} in ${scratch} (SUPABASE_HOME=${env.SUPABASE_HOME})`);
      }
    }
    await rm(scratch, { recursive: true, force: true });
  }
}

// A message is consumed once per run. Never print the recipient, body or code.
export function inbox(mail: string) {
  const base = localOrigin(mail) + '/api/v1/';
  const seen = new Set<string>();
  async function read(path: string) {
    const response = await fetch(base + path, { redirect: 'error', signal: AbortSignal.timeout(5_000) });
    if (!response.ok) throw new TestFailure('Local mail lookup failed');
    return response.json();
  }
  return async (email: string) => {
    const until = Date.now() + 25_000;
    while (Date.now() < until) {
      const batch = await read('messages') as { messages: { ID: string; To: { Address: string }[] }[] };
      for (const { ID, To } of batch.messages) {
        if (seen.has(ID) || !To.some(to => to.Address === email)) continue;
        const { Text, HTML } = await read('message/' + encodeURIComponent(ID)) as { Text: string; HTML: string };
        const code = /Workout code\s+(\d{6})\b/.exec(Text || HTML)?.[1];
        if (!code) throw new TestFailure('Local mail did not match the verification template');
        seen.add(ID);
        return code;
      }
      await delay(200);
    }
    throw new TestFailure('No verification arrived in the isolated mailbox');
  };
}
