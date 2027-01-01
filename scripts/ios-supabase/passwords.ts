import { randomUUID } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';
import type { Page } from '@playwright/test';
import { check, signIn } from './browser.ts';
import type { inbox, LocalStack, StackControl } from './stack.ts';

/**
 * Our apps have no passwords, but Auth does, and anyone with the public key can sign up with
 * somebody else's address. The password must not work once the owner has signed in.
 */
export async function strangerPasswords(owner: Page, stack: LocalStack, read: ReturnType<typeof inbox>, control: StackControl) {
  const post = async (path: string, body: object) => {
    const response = await fetch(stack.api + '/auth/v1/' + path, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(5_000),
      headers: { apikey: stack.publicKey, 'Content-Type': 'application/json' }, body: JSON.stringify(body),
    });
    return { ok: response.ok, body: await response.json() as { error_code?: string; access_token?: string; user?: { id: string } } };
  };
  const signUp = async (email: string, password: string) => {
    const { ok, body } = await post('signup', { email, password });
    check(ok && !body.access_token, 'Unexpected answer to a signup');
  };
  const refused = async (email: string, password: string, message: string) => {
    const { body } = await post('token?grant_type=password', { email, password });
    check(body.error_code === 'invalid_credentials' && !body.access_token, message);
  };
  const account = () => owner.evaluate(() => window.workoutPeer.account());
  const address = () => randomUUID() + '@example.invalid';
  const password = randomUUID();

  // The owner enters the code from the email that the stranger's signup sent.
  const first = address();
  await signUp(first, password);
  await owner.evaluate(([to, code]) => window.workoutPeer.verify(to, code), [first, await read(first)] as const);
  await refused(first, password, "A stranger's password works after the owner confirmed their signup");
  await owner.evaluate(() => window.workoutPeer.signOut());

  // The owner asks for a code of their own.
  const second = address();
  await signUp(second, password);
  await read(second);
  await delay(1_100);
  await signIn(owner, second, read);
  await refused(second, password, "A stranger's password works after the owner signed in");

  // The account already exists. Its owner gets no email and stays signed in.
  const id = await account();
  const mail = await read.count(second);
  const later = randomUUID();
  await signUp(second, later);
  await refused(second, later, 'A signup set a password on an existing account');
  await delay(1_100);
  check(await read.count(second) === mail, "A stranger's signup sent the owner an email");
  await owner.evaluate(() => window.workoutPeer.renew());
  check(await account() === id, "A stranger's signup ended the owner's session");

  // Only a listed account keeps a password, whoever sets it.
  await control.setPassword(id, later);
  await refused(second, later, 'An account that is not listed kept a password');
  await control.listPassword(id);
  await control.setPassword(id, later);
  const { ok, body } = await post('token?grant_type=password', { email: second, password: later });
  check(ok && body.user?.id === id, 'A listed account could not use its password');
  await owner.evaluate(() => window.workoutPeer.signOut());
  console.log("A stranger's password never worked, before or after the owner had an account. Only a listed account kept one");
}
