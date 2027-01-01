/*
 * Fills App Review's two demo accounts with made-up training. See docs/app-store/review.md.
 *
 *   node scripts/app-store/fill-demo.ts            a server on this computer
 *   node scripts/app-store/fill-demo.ts --remote   any other one
 *
 * Set DEMO_SUPABASE_URL and DEMO_SUPABASE_KEY (the public key, never the service key), then for
 * each account DEMO_TRAINER_EMAIL and DEMO_CLIENT_EMAIL with one of
 *   DEMO_TRAINER_CODE, DEMO_CLIENT_CODE           a code the website emailed and nobody has entered.
 *                                                 Works with the CAPTCHA on, and makes a new account
 *   DEMO_TRAINER_PASSWORD, DEMO_CLIENT_PASSWORD   the account's password, on a server without a CAPTCHA
 *   DEMO_CODE                                     the fixed code of e2e/fake-supabase.ts, local only
 * Nothing secret is taken as an argument or printed.
 */
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import type { DemoAccount, StoredRow } from './fill';
import { load } from './load.ts';

const env = (name: string) => process.env[name]?.trim() || undefined;
const need = (name: string) => {
  const value = env(name);
  if (!value) throw new Error(`Set ${name}. See the top of scripts/app-store/fill-demo.ts.`);
  return value;
};

const PAGE = 1000;

function account(client: SupabaseClient): DemoAccount {
  return {
    async rpc(name, args) {
      const { data, error } = await client.rpc(name, args);
      if (error) throw new Error(`${name}: ${error.message}`);
      return data as unknown;
    },
    async read(space) {
      const rows: StoredRow[] = [];
      for (let since = 0; ; ) {
        const table = space ? client.from('records').select('kind,id,data,updated_at,rev').eq('space_id', space) : client.from('account_records').select('kind,id,data,updated_at,rev');
        const { data, error } = await table.gt('rev', since).order('rev').limit(PAGE);
        if (error) throw new Error(`reading: ${error.message}`);
        const page = data as (StoredRow & { rev: number })[];
        rows.push(...page);
        if (page.length === 0) return rows;
        since = page.at(-1)!.rev;
      }
    },
  };
}

async function signIn(url: string, key: string, who: 'TRAINER' | 'CLIENT', local: boolean): Promise<DemoAccount> {
  const auth = { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false };
  const client = createClient(url, key, { auth });
  const email = need(`DEMO_${who}_EMAIL`);
  const fixed = local ? env('DEMO_CODE') : undefined;
  const code = env(`DEMO_${who}_CODE`) ?? fixed;
  if (code === fixed && code) {
    const sent = await client.auth.signInWithOtp({ email });
    if (sent.error) throw new Error(`${who.toLowerCase()} sign-in: ${sent.error.message}`);
  }
  const { error } = code ? await client.auth.verifyOtp({ email, token: code, type: 'email' }) : await client.auth.signInWithPassword({ email, password: need(`DEMO_${who}_PASSWORD`) });
  if (error) throw new Error(`${who.toLowerCase()} sign-in: ${error.message}`);
  return account(client);
}

async function main() {
  const url = new URL(need('DEMO_SUPABASE_URL'));
  const key = need('DEMO_SUPABASE_KEY');
  const local = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname);
  if (!local && !process.argv.includes('--remote')) throw new Error(`${url.hostname} isn't this computer. Add --remote if you mean to fill accounts there.`);
  if (!local && url.protocol !== 'https:') throw new Error('Use https for a server that is not on this computer.');
  const { fillDemo } = await load<typeof import('./fill')>('fill.ts');
  const trainer = await signIn(url.origin, key, 'TRAINER', local);
  const client = await signIn(url.origin, key, 'CLIENT', local);
  const { written, spaces } = await fillDemo(trainer, client);
  console.log(`Wrote ${written} records. Spaces: ${spaces.join(', ')}.`);
}

await main().catch((e: unknown) => {
  console.error(e instanceof Error ? e.message : e);
  process.exitCode = 1;
});
