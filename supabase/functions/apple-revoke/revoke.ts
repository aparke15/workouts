/*
 * Ends Sign in with Apple's access for the signed-in person, right before they delete their account
 * (Apple's TN3194). The iPhone app sends the authorization code from Apple's sheet, seconds old. Apple
 * swaps it for a refresh token, and that is revoked at once. No Apple token is ever stored.
 *
 * It deletes nothing and never stands in the way: whatever it answers, the app goes on to delete the
 * account (delete_account in schema.sql).
 */
const APPLE = 'https://appleid.apple.com';
const SECRETS = ['SUPABASE_URL', 'APPLE_TEAM_ID', 'APPLE_KEY_ID', 'APPLE_PRIVATE_KEY', 'APPLE_APP_ID'] as const;

type Secrets = Record<(typeof SECRETS)[number], string>;

const answer = (status: number, body: { revoked: boolean } | { error: string }) =>
  new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });

const base64url = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const encode = (value: unknown) => base64url(new TextEncoder().encode(JSON.stringify(value)));

/** Apple's client secret: a JWT signed with our key, good for five minutes. */
export async function clientSecret(secrets: Secrets, now: number): Promise<string> {
  const pem = secrets.APPLE_PRIVATE_KEY.replace(/\\n/g, '\n').replace(/-----[A-Z ]+-----|\s/g, '');
  const key = await crypto.subtle.importKey(
    'pkcs8',
    Uint8Array.from(atob(pem), (c) => c.charCodeAt(0)),
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['sign'],
  );
  const iat = Math.floor(now / 1000);
  const claims = { iss: secrets.APPLE_TEAM_ID, iat, exp: iat + 300, aud: APPLE, sub: secrets.APPLE_APP_ID };
  const body = `${encode({ alg: 'ES256', kid: secrets.APPLE_KEY_ID })}.${encode(claims)}`;
  const signature = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, new TextEncoder().encode(body));
  return `${body}.${base64url(new Uint8Array(signature))}`;
}

/** Apple's identifier for the caller, or a refusal. The auth server checks the session. */
async function caller(request: Request, base: string, send: typeof fetch): Promise<string | Response> {
  const authorization = request.headers.get('authorization');
  const apikey = request.headers.get('apikey');
  if (!authorization || !apikey) return answer(401, { error: 'sign_in' });
  const reply = await send(`${base.replace(/\/$/, '')}/auth/v1/user`, { headers: { authorization, apikey } });
  if (reply.status === 401 || reply.status === 403) return answer(401, { error: 'sign_in' });
  if (!reply.ok) return answer(502, { error: 'auth_unavailable' });
  const user = (await reply.json()) as { identities?: { provider?: string; id?: string; identity_data?: { sub?: string } }[] };
  const apple = user.identities?.find((i) => i.provider === 'apple');
  return apple?.identity_data?.sub ?? apple?.id ?? answer(400, { error: 'no_apple_identity' });
}

/** Whose token it is. It came straight from Apple over TLS, so its signature needs no check. */
function subject(idToken: unknown): string | undefined {
  try {
    const part = (idToken as string).split('.')[1]!.replace(/-/g, '+').replace(/_/g, '/');
    return (JSON.parse(atob(part)) as { sub?: string }).sub;
  } catch {
    return undefined;
  }
}

export async function handle(request: Request, env: (name: string) => string | undefined, send: typeof fetch = fetch, now = Date.now()): Promise<Response> {
  if (request.method !== 'POST') return answer(405, { error: 'post_only' });
  const secrets = Object.fromEntries(SECRETS.map((name) => [name, env(name)?.trim() ?? ''])) as Secrets;
  if (SECRETS.some((name) => !secrets[name])) return answer(503, { error: 'not_set_up' });
  try {
    const person = await caller(request, secrets.SUPABASE_URL, send);
    if (person instanceof Response) return person;
    const body = (await request.json().catch(() => null)) as { code?: unknown } | null;
    const code = body?.code;
    if (typeof code !== 'string' || !code || code.length > 1024) return answer(400, { error: 'no_code' });

    const client = { client_id: secrets.APPLE_APP_ID, client_secret: await clientSecret(secrets, now) };
    const post = (path: string, fields: Record<string, string>) =>
      send(`${APPLE}/auth/${path}`, { method: 'POST', body: new URLSearchParams({ ...client, ...fields }) });

    const swapped = await post('token', { grant_type: 'authorization_code', code });
    if (!swapped.ok) return answer(502, { error: 'apple_refused_code' });
    const tokens = (await swapped.json()) as { refresh_token?: string; id_token?: string };
    // The sheet uses the phone's Apple Account, which may not be the one behind this account.
    if (subject(tokens.id_token) !== person) return answer(200, { revoked: false });
    if (!tokens.refresh_token) return answer(502, { error: 'no_token' });
    const revoked = await post('revoke', { token: tokens.refresh_token, token_type_hint: 'refresh_token' });
    return revoked.ok ? answer(200, { revoked: true }) : answer(502, { error: 'apple_refused_revoke' });
  } catch (e) {
    // The kind of failure only: a message could quote a key, a code or a token.
    console.error('apple-revoke failed', e instanceof Error ? e.name : typeof e);
    return answer(502, { error: 'unavailable' });
  }
}
