import { readFile, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { afterEach, expect, it, vi } from 'vitest';
import { cliEnvironment, cliVersion, config, inbox, localConnection, localOrigin, repo, withStack } from './stack.ts';

// Unit tests must never actually launch a CLI, even on a configured Mac.
const execute = vi.hoisted(() => vi.fn());
vi.mock('node:child_process', () => ({ execFile: execute }));

const api = 'http://127.0.0.1:51234';
const mail = 'http://127.0.0.1:51235';
const endpoints = `API_URL="${api}"\nMAILPIT_URL="${mail}"`;

afterEach(() => {
  execute.mockReset();
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

it('owns only its named stack and removes the temporary project after a client failure', async () => {
  vi.stubEnv('WORKOUT_SUPABASE_CLI', undefined);
  vi.stubEnv('WORKOUT_SUPABASE_CACHE', undefined);
  const commands: string[][] = [];
  execute.mockImplementation((_file, args: string[], _options, callback) => {
    commands.push(args);
    const stdout = args[0] === '--version' ? cliVersion : endpoints + '\nANON_KEY="fixture"';
    callback(null, { stdout });
  });
  let path = '';
  let name = '';
  await expect(withStack(async (stack, scratch) => {
    path = scratch;
    expect(stack).toEqual({ api, mail, publicKey: 'fixture' });
    const dir = join(scratch, 'supabase');
    const settings = JSON.parse(await readFile(join(dir, 'config.jsonc'), 'utf8'));
    name = settings.project_id;
    expect(name).toMatch(/^wg-[0-9a-f-]{36}$/);
    expect(await readFile(join(dir, 'migrations/20261227000000_workouts.sql')))
      .toEqual(await readFile(join(repo, 'supabase/schema.sql')));
    throw new Error('test interrupted');
  })).rejects.toThrow('test interrupted');
  expect(commands.map(args => args[0])).toEqual(['--version', 'start', 'status', 'stack']);
  for (const args of commands.slice(1)) {
    expect(args[args.indexOf('--stack') + 1]).toBe(name);
    expect(args[args.indexOf('--workdir') + 1]).toBe(path);
  }
  expect(commands[3]?.[1]).toBe('destroy');
  await expect(stat(path)).rejects.toMatchObject({ code: 'ENOENT' });
});

it('changes Auth on the same stack, and keeps the service key out of what clients get', async () => {
  vi.stubEnv('WORKOUT_SUPABASE_CLI', undefined);
  vi.stubEnv('WORKOUT_SUPABASE_CACHE', undefined);
  const commands: string[][] = [];
  let port = 51234;
  execute.mockImplementation((_file, args: string[], _options, callback) => {
    commands.push(args);
    callback(null, { stdout: args[0] === '--version' ? cliVersion
      : `API_URL='http://127.0.0.1:${port}'\nMAILPIT_URL='${mail}'\nANON_KEY='fixture'\nSERVICE_ROLE_KEY='private'` });
  });
  const send = vi.fn(async () => Response.json({}));
  vi.stubGlobal('fetch', send);
  const account = '7f0c2a4e-0000-4000-8000-000000000000';
  await withStack(async (stack, scratch, control) => {
    expect(JSON.stringify(stack)).not.toContain('private');
    const auth = async () => JSON.parse(await readFile(join(scratch, 'supabase/config.jsonc'), 'utf8')).auth;
    expect(await auth()).not.toHaveProperty('captcha');
    await control.configure({ captcha: 'spent' });
    expect(await auth()).toMatchObject({
      captcha: { enabled: true, provider: 'turnstile', secret: '3x0000000000000000000000000000000AA' },
      enable_refresh_token_rotation: true, refresh_token_reuse_interval: 10, jwt_expiry: 3600,
    });
    await control.block(account, true);
    expect(send).toHaveBeenCalledExactlyOnceWith(api + '/auth/v1/admin/users/' + account,
      expect.objectContaining({ method: 'PUT', redirect: 'error', body: '{"ban_duration":"24h"}' }));
    await expect(control.block('../settings', true)).rejects.toThrow('Could not change the account');
    port = 51240;
    await expect(control.configure({ accessSeconds: 8 })).rejects.toThrow('The restarted stack moved');
  });
  const name = commands[1]![commands[1]!.indexOf('--stack') + 1];
  for (const args of commands.slice(1)) expect(args[args.indexOf('--stack') + 1]).toBe(name);
  expect(commands.filter(args => args[0] === 'stop')).toHaveLength(2);
});

it('redacts CLI errors and cleans up even if startup only partially succeeds', async () => {
  vi.stubEnv('WORKOUT_SUPABASE_CLI', undefined);
  vi.stubEnv('WORKOUT_SUPABASE_CACHE', undefined);
  const client = vi.fn();
  const commands: string[] = [];
  execute.mockImplementation((_file, args: string[], _options, callback) => {
    commands.push(args[0]!);
    if (args[0] === 'start') {
      const failure = Object.assign(new Error('private CLI message'), {
        code: 1, stdout: 'private command output', stderr: 'private service settings',
      });
      callback(failure);
    } else callback(null, { stdout: cliVersion });
  });
  await expect(withStack(client)).rejects.toThrow(/^Local Supabase start failed \(1\)$/);
  expect(client).not.toHaveBeenCalled();
  expect(commands).toEqual(['--version', 'start', 'stack']);
});

it('uses only a local, high-port HTTP origin, never an external host or URL with credentials', () => {
  expect(localOrigin('http://localhost:12345/')).toBe('http://127.0.0.1:12345');
  expect(localOrigin(api)).toBe(api);
  for (const endpoint of [
    undefined, '', 'https://example.invalid', 'http://127.0.0.1.example.invalid:54321',
    'http://0.0.0.0:54321', 'http://127.0.0.1:80', 'http://localhost:65536',
    'http://127.0.0.1:12345@example.invalid', 'http://other@127.0.0.1:54321',
    api + '/project', api + '?override=1', api + '#fragment',
  ]) expect(() => localOrigin(endpoint)).toThrow('local service');
});

it('passes only public client configuration and requires a separate local inbox', () => {
  const status = [
    endpoints, 'DB_URL="private"', 'SERVICE_ROLE_KEY="private"', 'SECRET_KEY="private"', 'ANON_KEY="fixture"',
  ].join('\r\n');
  expect(localConnection(status)).toEqual({ api, mail, publicKey: 'fixture' });
  expect(localConnection(status.replaceAll('"', "'"))).toEqual({ api, mail, publicKey: 'fixture' });
  expect(localConnection(endpoints + '\nPUBLISHABLE_KEY="sb_publishable_fixture"').publicKey)
    .toBe('sb_publishable_fixture');
  for (const invalid of [
    status.replace(mail, api), status.replace(mail, 'https://example.invalid'),
    status.replace(api, 'https://example.invalid'), status.replace('ANON_KEY', 'UNRELATED'),
    status.replace('fixture', 'sb_secret_fixture'), status.replace('"fixture"', "'fixture\""),
  ]) expect(() => localConnection(invalid)).toThrow();
});

it('uses a new CLI home without inheriting account, mail or project settings', () => {
  const unrelated = [
    'SUPABASE_ACCESS_TOKEN', 'SUPABASE_DB_PASSWORD', 'SUPABASE_URL', 'SUPABASE_AUTH_SMTP_HOST',
    'VITE_SUPABASE_URL', 'VITE_SUPABASE_ANON_KEY', 'HTTP_PROXY', 'HTTPS_PROXY', 'DOCKER_HOST',
  ];
  for (const name of [...unrelated, 'SUPABASE_HOME']) vi.stubEnv(name, 'not-the-test-project');
  const env = cliEnvironment('private-test-home');
  expect(env.SUPABASE_HOME).toBe(join('private-test-home', '.supabase'));
  for (const name of unrelated) expect(env).not.toHaveProperty(name);
  const settings = config('wg-test');
  expect(settings.local_smtp.enabled).toBe(true);
  expect(settings.db.seed.enabled).toBe(false);
  expect(settings.auth.email.enable_confirmations).toBe(true);
  expect(settings.auth.email.template.confirmation).toEqual(settings.auth.email.template.magic_link);
});

it('matches the intended recipient, ignores old messages and disallows redirects', async () => {
  const address = 'owner@example.invalid';
  const messages = [
    { ID: 'unrelated', To: [{ Address: 'other@example.invalid' }] },
    { ID: 'signup', To: [{ Address: address }] },
    { ID: 'returning', To: [{ Address: address }] },
  ];
  const get = vi.fn(async (url: string, options: RequestInit) => {
    expect(options.redirect).toBe('error');
    if (url === mail + '/api/v1/messages') return Response.json({ messages });
    if (url === mail + '/api/v1/message/signup') return Response.json({ Text: 'Workout code 012345' });
    if (url === mail + '/api/v1/message/returning') return Response.json({ HTML: '<p>Workout code 987654</p>' });
    throw new Error('Unexpected mailbox or recipient');
  });
  vi.stubGlobal('fetch', get);
  const read = inbox(mail);
  await expect(read(address)).resolves.toBe('012345');
  await expect(read(address)).resolves.toBe('987654');
  expect(get).toHaveBeenCalledTimes(4);
});

it('rejects an unexpected email without echoing its contents', async () => {
  const address = 'owner@example.invalid';
  vi.stubGlobal('fetch', vi.fn()
    .mockResolvedValueOnce(Response.json({ messages: [{ ID: '1', To: [{ Address: address }] }] }))
    .mockResolvedValueOnce(Response.json({ Text: 'Something unrelated 012345' })));
  await expect(inbox(mail)(address)).rejects.toEqual(new Error('Local mail did not match the verification template'));
});
