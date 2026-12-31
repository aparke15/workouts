// Opt-in, read-only checks. No project links, user sessions, sign-in
// requests or migrations. A deployed app requires explicit opt-in.
import { readFile } from 'node:fs/promises';
import { CheckError, checkDeployment, webOrigin, type PublicSettings } from './deployment.ts';

type Settings = Record<string, unknown>;
const schemaChecks = ['tables_present', 'rls_enabled', 'table_grants', 'read_policies', 'rpc_signatures', 'rpc_grants'];
const healthPath = '/health?services=auth,db,rest';
const openApiPath = '/database/openapi?schema=public';
const procedures = [
  'my_account_type', 'set_account_type', 'my_spaces', 'create_space', 'join_space', 'new_invite_code',
  'remove_client', 'push_records', 'push_account_records', 'my_body_shares', 'my_check_in_shares',
  'set_body_share', 'set_check_in_share', 'shared_body_entries', 'shared_check_ins', 'depart_space',
];

// A function can exist in PostgreSQL before the HTTP schema cache sees it.
export function missingRoutes(spec: unknown): string[] {
  const paths = (spec as { paths?: Record<string, Settings> })?.paths;
  if (!paths || typeof paths !== 'object' || Array.isArray(paths)) {
    throw new CheckError('Invalid PostgREST specification.');
  }
  return ['/records', '/account_records', ...procedures.map(p => '/rpc/' + p)].filter(path => {
    const operation = paths[path]?.[path.startsWith('/rpc/') ? 'post' : 'get'];
    return !operation || typeof operation !== 'object' || Array.isArray(operation);
  });
}

function target(ref: string, name: string, site?: string) {
  if (!/^[a-z]{20}$/.test(ref) || !/^workout-guy-verify-[a-z0-9][a-z0-9-]{0,44}$/.test(name)) {
    throw new CheckError('Specify the disposable project ref and its exact workout-guy-verify-… name.');
  }
  if (site !== undefined) {
    let url: URL;
    try { url = new URL(site); } catch { throw new CheckError('Expected an HTTPS test origin.'); }
    if (site !== url.origin || url.protocol !== 'https:' || url.port || url.hostname === 'workout-guy.pages.dev'
      || !url.hostname.includes('.') || url.hostname.endsWith('.') || url.hostname.endsWith('.invalid')) {
      throw new CheckError('Use a separate HTTPS test origin without a path.');
    }
  }
}

function nonnegativeInteger(value: unknown) {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : null;
}

export function authReport(config: Settings, scheme: string | undefined, site?: string, googleClient?: string) {
  const template = (value: unknown) => typeof value === 'string' && /\{\{\s*\.Token\s*\}\}/.test(value);
  const sites = typeof config.uri_allow_list === 'string' ? config.uri_allow_list.split(',').map(s => s.trim()) : [];
  const clients = [config.external_google_client_id, config.external_google_additional_client_ids]
    .flatMap(value => typeof value === 'string' ? value.split(',').map(id => id.trim()) : []);
  const length = nonnegativeInteger(config.mailer_otp_length);
  const rotation = nonnegativeInteger(config.security_refresh_token_reuse_interval);
  const expires = nonnegativeInteger(config.mailer_otp_exp);
  const resend = nonnegativeInteger(config.smtp_max_frequency);
  const limit = nonnegativeInteger(config.rate_limit_email_sent);
  // Only report known booleans and numbers. The full Auth configuration can
  // contain provider settings, templates and addresses, even on read-only calls.
  return {
    checks: {
      emailSignup: config.external_email_enabled === true && config.disable_signup === false
        && config.mailer_autoconfirm === false,
      customMailTransport: (typeof config.smtp_host === 'string' && !!config.smtp_host.trim())
        || config.hook_send_email_enabled === true,
      confirmationCode: template(config.mailer_templates_confirmation_content),
      returningCode: template(config.mailer_templates_magic_link_content),
      compatibleDigits: length !== null && length >= 6 && length <= 10,
      emailTimings: expires !== null && expires > 0 && resend !== null && limit !== null && limit > 0,
      turnstile: config.security_captcha_enabled === true && config.security_captcha_provider === 'turnstile',
      google: config.external_google_enabled === true && config.external_google_skip_nonce_check === false
        && (googleClient === undefined || clients.includes(googleClient)),
      webDestination: !!site && (config.site_url === site || config.site_url === site + '/'),
      iPhoneCallback: !!scheme && sites.includes(scheme + '://auth-callback'),
      refreshRotation: config.refresh_token_rotation_enabled === true && rotation !== null,
    },
    policy: { digits: length, expirySeconds: expires, resendSeconds: resend, emailsPerHour: limit, reuseSeconds: rotation },
  };
}

export async function inspectHosted(ref: string, name: string, site: string | undefined, token: string) {
  target(ref, name, site);
  validateToken(token);
  return inspectMetadata({ ref, site, scheme: name, expectedName: name }, token);
}

function validateToken(token: string) {
  if (!/^sbp_fc[!-~]+$/.test(token)) throw new CheckError('A scoped Supabase access token is required on stdin.');
}

export async function inspectExisting(config: PublicSettings, scheme?: string, token?: string) {
  if (token !== undefined) validateToken(token);
  if (scheme !== undefined && !/^[a-z][a-z0-9+.-]*$/.test(scheme)) {
    throw new CheckError('Expected an iPhone callback scheme without a path.');
  }
  const { ref, checks } = await checkDeployment(config);
  if (token === undefined) return { managementChecked: false, checks };
  const metadata = await inspectMetadata({ ref, site: webOrigin, scheme, googleClient: config.google }, token);
  return {
    managementChecked: true, callbackSchemeProvided: !!scheme,
    ...metadata, checks: { ...checks, ...metadata.checks },
  };
}

interface Target {
  ref: string;
  site?: string;
  expectedName?: string;
  scheme?: string;
  googleClient?: string;
}

async function inspectMetadata({ ref, site, scheme, expectedName, googleClient }: Target, token: string) {
  async function read(path: '' | '/config/auth' | '/database/query/read-only' | typeof healthPath | typeof openApiPath) {
    const sql = path === '/database/query/read-only';
    const query = sql ? await readFile(new URL('./hosted.sql', import.meta.url), 'utf8') : undefined;
    try {
      const response = await fetch('https://api.supabase.com/v1/projects/' + ref + path, {
        method: sql ? 'POST' : 'GET', redirect: 'error', signal: AbortSignal.timeout(20_000),
        headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
        body: sql ? JSON.stringify({ query }) : undefined,
      });
      if (!response.ok) throw new CheckError(`Hosted ${path || 'project'} check returned HTTP ${response.status}.`);
      return await response.json() as unknown;
    } catch (error) {
      if (error instanceof CheckError) throw error;
      throw new CheckError(`Hosted ${path || 'project'} check could not read the response.`);
    }
  }
  const project = await read('') as Settings;
  if (project?.ref !== ref || (expectedName !== undefined && project.name !== expectedName)
    || project.status !== 'ACTIVE_HEALTHY') {
    throw new CheckError('The project identity or status did not match. No database or Auth configuration query was sent.');
  }
  const health = await read(healthPath);
  for (const name of ['auth', 'db', 'rest']) {
    if (!Array.isArray(health) || !health.some(service => service?.name === name && service.healthy !== false
      && service.status === 'ACTIVE_HEALTHY')) {
      throw new CheckError(`Hosted ${name} service is not confirmed healthy.`);
    }
  }
  const rows = await read('/database/query/read-only');
  if (!Array.isArray(rows) || rows.length !== 1 || schemaChecks.some(key => typeof rows[0]?.[key] !== 'boolean')) {
    throw new CheckError('Unexpected schema check response.');
  }
  const schema = Object.fromEntries(schemaChecks.map(key => [key, rows[0][key] as boolean]));
  const missing = missingRoutes(await read(openApiPath));
  const auth = authReport(await read('/config/auth') as Settings, scheme, site, googleClient);
  return { checks: { ...schema, apiRoutes: missing.length === 0, ...auth.checks }, missing, policy: auth.policy };
}

async function readToken() {
  if (process.stdin.isTTY) throw new CheckError('Pipe a short-lived, project-scoped read token through stdin.');
  let token = '';
  for await (const chunk of process.stdin) {
    token += chunk;
    if (token.length > 4096) throw new CheckError('Expected a single access token.');
  }
  return token.trim();
}

async function run() {
  const [ref, name, site, ...extra] = process.argv.slice(2);
  if (ref === '--existing-read-only') {
    if (site !== undefined || (name !== undefined && name !== '--with-management')) {
      throw new CheckError('Usage: pnpm ios:supabase:hosted --existing-read-only [--with-management]');
    }
    return inspectExisting({
      url: process.env.VITE_SUPABASE_URL, key: process.env.VITE_SUPABASE_ANON_KEY,
      turnstile: process.env.VITE_TURNSTILE_SITE_KEY, google: process.env.VITE_GOOGLE_CLIENT_ID,
    }, process.env.WorkoutSyncCallbackScheme, name ? await readToken() : undefined);
  }
  if (!ref || !name || extra.length) {
    throw new CheckError('Usage: pnpm ios:supabase:hosted <ref> <test-project-name> [https://test-host]');
  }
  target(ref, name, site);
  return inspectHosted(ref, name, site, await readToken());
}

if (import.meta.main) {
  try {
    const report = await run();
    console.log(JSON.stringify(report, null, 2));
    // A completed inspection with missing prerequisites is different from
    // an API failure. Neither result certifies an actual sign-in.
    if (Object.values(report.checks).includes(false)) process.exitCode = 2;
  } catch (error) {
    console.error(error instanceof CheckError ? error.message : 'Hosted preflight was unable to finish.');
    process.exitCode = 1;
  }
}
