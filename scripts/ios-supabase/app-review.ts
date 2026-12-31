import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { promisify } from 'node:util';
import type { Page } from '@playwright/test';
import { check } from './browser.ts';
import { repo, TestFailure, type inbox, type LocalStack, type StackControl } from './stack.ts';

/** The owner's steps in docs/app-store/review.md, in the same order and with the CAPTCHA on. */
export function appReview(web: Page, stack: LocalStack, read: ReturnType<typeof inbox>, control: StackControl, answer: () => string) {
  const [trainer, client, spareTrainer, spareClient] = ['trainer', 'client', 'spare-trainer', 'spare-client']
    .map(name => `demo-${name}-${randomUUID()}@example.invalid`) as [string, string, string, string];

  /** The website emails a code, and it's not entered there. */
  async function code(email: string) {
    await web.evaluate(([to, token]) => window.workoutPeer.send(to, token), [email, answer()] as const);
    return read(email);
  }
  async function fill(trainerEmail: string, clientEmail: string) {
    const env = {
      PATH: process.env.PATH, DEMO_SUPABASE_URL: stack.api, DEMO_SUPABASE_KEY: stack.publicKey,
      DEMO_TRAINER_EMAIL: trainerEmail, DEMO_TRAINER_CODE: await code(trainerEmail),
      DEMO_CLIENT_EMAIL: clientEmail, DEMO_CLIENT_CODE: await code(clientEmail),
    };
    try {
      const { stdout } = await promisify(execFile)(process.execPath, ['scripts/app-store/fill-demo.ts'], { cwd: repo, env, timeout: 60_000 });
      check(/Spaces: my programs, Sam, Riley, Jordan, Casey\./.test(stdout), 'The demo accounts were not filled');
    } catch {
      throw new TestFailure('fill-demo.ts failed'); // Its output could name an address.
    }
  }
  /** passwords.sql with the owner's addresses. The CLI sends one statement at a time and the SQL editor the whole file, so run it inside one. */
  async function passwords(...emails: string[]) {
    const sample = "'trainer@example.com', 'client@example.com', 'spare-trainer@example.com', 'spare-client@example.com'";
    const file = await readFile(join(repo, 'scripts/app-store/passwords.sql'), 'utf8');
    check(file.includes(sample), 'passwords.sql has no list of addresses');
    const sql = file.replace(sample, emails.map(email => `'${email}'`).join(', '));
    await control.sql(`do $run$ begin execute $file$${sql}$file$; create table public.shown as select email, password from demo; end $run$`);
    const shown = await control.sql('select email, password from public.shown') as { email: string; password: string }[];
    await control.sql('drop table public.shown');
    check(shown.length === emails.length && shown.every((row, i) => row.email === emails[i] && /^[0-9a-f]{24}$/.test(row.password)), 'Unexpected passwords');
    return shown.map(row => row.password);
  }
  async function token(grant: string, body: object) {
    const response = await fetch(`${stack.api}/auth/v1/token?grant_type=${grant}`, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(5_000),
      headers: { apikey: stack.publicKey, 'Content-Type': 'application/json' }, body: JSON.stringify(body),
    });
    return await response.json() as { access_token?: string; refresh_token?: string; error_code?: string };
  }
  const signIn = (email: string, password: string) => token('password', { email, password, gotrue_meta_security: { captcha_token: answer() } });
  const give = (password: string) => JSON.stringify({ email: trainer, password });

  return {
    /** An ordinary account can't be given a password by mistake. */
    async setUp(ordinary: string) {
      await fill(trainer, client);
      const mistake = await passwords(trainer, client, ordinary, spareClient).then(() => '', (e: Error) => e.message);
      const [{ listed }] = await control.sql('select count(*)::int as listed from public.password_accounts where user_id in (select id from auth.users where email like \'demo-%\')') as [{ listed: number }];
      check(mistake.startsWith('Local Supabase query failed') && listed === 0, 'passwords.sql accepted an account that fill-demo.ts did not fill');
      await fill(spareTrainer, spareClient);
      const all = await passwords(trainer, client, spareTrainer, spareClient);
      for (const [i, email] of [client, spareTrainer, spareClient].entries()) {
        check(Boolean((await signIn(email, all[i + 1]!)).access_token), 'A demo account could not use its password');
      }
      return give(all[0]!);
    },
    /** After a review: new passwords, old sessions ended, and the training filled again. */
    async rotate(old: string) {
      const before = await signIn(trainer, old);
      const [next] = await passwords(trainer, client, spareTrainer, spareClient);
      check(Boolean(before.refresh_token) && !(await token('refresh_token', { refresh_token: before.refresh_token })).access_token,
        "A reviewer's session outlived the password");
      await fill(trainer, client);
      return give(next!);
    },
  };
}
