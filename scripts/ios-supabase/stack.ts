import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { copyFile, mkdir, mkdtemp, realpath, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { isAbsolute, join, resolve } from 'node:path';
import { isDeepStrictEqual, promisify } from 'node:util';
import { setTimeout as delay } from 'node:timers/promises';

export const repo = resolve(import.meta.dirname, '../..');
export const cliVersion = '3.8.0';
export const expirySeconds = 30;
export const reuseSeconds = 10;

// Only throw this for runner diagnostics that contain no request or session data.
export class TestFailure extends Error {}

// No project ref, server URL or key is an input. The only supported
// destination is a new CLI stack with a private home and captured mail.
export interface LocalStack { api: string; mail: string; publicKey: string }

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

// Cloudflare's public test secrets. They answer without a widget and hold nothing private.
// https://developers.cloudflare.com/turnstile/troubleshooting/testing/
const turnstile = {
  passes: '1x0000000000000000000000000000000AA',
  fails: '2x0000000000000000000000000000000AA',
  spent: '3x0000000000000000000000000000000AA',
};

export interface AuthSettings {
  /** What Cloudflare answers to every check. Without it, Auth asks for none. */
  captcha?: keyof typeof turnstile;
  /** How long an access token works. The hosted default is an hour. */
  accessSeconds?: number;
}

/** Changes the running stack. Only this object ever uses the service key. */
export interface StackControl {
  /** Restarts the services with these Auth settings. Data, keys and ports stay. */
  configure(settings: AuthSettings): Promise<void>;
  /** Blocks an account, or lets it in again, as the dashboard does. */
  block(account: string, blocked: boolean): Promise<void>;
  /** Sets a password, as the dashboard does. */
  setPassword(account: string, password: string): Promise<void>;
  /** Lists an account that may keep a password, as the owner does in the SQL editor. */
  listPassword(account: string): Promise<void>;
  /** Runs one statement as the owner's role, the SQL editor's. */
  sql(statement: string): Promise<Record<string, unknown>[]>;
}

export function config(project: string, { captcha, accessSeconds = 3600 }: AuthSettings = {}) {
  const template = { content_path: './supabase/templates/code.html', subject: 'Workout verification' };
  return {
    project_id: project, experimental: { stack: { enabled: true } },
    db: { seed: { enabled: false } }, local_smtp: { enabled: true },
    auth: {
      jwt_expiry: accessSeconds,
      // The hosted defaults: https://supabase.com/docs/guides/auth/sessions
      enable_refresh_token_rotation: true, refresh_token_reuse_interval: reuseSeconds,
      ...(captcha && { captcha: { enabled: true, provider: 'turnstile', secret: turnstile[captcha] } }),
      // Both clients share one address, so the hourly and five-minute limits would stop the run.
      rate_limit: { email_sent: 100, sign_in_sign_ups: 300, token_verifications: 300, token_refresh: 600 },
      // Hosted projects don't confirm phone numbers by themselves. The CLI does, and then Auth
      // answers a signup for an existing address differently.
      sms: { enable_confirmations: true },
      email: {
        enable_confirmations: true, max_frequency: '1s', otp_length: 6,
        // A code has to outlive the restarts between two answers from Cloudflare.
        otp_expiry: captcha ? 300 : expirySeconds,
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

export async function withStack(run: (stack: LocalStack, scratch: string, control: StackControl) => Promise<void>) {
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
    const configure = (settings?: AuthSettings) => writeFile(join(dir, 'config.jsonc'), JSON.stringify(config(name, settings)));
    await configure();
    await writeFile(join(dir, 'templates', 'code.html'), '<p>Workout code {{ .Token }}</p>');
    await copyFile(join(repo, 'supabase/schema.sql'), join(dir, 'migrations/20261227000000_workouts.sql'));
    // Again, as when the owner upgrades a project by running the file once more.
    await copyFile(join(repo, 'supabase/schema.sql'), join(dir, 'migrations/20261227000001_workouts_again.sql'));
    const scope = ['--stack', name, '--workdir', scratch];
    console.log('Starting a fresh local Supabase stack with captured email');
    started = true;
    const start = () => command('start', 'start', '--runtime', 'native', '--eager',
      '--exclude', 'realtime,storage,functions,studio,analytics,pooler', ...scope);
    const status = () => command('status', 'status', '--env', ...scope);
    await start();
    const stack = localConnection(await status());
    async function admin(account: string, method: string, path: string, body: object) {
      const key = /^SERVICE_ROLE_KEY=(['"])([^'"]+)\1$/m.exec(await status())?.[2];
      if (!key || !/^[0-9a-f-]{36}$/.test(account)) throw new TestFailure('Could not change the account');
      const response = await fetch(stack.api + path, {
        method, redirect: 'error', signal: AbortSignal.timeout(5_000),
        headers: { apikey: key, Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      });
      await response.body?.cancel();
      if (!response.ok) throw new TestFailure('Could not change the account');
    }
    const user = (account: string, body: object) => admin(account, 'PUT', '/auth/v1/admin/users/' + account, body);
    await run(stack, scratch, {
      async configure(settings) {
        await configure(settings);
        await command('stop', 'stop', '--stack', name, '--workdir', scratch);
        await start();
        if (!isDeepStrictEqual(localConnection(await status()), stack)) throw new TestFailure('The restarted stack moved');
      },
      block: (account, blocked) => user(account, { ban_duration: blocked ? '24h' : 'none' }),
      setPassword: (account, password) => user(account, { password }),
      async sql(statement) {
        const output = await command('query', 'db', 'query', '--output-format', 'json', ...scope, statement);
        return output.startsWith('[') ? JSON.parse(output) : []; // Otherwise only the command's name, such as DO.
      },
      listPassword: account => admin(account, 'POST', '/rest/v1/password_accounts', { user_id: account }),
    });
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

interface Batch { messages: { ID: string; To: { Address: string }[] }[] }

// A message is consumed once per run. Never print the recipient, body or code.
export function inbox(mail: string) {
  const base = localOrigin(mail) + '/api/v1/';
  const seen = new Set<string>();
  async function read(path: string) {
    const response = await fetch(base + path, { redirect: 'error', signal: AbortSignal.timeout(5_000) });
    if (!response.ok) throw new TestFailure('Local mail lookup failed');
    return response.json();
  }
  // How many messages the address has had, read or not.
  const count = async (email: string) => (await read('messages') as Batch).messages
    .filter(({ To }) => To.some(to => to.Address === email)).length;
  const next = async (email: string) => {
    const until = Date.now() + 25_000;
    while (Date.now() < until) {
      const batch = await read('messages') as Batch;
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
  return Object.assign(next, { count });
}
