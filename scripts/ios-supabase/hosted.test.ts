import { readFile } from 'node:fs/promises';
import { afterEach, expect, it, vi } from 'vitest';
import { START_TIMEOUT_MS, schemaSql, startServer } from '../../src/sync/testServer';
import { authReport, inspectExisting, inspectHosted, missingRoutes } from './hosted.ts';
import { webOrigin } from './deployment.ts';

const ref = 'abcdefghijklmnopqrst';
const name = 'workout-guy-verify-synthetic';
const site = 'https://test.example.org';
const token = 'sbp_fc_synthetic';
const project = { ref, name, status: 'ACTIVE_HEALTHY' };
const health = ['auth', 'db', 'rest'].map(name => ({ name, status: 'ACTIVE_HEALTHY' }));
const rpc = [...schemaSql().matchAll(/create (?:or replace )?function public\.([a-z_]+)\(/gi)];
const paths = { '/records': { get: {} }, '/account_records': { get: {} },
  ...Object.fromEntries(rpc.map(([, name]) => ['/rpc/' + name, { post: {} }])) };
const schema = {
  tables_present: true, rls_enabled: true, table_grants: true,
  read_policies: true, rpc_signatures: true, rpc_grants: true,
};
const auth = {
  disable_signup: false, external_email_enabled: true, mailer_autoconfirm: false,
  smtp_host: 'private.example.invalid', smtp_pass: 'private mail setting',
  mailer_templates_confirmation_content: 'Your code is {{ .Token }}',
  mailer_templates_magic_link_content: '<b>{{.Token}}</b>',
  mailer_otp_length: 8, mailer_otp_exp: 3600, smtp_max_frequency: 60, rate_limit_email_sent: 30,
  security_captcha_enabled: true, security_captcha_provider: 'turnstile',
  external_google_enabled: true, external_google_skip_nonce_check: false,
  site_url: site + '/', uri_allow_list: site + '/, ' + name + '://auth-callback',
  refresh_token_rotation_enabled: true, security_refresh_token_reuse_interval: 10,
};

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

const published = {
  url: 'https://' + ref + '.supabase.co', key: 'sb_publishable_fixture',
  google: 'fixture.apps.googleusercontent.com', turnstile: 'test-site-key',
};

function deploy(options: { page?: 'missing' | 'fallback' | 'old-script' | 'blocked-frame'; differentRef?: boolean;
  unhealthy?: boolean; mismatchedProject?: boolean } = {}) {
  const source = (body: string, type = 'application/javascript') => new Response(body, {
    headers: { 'Content-Type': type + '; charset=utf-8' },
  });
  const management = 'https://api.supabase.com/v1/projects/' + ref;
  const send = vi.fn(async (url: string, init: RequestInit) => {
    expect(init.redirect).toBe('error');
    const headers = new Headers(init.headers);
    if (url.startsWith(management)) {
      expect(headers.get('Authorization')).toBe('Bearer ' + token);
      expect(headers.has('apikey')).toBe(false);
      if (url === management) return Response.json({
        ...project, name: 'existing project', ref: options.mismatchedProject ? 'other' : ref,
      });
      if (url.endsWith('?services=auth,db,rest')) {
        return Response.json(health.map(service => ({ ...service, healthy: !options.unhealthy })));
      }
      if (url.endsWith('/read-only')) return Response.json([schema]);
      if (url.endsWith('/openapi?schema=public')) return Response.json({ paths });
      if (url.endsWith('/config/auth')) return Response.json({
        ...auth, site_url: webOrigin, external_google_client_id: published.google,
      });
      throw new Error('Unexpected Management API path');
    }
    expect(init.credentials).toBe('omit');
    expect(init.method).toBe('GET');
    expect(init.body).toBeUndefined();
    expect(headers.has('Authorization')).toBe(false);
    if (url === published.url + '/auth/v1/settings') {
      expect(headers.get('apikey')).toBe(published.key);
      return Response.json({ disable_signup: false, mailer_autoconfirm: false,
        external: { google: true, email: true }, other: 'private' });
    }
    expect(headers.has('apikey')).toBe(false);
    expect(new URL(url).origin).toBe(webOrigin);
    const path = new URL(url).pathname;
    if (path === '/') return source('<script src="/assets/index-Aa_1.js"></script>', 'text/html');
    if (path === '/assets/index-Aa_1.js') return source('["assets/runner-a.js", "assets/Welcome-b.js"]');
    if (path === '/assets/runner-a.js') {
      return source(JSON.stringify([options.differentRef ? site : published.url, published.key]));
    }
    if (path === '/assets/Welcome-b.js') return source(JSON.stringify([published.turnstile, published.google]));
    if (options.page === 'missing') return new Response('', { status: 404 });
    if (options.page === 'fallback') return source('<h1>App</h1>', 'text/html');
    if (path.endsWith('.js') && options.page === 'old-script') return source('outdated()');
    const file = path.endsWith('/') ? 'index.html' : path.split('/').pop();
    const type = path.endsWith('/') ? 'text/html' : path.endsWith('.js') ? 'application/javascript' : 'text/css';
    const asset = await readFile(new URL('../../public/iphone-verification/' + file, import.meta.url), 'utf8');
    const response = source(asset, type);
    const turnstile = 'https://challenges.cloudflare.com';
    response.headers.set('Content-Security-Policy', `script-src 'self' ${turnstile}; frame-src `
      + (options.page === 'blocked-frame' ? "'none'" : turnstile));
    return response;
  });
  vi.stubGlobal('fetch', send);
  return send;
}

it('checks only public app assets and Auth settings by default, even with an ambient management token', async () => {
  vi.stubEnv('SUPABASE_ACCESS_TOKEN', token);
  const send = deploy();
  const result = await inspectExisting(published);
  expect(result).toEqual({ managementChecked: false, checks: {
    publicEmail: true, publicGoogle: true, webTurnstileKey: true, verificationPage: true,
  } });
  expect(send.mock.calls.map(([url]) => new URL(url).pathname)).toEqual([
    '/', '/assets/index-Aa_1.js', '/assets/runner-a.js', '/assets/Welcome-b.js', '/auth/v1/settings',
    '/iphone-verification/', '/iphone-verification/verification.js', '/iphone-verification/verification.css',
  ]);
});

it.each(['missing', 'fallback', 'old-script', 'blocked-frame'] as const)('rejects a %s verification page', async page => {
  deploy({ page });
  expect((await inspectExisting(published)).checks.verificationPage).toBe(false);
});

it('keeps project tokens separate and never infers the iPhone callback from the server name', async () => {
  const send = deploy();
  const result = await inspectExisting(published, undefined, token);
  expect(result).toMatchObject({ managementChecked: true, callbackSchemeProvided: false, checks: {
    webDestination: true, iPhoneCallback: false, google: true, verificationPage: true, table_grants: true, apiRoutes: true,
  } });
  expect(send.mock.calls.filter(([, options]) => options.method === 'POST').map(([url]) => new URL(url).pathname))
    .toEqual(['/v1/projects/' + ref + '/database/query/read-only']);
  for (const value of [...Object.values(published), ref, token, 'private', name]) {
    expect(JSON.stringify(result)).not.toContain(value);
  }
  expect(await inspectExisting(published, name, token)).toMatchObject({ checks: { iPhoneCallback: true } });
});

it('requires the exact web Google client in the configured provider list', () => {
  const wrong = { ...auth, external_google_client_id: published.google + '.other' };
  expect(authReport(wrong, name, site, published.google).checks.google).toBe(false);
  const additional = { ...wrong, external_google_additional_client_ids: 'other, ' + published.google };
  expect(authReport(additional, name, site, published.google).checks.google).toBe(true);
});

it('stops before either Supabase API on malformed, privileged or mismatched public configuration', async () => {
  const send = deploy({ differentRef: true });
  for (const changes of [{ key: 'sb_secret_fixture' }, { url: published.url + '/other' }, { url: site }]) {
    await expect(inspectExisting({ ...published, ...changes }, undefined, token)).rejects.toThrow();
  }
  await expect(inspectExisting(published, undefined, 'sbp_unscoped')).rejects.toThrow();
  await expect(inspectExisting(published, 'scheme://host', token)).rejects.toThrow();
  expect(send).not.toHaveBeenCalled();
  await expect(inspectExisting(published, name, token)).rejects.toThrow('Web configuration mismatch');
  expect(send.mock.calls.every(([url]) => new URL(url).origin === webOrigin)).toBe(true);
});

it('requires the exact deployed project and healthy services before checking metadata', async () => {
  for (const options of [{ unhealthy: true }, { mismatchedProject: true }]) {
    const send = deploy(options);
    await expect(inspectExisting(published, name, token)).rejects.toThrow(/healthy|identity/);
    expect(send.mock.calls.some(([url]) => /database|config\/auth/.test(url))).toBe(false);
  }
});

it('reads only the pinned Management API routes and returns no provider values or rows', async () => {
  const requests: string[] = [];
  vi.stubEnv('VITE_SUPABASE_URL', 'https://unrelated.example.invalid');
  vi.stubEnv('SUPABASE_ACCESS_TOKEN', 'unrelated');
  vi.stubGlobal('fetch', vi.fn(async (url: string, options: RequestInit) => {
    requests.push(url);
    expect(options.redirect).toBe('error');
    expect(new Headers(options.headers).get('authorization')).toBe('Bearer ' + token);
    if (url.endsWith('read-only')) {
      expect(options.method).toBe('POST');
      expect(JSON.parse(String(options.body))).toEqual({
        query: await readFile(new URL('./hosted.sql', import.meta.url), 'utf8'),
      });
      return Response.json([{ ...schema, unrelated: 'private row' }], { status: 201 });
    }
    expect(options.method).toBe('GET');
    expect(options.body).toBeUndefined();
    if (url.endsWith('?services=auth,db,rest')) return Response.json(health);
    if (url.endsWith('/openapi?schema=public')) return Response.json({ paths });
    return Response.json(url.endsWith('/auth') ? auth : project);
  }));
  const result = await inspectHosted(ref, name, site, token);
  const root = 'https://api.supabase.com/v1/projects/' + ref;
  expect(requests).toEqual([root, root + '/health?services=auth,db,rest', root + '/database/query/read-only',
    root + '/database/openapi?schema=public', root + '/config/auth']);
  expect(Object.values(result.checks).every(v => v === true)).toBe(true);
  expect(result.policy).toEqual({ digits: 8, expirySeconds: 3600, resendSeconds: 60, emailsPerHour: 30, reuseSeconds: 10 });
  for (const value of [token, ref, 'private', site, name, 'Token']) expect(JSON.stringify(result)).not.toContain(value);
});

it('rejects missing services and flags a stale PostgREST route even when the function exists in SQL', async () => {
  const send = vi.fn().mockResolvedValueOnce(Response.json(project)).mockResolvedValueOnce(Response.json(health.slice(0, 2)));
  vi.stubGlobal('fetch', send);
  await expect(inspectHosted(ref, name, site, token)).rejects.toThrow('rest service is not confirmed healthy');
  expect(send).toHaveBeenCalledTimes(2);
  expect(missingRoutes({ paths: { ...paths, '/records': { post: {} }, '/rpc/push_records': { get: {} } } }))
    .toEqual(['/records', '/rpc/push_records']);
  expect(() => missingRoutes({})).toThrow('Invalid PostgREST');
});

it('rejects invalid targets and app keys before making a request', async () => {
  const send = vi.fn();
  vi.stubGlobal('fetch', send);
  for (const [projectRef, label, origin, access] of [
    [ref + '/..', name, site, token], [ref, 'workout-guy', site, token], [ref, name, 'https://workout-guy.pages.dev', token],
    [ref, name, 'https://other@workout-guy.pages.dev', token], [ref, name, site, 'sb_secret_fixture'],
    [ref, name, site, 'sb_publishable_fixture'], [ref, name, site, 'eyJfixture.anon.fake'],
    [ref, name, site, 'sbp_unscoped'], [ref, name, 'https://workout-guy.pages.dev.', token],
  ] as const) await expect(inspectHosted(projectRef, label, origin, access)).rejects.toThrow();
  expect(send).not.toHaveBeenCalled();
});

it('stops before SQL or Auth if the ref, name or health does not match', async () => {
  for (const changes of [{ ref: 'other' }, { name: 'other' }, { status: 'COMING_UP' }]) {
    const send = vi.fn().mockResolvedValue(Response.json({ ...project, ...changes }));
    vi.stubGlobal('fetch', send);
    await expect(inspectHosted(ref, name, site, token)).rejects.toThrow('No database or Auth configuration query');
    expect(send).toHaveBeenCalledTimes(1);
  }
});

it('rejects missing database evidence and masks service errors', async () => {
  for (const reply of [[], [{}], [{ ...schema, rpc_signatures: 'false' }], [schema, schema]]) {
    const send = vi.fn().mockResolvedValueOnce(Response.json(project))
      .mockResolvedValueOnce(Response.json(health)).mockResolvedValueOnce(Response.json(reply));
    vi.stubGlobal('fetch', send);
    await expect(inspectHosted(ref, name, site, token)).rejects.toThrow('Unexpected schema check response');
    expect(send).toHaveBeenCalledTimes(3);
  }
  vi.stubGlobal('fetch', vi.fn().mockResolvedValueOnce(new Response('private project information', { status: 403 })));
  await expect(inspectHosted(ref, name, site, token)).rejects.toThrow(/^Hosted project check returned HTTP 403\.$/);
  vi.stubGlobal('fetch', vi.fn().mockRejectedValueOnce(new Error('private connection details')));
  await expect(inspectHosted(ref, name, site, token)).rejects.toThrow(/^Hosted project check could not read the response\.$/);
});

it('flags link-only templates, unusable code lengths and a callback for another app', () => {
  const result = authReport({
    ...auth, mailer_templates_confirmation_content: '{{ .ConfirmationURL }}',
    mailer_templates_magic_link_content: '{{ .TokenHash }}', mailer_otp_length: 11,
    smtp_host: null, external_google_skip_nonce_check: true, security_captcha_provider: 'hcaptcha',
    uri_allow_list: name + '://auth-callback-extra,**', security_refresh_token_reuse_interval: null,
  }, name, undefined);
  expect(result.checks).toEqual({
    emailSignup: true, customMailTransport: false, confirmationCode: false, returningCode: false,
    compatibleDigits: false, emailTimings: true, turnstile: false, google: false,
    webDestination: false, iPhoneCallback: false, refreshRotation: false,
  });
  expect(Object.values(authReport({}, name, site).checks).every(v => v === false)).toBe(true);
});

it('checks the real schema in a read-only transaction and detects missing and overbroad grants', async () => {
  const sql = await readFile(new URL('./hosted.sql', import.meta.url), 'utf8');
  const pg = await startServer();
  try {
    const check = async () => (await pg.query(sql)).rows[0];
    await pg.exec("create role metadata_only nologin; begin read only; set local role metadata_only; set local search_path = ''");
    expect(await check()).toEqual(schema);
    await pg.exec('rollback');
    await pg.exec(`alter table public.records disable row level security;
      grant update(data) on public.account_records to authenticated;
      alter policy "owners read their records" on public.account_records using (true);
      grant execute on function public.my_spaces() to anon;`);
    expect(await check()).toEqual({ ...schema, rls_enabled: false, table_grants: false, read_policies: false, rpc_grants: false });
    await pg.exec('drop table public.library_admins; drop function public.remove_client(uuid);');
    expect(await check()).toMatchObject({ tables_present: false, rpc_signatures: false });
  } finally {
    await pg.close();
  }
}, START_TIMEOUT_MS);
