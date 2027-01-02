/*
 * A stand-in for a Supabase project, just big enough for the e2e sync test: email-code auth
 * (every code is 123456) and the PostgREST calls the app makes, running the real
 * supabase/schema.sql in PGlite with Supabase's roles and RLS. Run with: node e2e/fake-supabase.ts
 */
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { createHash, randomUUID } from 'node:crypto';
import { asUser as runAs, startServer } from '../src/sync/testServer.ts';

const PORT = Number(process.env['FAKE_SUPABASE_PORT'] ?? 54321);
const CODE = '123456';
// Addresses starting with demo- are accounts that were given this password (App Review's, scripts/app-store).
const PASSWORD = 'demo-password';
// The Google client ID the e2e build uses (playwright.config.ts).
const GOOGLE_CLIENT_ID = 'fake-client-id.apps.googleusercontent.com';

const pg = await startServer();

const b64url = (s: string) => Buffer.from(s).toString('base64url');
interface FakeUser {
  id: string;
  email: string;
  /** How they signed in, as Supabase reports it. */
  provider?: 'apple';
}
const sessions = new Map<string, FakeUser>();

// Sessions last 60 days (Supabase's are an hour): a test can move a page's clock weeks ahead
// (page.clock) and stay signed in.
const TOKEN_TTL_S = 60 * 86400;

function session(user: FakeUser) {
  const exp = Math.floor(Date.now() / 1000) + TOKEN_TTL_S;
  const token = [
    b64url('{"alg":"HS256","typ":"JWT"}'),
    b64url(JSON.stringify({ sub: user.id, email: user.email, role: 'authenticated', aud: 'authenticated', exp })),
    b64url('sig'),
  ].join('.');
  const refresh = randomUUID();
  sessions.set(token, user);
  sessions.set(`refresh:${refresh}`, user);
  const u = { id: user.id, email: user.email, aud: 'authenticated', role: 'authenticated', app_metadata: user.provider ? { provider: user.provider, providers: [user.provider] } : {}, user_metadata: {}, created_at: new Date().toISOString() };
  return { access_token: token, token_type: 'bearer', expires_in: TOKEN_TTL_S, expires_at: exp, refresh_token: refresh, user: u };
}

const userFor = (req: IncomingMessage) => sessions.get((req.headers.authorization ?? '').replace(/^Bearer /, ''));

async function body(req: IncomingMessage): Promise<Record<string, unknown>> {
  const chunks: Buffer[] = [];
  for await (const c of req) chunks.push(c as Buffer);
  const raw = Buffer.concat(chunks).toString('utf8');
  return raw ? (JSON.parse(raw) as Record<string, unknown>) : {};
}

function send(res: ServerResponse, status: number, data?: unknown) {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(data === undefined ? '' : JSON.stringify(data));
}

/** Runs `sql` as the request's user (or anon) inside one transaction, like PostgREST. */
async function asUser<T>(user: { id: string } | undefined, sql: string, params: unknown[]): Promise<T[]> {
  return runAs(pg, user?.id, async (tx) => (await tx.query<T>(sql, params)).rows);
}

const ident = (s: string) => {
  if (!/^[a-z_]+$/.test(s)) throw new Error(`bad identifier ${s}`);
  return s;
};

async function rest(req: IncomingMessage, res: ServerResponse, url: URL) {
  const user = userFor(req);
  const single = (req.headers.accept ?? '').includes('vnd.pgrst.object');
  const path = url.pathname.replace('/rest/v1/', '');
  let rows: Record<string, unknown>[];
  if (path.startsWith('rpc/')) {
    const fn = ident(path.slice(4));
    const args = await body(req);
    const names = Object.keys(args).map(ident);
    const call = `select * from public.${fn}(${names.map((n, i) => `${n} => $${i + 1}`).join(', ')})`;
    rows = await asUser(
      user,
      call,
      // Like PostgREST: a list of strings is a Postgres array (text[]); other objects are JSON.
      names.map((n) => {
        const v = args[n];
        if (Array.isArray(v) && v.length > 0 && v.every((x) => typeof x === 'string')) return v;
        if (Array.isArray(v) && v.length === 0 && !n.endsWith('_rows')) return v;
        return typeof v === 'object' && v !== null ? JSON.stringify(v) : v;
      }),
    );
    // Like PostgREST: a function returning a scalar answers with the bare value.
    const only = rows.length === 1 ? Object.keys(rows[0]!) : [];
    if (only.length === 1 && only[0] === fn) return send(res, 200, rows[0]![fn]);
  } else {
    const table = ident(path);
    const cols = (url.searchParams.get('select') ?? '*').split(',').map((c) => (c.trim() === '*' ? '*' : ident(c.trim())));
    const where: string[] = [];
    const params: unknown[] = [];
    for (const [k, v] of url.searchParams) {
      if (['select', 'order', 'limit'].includes(k)) continue;
      const list = /^in\.\((.*)\)$/.exec(v);
      if (list) {
        params.push(list[1]!.split(',').map((x) => x.replace(/^"|"$/g, '')));
        where.push(`${ident(k)} = any($${params.length})`);
        continue;
      }
      const m = /^(eq|gt)\.(.*)$/.exec(v);
      if (!m) throw new Error(`unsupported filter ${k}=${v}`);
      params.push(m[2]);
      where.push(`${ident(k)} ${m[1] === 'eq' ? '=' : '>'} $${params.length}`);
    }
    const order = url.searchParams.get('order');
    const limit = url.searchParams.get('limit');
    const sql = `select ${cols.join(', ')} from public.${table}${where.length ? ` where ${where.join(' and ')}` : ''}${order ? ` order by ${ident(order.split('.')[0]!)}` : ''}${limit ? ` limit ${Number(limit)}` : ''}`;
    rows = await asUser(user, sql, params);
  }
  if (single) {
    if (rows.length !== 1) return send(res, 406, { code: 'PGRST116', message: 'JSON object requested, multiple (or no) rows returned', details: null, hint: null });
    return send(res, 200, rows[0]);
  }
  send(res, 200, rows);
}

// Google and Apple sign-in: /authorize stands in for the provider's page and comes straight back with
// a one-time code for a new user (google-<n>@example.test, or an address hidden by Apple);
// /token?grant_type=pkce swaps it.
const oauthCodes = new Map<string, { user: FakeUser; challenge: string }>();
let oauthUsers = 0;

// In the isolated rehearsal the fixed test code is valid once per send.
// Both clients share the same server. A wrong code still uses its CAPTCHA.
const rehearsal = PORT === 0 && process.env['FAKE_SUPABASE_SIGN_IN_REHEARSAL'] === '1'
  ? { answers: new Set<string>(), pending: new Set<string>() }
  : null;

async function auth(req: IncomingMessage, res: ServerResponse, url: URL) {
  const path = url.pathname.replace('/auth/v1/', '');
  if (path === 'authorize') {
    const back = new URL(url.searchParams.get('redirect_to') ?? 'http://localhost/');
    const challenge = url.searchParams.get('code_challenge');
    const provider = url.searchParams.get('provider') ?? '';
    if (!['google', 'apple'].includes(provider) || !challenge || url.searchParams.get('code_challenge_method') !== 's256') {
      back.searchParams.set('error', 'invalid_request');
    } else {
      const user: FakeUser = provider === 'apple'
        ? { id: randomUUID(), email: `hidden${++oauthUsers}x${Date.now()}@privaterelay.appleid.com`, provider: 'apple' }
        : { id: randomUUID(), email: `google-${++oauthUsers}-${Date.now()}@example.test` };
      await pg.query('insert into auth.users (id, email) values ($1, $2)', [user.id, user.email]);
      const code = randomUUID();
      oauthCodes.set(code, { user, challenge });
      back.searchParams.set('code', code);
    }
    res.writeHead(302, { location: back.toString() });
    return res.end();
  }
  if (path === 'otp' || path === 'verify') {
    const { email, token, gotrue_meta_security } = (await body(req)) as {
      email: string; token?: string; gotrue_meta_security?: { captcha_token?: string };
    };
    if (rehearsal) {
      const answer = gotrue_meta_security?.captcha_token;
      if (!answer?.startsWith('synthetic-captcha-') || rehearsal.answers.has(answer)) {
        return send(res, 400, { error_code: 'captcha_failed', msg: 'Fresh verification required' });
      }
      rehearsal.answers.add(answer);
    }
    if (path === 'otp') {
      await pg.query('insert into auth.users (id, email) values ($1, $2) on conflict (email) do nothing', [randomUUID(), email.toLowerCase()]);
      // Test stand-in only: these accounts review the shared exercise library.
      if (email.toLowerCase().startsWith('library-admin-')) {
        await pg.query('insert into public.library_admins (user_id) select id from auth.users where email = $1 on conflict do nothing', [email.toLowerCase()]);
      }
      rehearsal?.pending.add(email.toLowerCase());
      return send(res, 200, {});
    }
    if (token !== CODE || (rehearsal && !rehearsal.pending.delete(email.toLowerCase()))) {
      return send(res, 403, { code: 'otp_expired', error_code: 'otp_expired', msg: 'Token has expired or is invalid' });
    }
    const u = (await pg.query<{ id: string; email: string }>('select id, email from auth.users where email = $1', [email.toLowerCase()])).rows[0];
    if (!u) return send(res, 400, { msg: 'no such user' });
    return send(res, 200, session(u));
  }
  if (path === 'token' && url.searchParams.get('grant_type') === 'id_token') {
    // Google's button: like Supabase, check the token is for our client and that its nonce is
    // the SHA-256 of the raw nonce sent alongside. (The stand-in token isn't signed.)
    const { provider, id_token, nonce } = (await body(req)) as { provider: string; id_token: string; nonce?: string };
    let claims: { aud?: string; email?: string; nonce?: string };
    try {
      claims = JSON.parse(Buffer.from(id_token.split('.')[1] ?? '', 'base64url').toString('utf8')) as typeof claims;
    } catch {
      return send(res, 400, { error_code: 'bad_jwt', msg: 'Bad ID token' });
    }
    if (provider !== 'google' || claims.aud !== GOOGLE_CLIENT_ID) return send(res, 400, { error_code: 'bad_jwt', msg: 'Unacceptable audience in id_token' });
    if (!nonce || createHash('sha256').update(nonce).digest('hex') !== claims.nonce) return send(res, 400, { error_code: 'bad_jwt', msg: 'Nonces mismatch' });
    if (!claims.email) return send(res, 400, { error_code: 'bad_jwt', msg: 'no email' });
    await pg.query('insert into auth.users (id, email) values ($1, $2) on conflict (email) do nothing', [randomUUID(), claims.email.toLowerCase()]);
    const u = (await pg.query<{ id: string; email: string }>('select id, email from auth.users where email = $1', [claims.email.toLowerCase()])).rows[0]!;
    return send(res, 200, session(u));
  }
  if (path === 'token' && url.searchParams.get('grant_type') === 'password') {
    const { email, password } = (await body(req)) as { email: string; password: string };
    const address = email.toLowerCase();
    if (!address.startsWith('demo-') || password !== PASSWORD) {
      return send(res, 400, { code: 'invalid_credentials', error_code: 'invalid_credentials', msg: 'Invalid login credentials' });
    }
    await pg.query('insert into auth.users (id, email) values ($1, $2) on conflict (email) do nothing', [randomUUID(), address]);
    const u = (await pg.query<{ id: string; email: string }>('select id, email from auth.users where email = $1', [address])).rows[0]!;
    return send(res, 200, session(u));
  }
  if (path === 'token' && url.searchParams.get('grant_type') === 'pkce') {
    const { auth_code, code_verifier } = (await body(req)) as { auth_code: string; code_verifier?: string };
    const issued = oauthCodes.get(auth_code);
    oauthCodes.delete(auth_code);
    if (!issued || !code_verifier) return send(res, 400, { error_code: 'flow_state_not_found', msg: 'invalid flow state' });
    if (createHash('sha256').update(code_verifier).digest('base64url') !== issued.challenge) {
      return send(res, 400, { error_code: 'bad_code_verifier', msg: 'invalid verifier' });
    }
    return send(res, 200, session(issued.user));
  }
  if (path === 'token') {
    const { refresh_token } = (await body(req)) as { refresh_token: string };
    const u = sessions.get(`refresh:${refresh_token}`);
    return u ? send(res, 200, session(u)) : send(res, 400, { error_code: 'refresh_token_not_found', msg: 'Invalid Refresh Token' });
  }
  if (path === 'user') {
    const u = userFor(req);
    return u ? send(res, 200, session(u).user) : send(res, 401, { msg: 'not signed in' });
  }
  if (path === 'logout') return send(res, 204);
  send(res, 404, { msg: `unknown auth endpoint ${path}` });
}

const server = createServer((req, res) => {
  res.setHeader('access-control-allow-origin', req.headers.origin ?? '*');
  res.setHeader('access-control-allow-methods', 'GET,POST,PATCH,DELETE,OPTIONS');
  res.setHeader('access-control-allow-headers', req.headers['access-control-request-headers'] ?? '*');
  if (req.method === 'OPTIONS') return send(res, 204);
  const url = new URL(req.url ?? '/', `http://localhost:${PORT}`);
  const handler = url.pathname.startsWith('/rest/v1/') ? rest : url.pathname.startsWith('/auth/v1/') ? auth : null;
  if (url.pathname === '/health') return send(res, 200, { ok: true });
  if (!handler) return send(res, 404, { message: 'not found' });
  handler(req, res, url).catch((e: unknown) => {
    const err = e as { message?: string; code?: string };
    send(res, 400, { message: err.message ?? String(e), code: err.code ?? 'P0001', details: null, hint: null });
  });
});

// The mixed-client rehearsal asks for a private, OS-assigned port. The
// normal Playwright launcher still supplies a fixed port and expects 'ready'.
server.listen({ port: PORT, host: PORT === 0 ? '127.0.0.1' : undefined }, () => {
  if (PORT === 0) {
    const address = server.address();
    if (!address || typeof address === 'string') throw new Error('missing local port');
    process.send?.(address.port);
    return;
  }
  console.log(`fake supabase on http://localhost:${PORT}`);
  process.send?.('ready');
});
if (PORT === 0 && process.connected) process.once('disconnect', () => server.close());
