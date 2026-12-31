import { expect, stubGoogle, test } from './fixtures';
import { createFromTemplate, signIn, uniqueEmail } from './helpers';

/** A synthetic export: eight weeks of one exercise, one set a week, weeks 1 to 5 logged. It's on week 6. */
function onWeekSix(now: number) {
  const t = now - 40 * 86_400_000;
  const base = { createdAt: t, updatedAt: t };
  const weeks = [1, 2, 3, 4, 5, 6, 7, 8];
  return {
    format: 'liftlog',
    version: 1,
    exportedAt: new Date(now).toISOString(),
    program: { ...base, id: 'p', name: 'cleo block', weeks: 8, isTemplate: false },
    days: [{ ...base, id: 'd', programId: 'p', name: 'lower', order: 0, type: 'strength' }],
    exercises: [
      {
        ...base,
        id: 'e',
        programId: 'p',
        dayId: 'd',
        name: 'back squat',
        order: 0,
        metric: 'weight_reps',
        repRange: '3-5',
        defaultSets: 1,
        startWeight: 185,
        restSeconds: 120,
        weekSetCounts: {},
        activeFromWeek: 1,
        progression: { type: 'none', increment: 5, unit: 'lb' },
      },
    ],
    setPlans: weeks.map((w) => ({ ...base, id: `s${w}`, programId: 'p', exerciseId: 'e', week: w, setNumber: 1, goalWeight: 185, goalReps: 5 })),
    setLogs: weeks.slice(0, 5).map((w) => ({ ...base, id: `l${w}`, programId: 'p', exerciseId: 'e', setPlanId: `s${w}`, week: w, date: t + w * 7 * 86_400_000, done: true, actualWeight: 185, actualReps: 5 })),
  };
}

/** What a half-loaded space used to show: nothing, no current program, or an earlier week. */
const WRONG = /no programs yet|no current program|on week [1-5] of 8|week [1-5] done/;

test("during a slow switch the space shows as loading: never empty, never on the wrong week, and its editor doesn't open", async ({ page }) => {
  test.setTimeout(90_000);
  await signIn(page, uniqueEmail('coach'), 'trainer');
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'switch' }).click();
  await page.getByRole('button', { name: '+ add a client' }).click();
  await page.getByLabel("client's name").fill('cleo');
  await page.getByRole('button', { name: 'add client' }).click();
  await expect(page.getByRole('button', { name: /showing cleo \(client\)/ })).toBeVisible();

  // Cleo's program, five weeks in, made current.
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByLabel('import file').setInputFiles({ name: 'cleo block.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(onWeekSix(Date.now()))) });
  await expect(page.getByRole('status')).toContainText('imported “cleo block”');
  await page.getByRole('button', { name: /^cleo block/ }).click();
  await page.getByRole('list', { name: 'inactive' }).getByRole('button', { name: 'options' }).click();
  await page.getByRole('button', { name: 'make current program' }).click();
  await expect(page.getByText('on week 6 of 8')).toBeVisible();
  // The week picker marks the weeks already done.
  await page.getByRole('button', { name: 'week 6 (this week)' }).click();
  await expect(page.getByRole('dialog', { name: 'weeks' }).getByRole('button', { name: /^week \d, done$/ })).toHaveCount(5);
  await page.keyboard.press('Escape');
  await page.goto('/#/sync');
  await expect(page.getByText('nothing waiting')).toBeVisible();

  // Over to the trainer's own programs, and back on a slow connection: small pages, each late.
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByRole('button', { name: /^showing cleo \(client\)/ }).click();
  await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: /^my programs/ }).click();
  await expect(page.getByRole('status')).toContainText('switched to my programs');
  // A program of the trainer's own, so this space shows none of what's watched for below.
  await createFromTemplate(page);
  await expect(page.getByText('on week 1 of 6')).toBeVisible();
  await page.goto('/#/sync');
  await expect(page.getByText('nothing waiting')).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.route(/\/rest\/v1\/records\?/, async (route) => {
    await new Promise((r) => setTimeout(r, 300));
    await route.continue({ url: route.request().url().replace(/limit=\d+/, 'limit=3') });
  });
  // Everything the page shows from here on.
  await page.evaluate((wrong) => {
    const w = window as unknown as { shown: string[] };
    w.shown = [];
    const re = new RegExp(wrong);
    const look = () => {
      const m = re.exec(document.body.innerText);
      if (m) w.shown.push(m[0]);
    };
    new MutationObserver(look).observe(document.body, { subtree: true, childList: true, characterData: true });
  }, WRONG.source);
  await page.getByRole('button', { name: /^showing my programs/ }).click();
  await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: /^cleo/ }).click();

  // It says it's loading, and the program editor shows that too, even opened by its address.
  const loading = page.getByRole('region', { name: 'loading space' });
  await expect(loading).toContainText('loading cleo (client)');
  await page.goto('/#/edit');
  await expect(loading).toBeVisible();
  await expect(page.getByRole('heading', { name: 'cleo block' })).toHaveCount(0);
  await expect(page.getByRole('button', { name: '+ add day' })).toHaveCount(0);

  // Once it's all here, the right week.
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(page.getByText('on week 6 of 8')).toBeVisible({ timeout: 30_000 });
  await expect(loading).toHaveCount(0);
  expect(await page.evaluate(() => (window as unknown as { shown: string[] }).shown)).toEqual([]);
});

test('a first load cut off by the connection says it carries on when back online, and does', async ({ page, context }) => {
  test.setTimeout(90_000);
  await signIn(page, uniqueEmail('coach'), 'trainer');
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'switch' }).click();
  await page.getByRole('button', { name: '+ add a client' }).click();
  await page.getByLabel("client's name").fill('dev');
  await page.getByRole('button', { name: 'add client' }).click();
  await expect(page.getByRole('button', { name: /showing dev \(client\)/ })).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByLabel('import file').setInputFiles({ name: 'dev block.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify({ ...onWeekSix(Date.now()), program: { ...onWeekSix(Date.now()).program, name: 'dev block' } })) });
  await expect(page.getByRole('status')).toContainText('imported “dev block”');
  await page.goto('/#/sync');
  await expect(page.getByText('nothing waiting')).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByRole('button', { name: /^showing dev \(client\)/ }).click();
  await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: /^my programs/ }).click();
  await expect(page.getByRole('status')).toContainText('switched to my programs');

  // Back to dev's space; the connection drops after the first small page.
  let pages = 0;
  await page.route(/\/rest\/v1\/records\?/, async (route) => {
    pages++;
    if (pages === 1) return route.continue({ url: route.request().url().replace(/limit=\d+/, 'limit=3') });
    await context.setOffline(true);
    return route.abort('internetdisconnected');
  });
  await page.getByRole('button', { name: /^showing my programs/ }).click();
  await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: /^dev/ }).click();
  const loading = page.getByRole('region', { name: 'loading space' });
  await expect(loading).toContainText("carries on when you're back online");
  await page.keyboard.press('Escape');
  await expect(page.getByText('dev block')).toHaveCount(0);

  // Closed and opened again while offline: still loading.
  await page.reload();
  await expect(loading).toContainText("carries on when you're back online");
  // Nothing of this phone's is waiting to go up, but it isn't all synced either.
  await page.goto('/#/sync');
  await expect(page.getByLabel('storage')).toContainText('still loading this space');
  await expect(page.getByLabel('storage')).not.toContainText('nothing waiting');
  await page.getByRole('button', { name: 'workout', exact: true }).click();

  // Back online, it finishes on its own.
  await page.unroute(/\/rest\/v1\/records\?/);
  await context.setOffline(false);
  await expect(loading).toHaveCount(0, { timeout: 30_000 });
  await expect(page.getByRole('list', { name: 'inactive' }).getByRole('button', { name: /^dev block/ })).toBeVisible();
});

test('another tab of the app shows the space loading too, while this one switches', async ({ page, context }) => {
  test.setTimeout(90_000);
  await signIn(page, uniqueEmail('coach'), 'trainer');
  await page.getByRole('button', { name: 'account', exact: true }).click();
  await page.getByRole('button', { name: 'switch' }).click();
  await page.getByRole('button', { name: '+ add a client' }).click();
  await page.getByLabel("client's name").fill('eli');
  await page.getByRole('button', { name: 'add client' }).click();
  await expect(page.getByRole('button', { name: /showing eli \(client\)/ })).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByLabel('import file').setInputFiles({ name: 'eli block.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify({ ...onWeekSix(Date.now()), program: { ...onWeekSix(Date.now()).program, name: 'eli block' } })) });
  await expect(page.getByRole('status')).toContainText('imported “eli block”');
  await page.goto('/#/sync');
  await expect(page.getByText('nothing waiting')).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await page.getByRole('button', { name: /^showing eli \(client\)/ }).click();
  await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: /^my programs/ }).click();
  await expect(page.getByRole('status')).toContainText('switched to my programs');

  // A second tab, on the workout tab.
  const other = await context.newPage();
  await other.goto('/');
  await expect(other.getByText('no programs yet')).toBeVisible();

  // This tab switches back to eli, slowly.
  await page.route(/\/rest\/v1\/records\?/, async (route) => {
    await new Promise((r) => setTimeout(r, 300));
    await route.continue({ url: route.request().url().replace(/limit=\d+/, 'limit=3') });
  });
  await page.getByRole('button', { name: /^showing my programs/ }).click();
  await page.getByRole('dialog', { name: 'switch' }).getByRole('button', { name: /^eli/ }).click();

  // The other tab says so, and its editor doesn't open either.
  const loading = other.getByRole('region', { name: 'loading space' });
  await expect(loading).toContainText('loading eli (client)');
  await other.goto('/#/edit');
  await expect(loading).toBeVisible();
  await expect(other.getByRole('button', { name: '+ add day' })).toHaveCount(0);

  // Once it's all here, both show it.
  await expect(page.getByRole('list', { name: 'inactive' }).getByRole('button', { name: /^eli block/ })).toBeVisible({ timeout: 30_000 });
  await other.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(loading).toHaveCount(0);
  await expect(other.getByRole('list', { name: 'inactive' }).getByRole('button', { name: /^eli block/ })).toBeVisible();
  // And whose it is: what's made there now is eli's.
  await expect(other.getByRole('button', { name: /^showing eli \(client\)/ })).toBeVisible();
});

test('a new phone signing in to an account that has programs shows them loading, never as none', async ({ browser }) => {
  test.setTimeout(90_000);
  const email = uniqueEmail('lifter');
  const first = await browser.newContext();
  await stubGoogle(first);
  const old = await first.newPage();
  await signIn(old, email);
  await createFromTemplate(old);
  await expect(old.getByText('on week 1 of 6')).toBeVisible();
  await old.goto('/#/sync');
  await expect(old.getByText('nothing waiting')).toBeVisible();
  await first.close();

  // A new phone, whose first look at the account's spaces is slow: no answer until the test lets it through.
  const second = await browser.newContext();
  await stubGoogle(second);
  const page = await second.newPage();
  let answer = () => {};
  const waiting = new Promise<void>((r) => (answer = r));
  await page.route(/\/rest\/v1\/rpc\/my_spaces/, async (route) => {
    await waiting;
    await route.continue();
  });
  await page.addInitScript((wrong) => {
    const w = window as unknown as { shown: string[] };
    w.shown = [];
    const re = new RegExp(wrong);
    const look = () => {
      const m = re.exec(document.body.innerText);
      if (m) w.shown.push(m[0]);
    };
    document.addEventListener('DOMContentLoaded', () => new MutationObserver(look).observe(document.body, { subtree: true, childList: true, characterData: true }));
  }, /no programs yet|create a program/.source);
  await page.goto('/');
  await page.getByLabel('email').fill(email);
  await page.getByRole('button', { name: 'email me a code' }).click();
  await page.getByLabel('code from the email').fill('123456');
  await page.getByRole('button', { name: 'sign in' }).click();
  const loading = page.getByRole('region', { name: 'loading space' });
  await expect(loading).toBeVisible();
  // A look at another screen and back meanwhile (the same page: only the address after # changes).
  // Opening a screen used to end the wait early, and "no programs yet" showed when the answer came.
  await page.goto('/#/sync');
  await expect(page.getByLabel('storage')).toBeVisible();
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(loading).toBeVisible();
  answer();
  await expect(page.getByText('on week 1 of 6')).toBeVisible({ timeout: 30_000 });
  expect(await page.evaluate(() => (window as unknown as { shown: string[] }).shown)).toEqual([]);
  await second.close();
});

test("a one-off running when the phone's first load stops stays on screen; with nothing else here, the workout tab says loading, not none", async ({ page }) => {
  test.setTimeout(90_000);
  await signIn(page, uniqueEmail('lifter'));
  await expect(page.getByText('no programs yet')).toBeVisible();

  // The space's records don't come down: the connection drops during the first pull.
  await page.route(/\/rest\/v1\/records\?/, (route) => route.abort('internetdisconnected'));
  await page.getByRole('button', { name: '＋ one-off' }).click();
  const sheet = page.getByRole('dialog', { name: 'one-off workout' });
  await sheet.getByLabel('name').fill('hotel gym');
  await sheet.getByRole('button', { name: '▶ start workout' }).click();
  const timer = page.getByRole('timer', { name: 'workout timer' });
  await expect(timer).toBeVisible();

  // Its sync enters the personal space, whose first load stops partway.
  await page.goto('/#/sync');
  await expect(page.getByLabel('storage')).toContainText('still loading this space', { timeout: 30_000 });
  await page.getByRole('button', { name: 'workout', exact: true }).click();
  await expect(timer).toBeVisible();
  await expect(page.getByRole('heading', { level: 1 })).toHaveText('hotel gym');
  // Closed and opened again: still there.
  await page.reload();
  await expect(timer).toBeVisible();

  // Done with it: nothing of the phone's own to show, and the space still loading.
  await page.getByRole('button', { name: 'discard workout' }).click();
  await expect(page.getByRole('status')).toContainText('workout discarded');
  await expect(page.getByRole('region', { name: 'loading space' })).toContainText('loading my programs');
  await expect(page.getByText('no programs yet')).toHaveCount(0);

  // Back online, it finishes.
  await page.unroute(/\/rest\/v1\/records\?/);
  await page.evaluate(() => window.dispatchEvent(new Event('online')));
  await expect(page.getByText('no programs yet')).toBeVisible({ timeout: 30_000 });
});

test('a later look at an account with no space leaves a program half made as it is', async ({ page }) => {
  test.setTimeout(60_000);
  await signIn(page, uniqueEmail('lifter'));
  await expect(page.getByText('no programs yet')).toBeVisible();
  await page.getByRole('button', { name: 'create a program' }).click();
  await page.getByLabel('name').fill('my first block');

  await page.evaluate(() => {
    const w = window as unknown as { loadingShown: boolean };
    w.loadingShown = false;
    new MutationObserver(() => {
      if (document.querySelector('[aria-label="loading space"]')) w.loadingShown = true;
    }).observe(document.body, { subtree: true, childList: true });
  });

  // Another sync run (coming back to the app, say) looks at the account's spaces again.
  const looked = page.waitForResponse(/\/rest\/v1\/rpc\/my_spaces/);
  await page.evaluate(() => window.dispatchEvent(new Event('online')));
  await looked;
  await expect(page.getByLabel('name')).toHaveValue('my first block');
  expect(await page.evaluate(() => (window as unknown as { loadingShown: boolean }).loadingShown)).toBe(false);
});

test('the first look at an account with no space, on coming back online, leaves a program half made as it is', async ({ page }) => {
  test.setTimeout(60_000);
  await signIn(page, uniqueEmail('lifter'));
  await expect(page.getByText('no programs yet')).toBeVisible();

  // The app opened again offline: nothing has looked at the account's spaces since.
  await page.addInitScript(() => {
    Object.defineProperty(Navigator.prototype, 'onLine', { configurable: true, get: () => (window as unknown as { online?: boolean }).online ?? false });
  });
  await page.reload();
  await expect(page.getByText('no programs yet')).toBeVisible();
  await page.getByRole('button', { name: 'create a program' }).click();
  await page.getByLabel('name').fill('my first block');
  await page.evaluate(() => {
    const w = window as unknown as { loadingShown: boolean };
    w.loadingShown = false;
    new MutationObserver(() => {
      if (document.querySelector('[aria-label="loading space"]')) w.loadingShown = true;
    }).observe(document.body, { subtree: true, childList: true });
  });

  // Back online: the first look happens now.
  const looked = page.waitForResponse(/\/rest\/v1\/rpc\/my_spaces/);
  await page.evaluate(() => {
    (window as unknown as { online: boolean }).online = true;
    window.dispatchEvent(new Event('online'));
  });
  await looked;
  await expect(page.getByLabel('name')).toHaveValue('my first block');
  expect(await page.evaluate(() => (window as unknown as { loadingShown: boolean }).loadingShown)).toBe(false);
});
