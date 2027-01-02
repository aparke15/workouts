import { describe, expect, it } from 'vitest';
import { handle } from '../../supabase/functions/apple-revoke/revoke.ts';

/*
 * The function against stand-ins for Supabase Auth and Apple, with a key made for the run. Apple's
 * side follows its REST docs (generate-and-validate-tokens, revoke-tokens). Nothing here has met Apple.
 */
const APP = 'com.example.app';
const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
const der = Buffer.from(await crypto.subtle.exportKey('pkcs8', pair.privateKey)).toString('base64');
const pem = `-----BEGIN PRIVATE KEY-----\n${der.match(/.{1,64}/g)!.join('\n')}\n-----END PRIVATE KEY-----\n`;
const ENV: Record<string, string> = {
  SUPABASE_URL: 'https://project.example.test', APPLE_TEAM_ID: 'TEAM000000', APPLE_KEY_ID: 'KEY0000000', APPLE_PRIVATE_KEY: pem, APPLE_APP_ID: APP,
};
const NOW = 1_800_000_000_000;

interface World {
  /** Apple's identifier for the person behind the code. */
  sub?: string;
  user?: Response;
  token?: Response;
  revoke?: Response;
}

const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status });

function world(w: World = {}) {
  const calls: { url: string; headers: Headers; form: URLSearchParams }[] = [];
  const send = (async (input, init) => {
    const url = String(input);
    calls.push({ url, headers: new Headers(init?.headers), form: new URLSearchParams(init?.body as URLSearchParams | undefined) });
    if (url.endsWith('/auth/v1/user')) return w.user ?? json(200, { id: 'u', identities: [{ provider: 'email', id: 'u' }, { provider: 'apple', identity_id: 'row', id: 'apple-1', identity_data: { sub: 'apple-1' } }] });
    if (url === 'https://appleid.apple.com/auth/token') {
      const claims = Buffer.from(JSON.stringify({ sub: w.sub ?? 'apple-1' })).toString('base64url');
      return w.token ?? json(200, { access_token: 'access', refresh_token: 'refresh-1', id_token: `h.${claims}.s` });
    }
    if (url === 'https://appleid.apple.com/auth/revoke') return w.revoke ?? new Response(null, { status: 200 });
    throw new Error(`unexpected ${url}`);
  }) as typeof fetch;
  return { calls, send, paths: () => calls.map((c) => new URL(c.url).pathname) };
}

const ask = (body: unknown = { code: 'code-1' }, headers: Record<string, string> = { authorization: 'Bearer session', apikey: 'public' }) =>
  new Request('https://project.example.test/functions/v1/apple-revoke', { method: 'POST', headers, body: JSON.stringify(body) });

async function run(w: World = {}, request = ask(), env = ENV) {
  const { send, calls, paths } = world(w);
  const reply = await handle(request, (name) => env[name], send, NOW);
  return { status: reply.status, body: (await reply.json()) as unknown, calls, paths: paths() };
}

describe('ending Apple access before an account is deleted', () => {
  it('swaps the code and revokes the refresh token, as the app that asked for it', async () => {
    const r = await run();
    expect([r.status, r.body]).toEqual([200, { revoked: true }]);
    expect(r.paths).toEqual(['/auth/v1/user', '/auth/token', '/auth/revoke']);
    expect(r.calls[0]!.headers.get('authorization')).toBe('Bearer session');
    const [, token, revoke] = r.calls;
    expect(Object.fromEntries(token!.form)).toMatchObject({ grant_type: 'authorization_code', code: 'code-1', client_id: APP });
    expect(Object.fromEntries(revoke!.form)).toMatchObject({ token: 'refresh-1', token_type_hint: 'refresh_token', client_id: APP });
  });

  it("signs Apple's client secret with the key, for this app and a short time", async () => {
    // Keys pasted into a dashboard often arrive with \n written out.
    const r = await run({}, ask(), { ...ENV, APPLE_PRIVATE_KEY: pem.replace(/\n/g, '\\n') });
    const [head, claims, signature] = r.calls[1]!.form.get('client_secret')!.split('.');
    const read = (part?: string) => JSON.parse(Buffer.from(part!, 'base64url').toString()) as unknown;
    expect(read(head)).toEqual({ alg: 'ES256', kid: 'KEY0000000' });
    expect(read(claims)).toEqual({ iss: 'TEAM000000', iat: NOW / 1000, exp: NOW / 1000 + 300, aud: 'https://appleid.apple.com', sub: APP });
    const valid = await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, pair.publicKey, Buffer.from(signature!, 'base64url'), Buffer.from(`${head}.${claims}`));
    expect(valid).toBe(true);
  });

  it("leaves another Apple Account's access alone", async () => {
    const r = await run({ sub: 'apple-2' });
    expect([r.status, r.body]).toEqual([200, { revoked: false }]);
    expect(r.paths).not.toContain('/auth/revoke');
  });

  it('never reaches Apple without a session that has an Apple identity', async () => {
    expect((await run({}, ask({ code: 'c' }, { apikey: 'public' }))).status).toBe(401);
    expect((await run({ user: json(403, { msg: 'bad jwt' }) })).status).toBe(401);
    const none = await run({ user: json(200, { id: 'u', identities: [{ provider: 'google', id: 'g' }] }) });
    expect([none.status, none.body, none.paths]).toEqual([400, { error: 'no_apple_identity' }, ['/auth/v1/user']]);
  });

  it('refuses a missing code, another method and a project without the secrets', async () => {
    for (const body of [{}, { code: '' }, { code: 7 }, { code: 'x'.repeat(1025) }, null]) {
      const r = await run({}, ask(body));
      expect([r.status, r.body, r.paths]).toEqual([400, { error: 'no_code' }, ['/auth/v1/user']]);
    }
    expect((await run({}, new Request('https://project.example.test/', { method: 'GET' }))).status).toBe(405);
    const bare = await run({}, ask(), { SUPABASE_URL: ENV['SUPABASE_URL']! });
    expect([bare.status, bare.paths]).toEqual([503, []]);
  });

  it("reports a refusal by Apple without passing on what Apple said", async () => {
    const used = await run({ token: json(400, { error: 'invalid_grant' }) });
    expect([used.status, used.body]).toEqual([502, { error: 'apple_refused_code' }]);
    const stuck = await run({ revoke: json(400, { error: 'invalid_client' }) });
    expect([stuck.status, stuck.body]).toEqual([502, { error: 'apple_refused_revoke' }]);
    const badKey = await run({}, ask(), { ...ENV, APPLE_PRIVATE_KEY: 'nonsense!' });
    expect([badKey.status, badKey.body]).toEqual([502, { error: 'unavailable' }]);
  });
});
