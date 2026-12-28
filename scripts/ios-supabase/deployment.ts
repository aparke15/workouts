import { readFile } from 'node:fs/promises';

export const webOrigin = 'https://workout-guy.pages.dev';
export class CheckError extends Error {}

// Do not follow redirects, execute downloaded JS, start a session or read a
// local user's storage. The app's public key goes only to its Auth endpoint.
async function get(url: string, key?: string) {
  try {
    return await fetch(url, {
      method: 'GET', credentials: 'omit', redirect: 'error', signal: AbortSignal.timeout(15_000),
      headers: key ? { apikey: key, Accept: 'application/json' } : undefined,
    });
  } catch {
    throw new CheckError('Unable to read the public deployment.');
  }
}

// Restrict discovery to the entry script and this app's Vite chunks.
// A renamed chunk needs an explicit update before the check can proceed.
async function script(source: string, pattern: RegExp) {
  const files = new Set([...source.matchAll(pattern)].map(match => match[1]));
  const [path] = files;
  if (files.size !== 1 || !path) throw new CheckError('Cannot identify the current web build.');
  const response = await get(webOrigin + '/' + path);
  if (!response.ok || !response.headers.get('content-type')?.includes('javascript')) {
    throw new CheckError('Unable to read the web build script.');
  }
  return response.text();
}

function includesLiteral(code: string, value?: string) {
  return !!value && ['"', "'", '`'].some(quote => code.includes(quote + value + quote));
}

async function verificationPage() {
  for (const [file, type] of [
    ['index.html', 'text/html'], ['verification.js', 'javascript'], ['verification.css', 'text/css'],
  ] as const) {
    const response = await get(webOrigin + '/iphone-verification/' + (file === 'index.html' ? '' : file));
    if (!response.ok || !response.headers.get('content-type')?.includes(type)) return false;
    if (file === 'index.html') {
      // Check the two explicit Turnstile permissions emitted by vite.config.ts.
      const policy = response.headers.get('content-security-policy')?.split(';').map(s => s.trim().split(/\s+/));
      for (const directive of ['script-src', 'frame-src']) {
        const sources = policy?.find(parts => parts[0] === directive);
        if (!sources?.includes('https://challenges.cloudflare.com')) return false;
      }
    }
    const expected = await readFile(new URL('../../public/iphone-verification/' + file, import.meta.url), 'utf8');
    if ((await response.text()).replaceAll('\r\n', '\n') !== expected.replaceAll('\r\n', '\n')) return false;
  }
  return true;
}

export interface PublicSettings {
  url?: string;
  key?: string;
  turnstile?: string;
  google?: string;
}

// The target must independently match the public configuration of the
// deployed app. No project reference or preview hostname from CLI arguments.
export async function checkDeployment({ url, key, turnstile, google }: PublicSettings) {
  const ref = /^https:\/\/([a-z]{20})\.supabase\.co\/?$/.exec(url ?? '')?.[1];
  if (!ref || !key || !/^sb_publishable_[a-zA-Z0-9_-]+$/.test(key)) {
    throw new CheckError('Expected the Workout Guy public Supabase URL and publishable key.');
  }
  const root = await get(webOrigin + '/');
  if (!root.ok) throw new CheckError('Could not read the Workout Guy website.');
  const entry = await script(await root.text(), /src="\/(assets\/index-[\w-]+\.js)"/g);
  const sync = await script(entry, /\b(assets\/runner-[\w-]+\.js)\b/g);
  const origin = 'https://' + ref + '.supabase.co';
  if (!(includesLiteral(sync, origin) || includesLiteral(sync, origin + '/')) || !includesLiteral(sync, key)) {
    throw new CheckError('Web configuration mismatch. Stopped before contacting Supabase.');
  }
  const welcome = await script(entry, /\b(assets\/Welcome-[\w-]+\.js)\b/g);
  const response = await get(origin + '/auth/v1/settings', key);
  if (!response.ok) throw new CheckError('Public Auth settings unavailable.');
  const settings = await response.json().catch(() => null);
  return {
    ref,
    checks: {
      publicEmail: settings?.external?.email === true && settings?.disable_signup === false
        && settings?.mailer_autoconfirm === false,
      publicGoogle: settings?.external?.google === true && includesLiteral(welcome, google),
      webTurnstileKey: includesLiteral(welcome, turnstile),
      verificationPage: await verificationPage(),
    },
  };
}
