import { randomUUID } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';
import { isDeepStrictEqual } from 'node:util';
import type { Page } from '@playwright/test';
import { appReview } from './app-review.ts';
import { check, signIn } from './browser.ts';
import { reuseSeconds, type inbox, type LocalStack, type StackControl } from './stack.ts';

type Steps = Record<string, (data: string) => Promise<string | void>>;
type Read = ReturnType<typeof inbox>;

// Cloudflare's dummy answer, made different each time. Its test secrets accept
// any answer, and each client refuses to send the same one twice.
const answer = () => 'XXXX.DUMMY.TOKEN.XXXX.' + randomUUID();
/** One email a second is the limit for an address in the isolated config. */
const nextEmail = () => delay(1_100);

/** Short enough to wait for, long enough to work in after a renewal. The Swift test has the same number. */
const accessSeconds = 8;

/** The browser side of a refresh token used twice. */
export async function webReuse(page: Page, email: string, read: Read) {
  await signIn(page, email, read);
  await page.evaluate(() => window.workoutPeer.seed());
  for (const [renewals, countdown] of [[1, 3], [2, 10]] as const) {
    const unsent = await page.evaluate(value => window.workoutPeer.editSettings(value), countdown);
    check(unsent === 1, 'The web edit was not waiting');
    await page.evaluate(times => window.workoutPeer.loseRenewal(times), renewals);
    await delay((reuseSeconds + 1) * 1000);
    const state = await page.evaluate(() => window.workoutPeer.syncState());
    if (renewals === 1) {
      check(state.phase === 'idle' && state.pending === 0, 'One lost renewal ended the web session');
    } else {
      check(state.phase === 'signed-out' && state.pending === 1 && state.countdown === countdown,
        'Two lost renewals did not end the web session, or lost its edit');
      await signIn(page, email, read);
      const back = await page.evaluate(() => window.workoutPeer.syncState());
      check(back.phase === 'idle' && back.pending === 0 && back.countdown === countdown, 'The web edit was not sent');
    }
  }
}

export function edgeCases({ stack, web, trainer, read, control, owner, other, personal }: {
  stack: LocalStack;
  web: Page; trainer: Page; read: Read; control: StackControl; owner: string; other: string; personal: string;
}) {
  const ownerCode = () => read(owner);
  const refuse = (token: string) => trainer.evaluate(
    ([email, given]) => window.workoutPeer.refusedCheck(email, given), [other, token] as const);
  let mail = 0;
  const received = async () => await read.count(owner) + await read.count(other);
  let webCode = '';
  const review = appReview(trainer, stack, read, control, answer);
  let blocked = '';

  // Set logs the phone sent, by id. A second upload would give a row a new version.
  let sent: { id: string; rev: number }[] = [];
  const logs = () => web.evaluate(id => window.workoutPeer.serverLogs(id), personal);
  async function arrived(data: string) {
    const expected = JSON.parse(data) as string[];
    sent = (await logs()).filter(row => expected.includes(row.id));
    check(sent.length === expected.length && sent.every(row => row.rev > 0), 'The server is missing a set');
  }
  async function unchanged() {
    const now = await logs();
    check(sent.every(row => now.some(current => isDeepStrictEqual(current, row))), 'A set was sent twice');
    const seen = await trainer.evaluate(id => window.workoutPeer.serverLogs(id), personal);
    check(!seen.length, "Another account reads the owner's sets");
  }
  async function webSignIn() {
    await nextEmail();
    await signIn(web, owner, read);
  }

  return {
    'refuse-send': async () => {
      mail = await received();
      await control.configure({ captcha: 'fails' });
      await refuse(answer());
    },
    'spend-send': async () => {
      await control.configure({ captcha: 'spent' });
      await refuse(answer());
    },
    'allow-send': async () => {
      await control.configure({ captcha: 'passes' });
      check(await received() === mail, 'A refused check still sent an email');
      await refuse(''); // No answer at all.
      await trainer.evaluate(([to, token]) => window.workoutPeer.send(to, token), [other, answer()] as const);
      webCode = await read(other);
    },
    'captcha-code': ownerCode,
    'unchecked-verify': async () => {
      // Auth 2.200.0 asks Cloudflare before it sends a code, not when it checks
      // one. If this starts to fail, Auth has begun to: then test refused and
      // spent answers for this step too.
      await control.configure({ captcha: 'fails' });
      await trainer.evaluate(([to, code, token]) => window.workoutPeer.verify(to, code, token), [other, webCode, answer()] as const);
      await trainer.evaluate(() => window.workoutPeer.renew());
    },
    'captcha-done': async () => {
      console.log('With CAPTCHA on, refused, spent and missing answers sent no email. Codes and renewals do not depend on Cloudflare');
    },

    'password-setup': async () => {
      await control.configure({ captcha: 'passes' });
      return review.setUp(owner);
    },
    'password-refuse': () => control.configure({ captcha: 'fails' }),
    'password-allow': () => control.configure({ captcha: 'passes' }),
    'password-rotate': async (old: string) => {
      const next = await review.rotate(old);
      console.log("The owner's steps gave the demo accounts passwords. The phone signed in with one, synced and signed out, and needed the new one after the change");
      return next;
    },

    short: async () => {
      await control.configure({ accessSeconds });
      await webSignIn();
    },
    'phone-code': ownerCode,
    'second-code': ownerCode,
    'after-one': async (data: string) => {
      await arrived(data);
      await unchanged();
      console.log('A phone killed before saving a renewed session came back, within the reuse interval and after it');
    },
    'reuse-peer': async () => {
      await web.evaluate(() => window.workoutPeer.renew());
    },
    'reuse-other': () => read(other),
    'reuse-owner': ownerCode,
    'reuse-sent': arrived,
    'reuse-once': async () => {
      await unchanged();
      console.log('Two renewals behind, only that phone was signed out. Its unsent set went up once, after its owner signed in');
    },
    end: async () => {
      await web.evaluate(() => window.workoutPeer.signOut());
    },
    'end-owner': ownerCode,
    'end-sent': async (data: string) => {
      await webSignIn();
      await arrived(data);
    },
    'end-once': async () => {
      await unchanged();
      console.log('An open phone kept syncing after its session ended, until its access token ran out. Then it locked and kept its set');
    },
    'block-second': ownerCode,
    block: async () => {
      const account = await web.evaluate(() => window.workoutPeer.account());
      await web.evaluate(() => window.workoutPeer.renew());
      await web.evaluate(() => window.workoutPeer.editSettings(10));
      await control.block(account, true);
      // supabase-js renews 90 seconds early, which is all of a token this
      // short. Give it an hour, as hosted tokens have, then let it run out.
      await web.evaluate(() => window.workoutPeer.setExpiry(3600));
      const open = await web.evaluate(() => window.workoutPeer.syncState());
      check(open.phase === 'idle' && open.pending === 0, 'The blocked browser lost its access token early');
      await web.evaluate(() => window.workoutPeer.editSettings(3));
      await web.evaluate(() => window.workoutPeer.setExpiry(-1));
      const state = await web.evaluate(() => window.workoutPeer.syncState());
      check(state.phase === 'signed-out' && state.pending === 1, 'The blocked browser stayed signed in, or lost its edit');
      blocked = account;
    },
    'blocked-code': ownerCode,
    unblock: async () => {
      await nextEmail();
      await web.evaluate(to => window.workoutPeer.send(to), owner);
      await web.evaluate(([to, code]) => window.workoutPeer.blockedCode(to, code), [owner, await read(owner)] as const);
      await control.block(blocked, false);
    },
    'block-owner': ownerCode,
    'block-sent': async (data: string) => {
      await webSignIn();
      const state = await web.evaluate(() => window.workoutPeer.syncState());
      check(state.phase === 'idle' && state.pending === 0 && state.countdown === 3, 'The unblocked browser did not send its edit');
      await arrived(data);
    },
    'block-once': async (data: string) => {
      await unchanged();
      const { web: browser, server, pending, refused } = await web.evaluate(id => window.workoutPeer.snapshot(id), personal);
      check(!pending && !refused && isDeepStrictEqual(browser, server), 'Web and server differ at the end');
      check(isDeepStrictEqual(JSON.parse(data), server), 'Swift and server differ at the end');
      console.log('A blocked account was closed on web and iPhone. Unblocked, both sent what they held and matched the server');
    },
  } satisfies Steps;
}
