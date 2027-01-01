import type { Page } from '@playwright/test';
import { expect, stubGoogle, test } from './fixtures';
import { signIn, uniqueEmail } from './helpers';

/*
 * A first load whose restored goals conflict with training on the server in a way picking sides
 * can't settle (#180): "keep both copies" saves this phone's version beside the server's.
 */

// Requests that go through a service worker can't be watched.
test.use({ serviceWorkers: 'block' });

const DAY = 86_400_000;

/** A synthetic four-week block of one exercise: week 1 trained, a goal set by hand in week 3. */
function block(t: number) {
  const base = { createdAt: t, updatedAt: t };
  const weeks = [1, 2, 3, 4];
  return {
    format: 'liftlog', version: 1, exportedAt: new Date(t).toISOString(),
    program: { ...base, id: 'p', name: 'press block', weeks: 4, notes: '', isTemplate: false },
    days: [{ ...base, id: 'd', programId: 'p', name: 'push', order: 0, type: 'strength' }],
    exercises: [{ ...base, id: 'e', programId: 'p', dayId: 'd', name: 'overhead press', order: 0, metric: 'weight_reps', repRange: '3-5', defaultSets: 1, startWeight: 95,
      restSeconds: 60, weekSetCounts: {}, activeFromWeek: 1, progression: { type: 'none', increment: 5, unit: 'lb' } }],
    setPlans: weeks.map((w) => ({ ...base, id: `s${w}`, programId: 'p', exerciseId: 'e', week: w, setNumber: 1, goalWeight: 95, goalReps: 5, ...(w === 3 ? { override: { weight: 100, reps: 5, propagate: false } } : {}) })),
    setLogs: [{ ...base, id: 'l1', programId: 'p', exerciseId: 'e', setPlanId: 's1', week: 1, date: t, done: true, actualWeight: 95, actualReps: 5 }],
  };
}

/**
 * Puts the phone where a restore before signing in leaves it: its own version of the program, not
 * yet in a space, with week 3 trained. The server meanwhile archived the exercise and changed the goal.
 */
async function conflict(page: Page, api: string) {
  await page.evaluate(async ({ api, day }) => {
    const db = await new Promise<IDBDatabase>((ok, no) => {
      const r = indexedDB.open('liftlog');
      r.onsuccess = () => ok(r.result);
      r.onerror = () => no(r.error);
    });
    const all = (table: string) => new Promise<Record<string, never>[]>((ok) => {
      const r = db.transaction(table).objectStore(table).getAll();
      r.onsuccess = () => ok(r.result as Record<string, never>[]);
    });
    type Row = { id: string; week: number; programId: string; exerciseId: string; setNumber: number; createdAt: number; updatedAt: number; dirty?: 1; override: { weight: number; reps: number; time?: number; propagate: boolean } };
    const plan = ((await all('setPlans')) as unknown as Row[]).find((p) => p.week === 3)!;
    const exercise = ((await all('exercises')) as unknown as Row[])[0]!;
    const space = JSON.parse(((await all('settings')) as unknown as { key: string; value: string }[]).find((s) => s.key === 'sync.space')!.value) as { id: string };
    // After the import, however quickly this follows it: an older change would lose, and nothing would conflict.
    const later = Math.max(plan.updatedAt, exercise.updatedAt) + 1;
    const { dirty: _d, ...sent } = plan;
    const { dirty: _e, ...ex } = exercise;
    const key = Object.keys(localStorage).find((k) => k.endsWith('-auth-token'))!;
    const token = (JSON.parse(localStorage.getItem(key)!) as { access_token: string }).access_token;
    const rows = [
      { kind: 'setPlans', id: plan.id, updated_at: later, data: { ...sent, override: { ...plan.override, weight: 120 }, updatedAt: later } },
      { kind: 'exercises', id: exercise.id, updated_at: later, data: { ...ex, deletedAt: later, updatedAt: later } },
    ];
    const res = await fetch(`${api}/rest/v1/rpc/push_records`, { method: 'POST', headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` }, body: JSON.stringify({ p_space: space.id, p_rows: rows }) });
    if (!res.ok) throw new Error(await res.text());

    const o = plan.override;
    await new Promise<void>((ok, no) => {
      const tx = db.transaction(['settings', 'setLogs'], 'readwrite');
      const settings = tx.objectStore('settings');
      settings.delete('sync.space');
      settings.delete(`sync.cursor:${space.id}`);
      settings.put({ key: `restore.goal:${plan.id}`, value: JSON.stringify({ slot: [plan.programId, plan.exerciseId, plan.week, plan.setNumber, plan.createdAt], choice: [o.weight, o.reps, o.time, o.propagate], at: plan.updatedAt }) });
      const at = Date.now() - day;
      tx.objectStore('setLogs').put({ id: 'device-log', programId: plan.programId, exerciseId: plan.exerciseId, setPlanId: plan.id, week: 3, date: at, createdAt: at, updatedAt: at, done: true, actualWeight: 100, actualReps: 4, dirty: 1 });
      tx.oncomplete = () => ok();
      tx.onabort = () => no(tx.error);
    });
    db.close();
  }, { api, day: DAY });
}

test('a stuck first load: keep both copies, and sync carries on, here and on another phone', async ({ page, browser }) => {
  const email = uniqueEmail('keep-both');
  const asked = page.waitForRequest(/\/rest\/v1\//);
  await signIn(page, email);
  const api = new URL((await asked).url()).origin;
  await page.getByLabel('import file').setInputFiles({ name: 'block.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(block(Date.now() - 10 * DAY))) });
  await expect(page.getByRole('status')).toContainText('imported “press block”');
  await page.goto('/#/sync');
  await expect(page.getByText('nothing waiting')).toBeVisible();
  await expect(page.getByText('up to date')).toBeVisible();
  await conflict(page, api);
  await page.reload();

  // Stuck: cancelling changes nothing, and syncing again ends in the same place.
  const open = page.getByRole('button', { name: 'review goals' });
  const review = page.getByRole('dialog', { name: 'review goals' });
  // The sheet closes when a sync brings a fresh review, so it may need opening again.
  const inReview = (act: () => Promise<void>) => expect(async () => {
    if (!(await review.isVisible())) await open.click({ timeout: 2_000 });
    await act();
  }).toPass();
  await inReview(async () => {
    await expect(review.getByRole('alert')).toContainText('no longer match safely', { timeout: 2_000 });
    await expect(review).toContainText(/saved as “press block \(device copy \d{4}-\d\d-\d\d\)”/, { timeout: 2_000 });
    await expect(review.getByRole('button', { name: /confirm choices/ })).toHaveCount(0);
    await review.getByRole('button', { name: 'cancel' }).click({ timeout: 2_000 });
  });
  await page.getByRole('button', { name: 'sync now' }).click();
  const keepBoth = () => review.getByRole('button', { name: 'keep both copies and sync' }).click({ timeout: 2_000 });
  let question = '';
  page.once('dialog', dialog => {
    question = dialog.message();
    void dialog.dismiss();
  });
  await inReview(keepBoth);
  expect(question).toMatch(/^keep both copies and sync\? this device's version is saved as “.+ \(device copy \d{4}-\d\d-\d\d\)”/);
  await expect(review).toContainText('device copy');
  await expect(review.getByRole('button', { name: 'keep both copies and sync' })).toBeEnabled();
  page.once('dialog', dialog => void dialog.accept());
  await inReview(keepBoth);

  await expect(page.getByText('up to date')).toBeVisible();
  await expect(page.getByText('nothing waiting')).toBeVisible();
  await expect(open).toHaveCount(0);
  await page.reload();
  await expect(page.getByText('up to date')).toBeVisible();

  const check = async (p: Page) => {
    await p.getByRole('button', { name: 'workout', exact: true }).click();
    await expect(p.getByRole('button', { name: /^press block \(device copy/ })).toHaveCount(1);
    await expect(p.getByRole('button', { name: /^press block/ })).toHaveCount(2);
    // Week 1 is in both and week 3 only in the copy: two workouts, not three.
    const sets = await p.evaluate(() => new Promise<number[]>((ok) => {
      const r = indexedDB.open('liftlog');
      r.onsuccess = () => {
        const q = r.result.transaction('setLogs').objectStore('setLogs').getAll();
        q.onsuccess = () => (r.result.close(), ok((q.result as { week: number }[]).map((l) => l.week).sort()));
      };
    }));
    expect(sets).toEqual([1, 1, 3]);
    await p.getByRole('button', { name: 'progress', exact: true }).click();
    await p.getByRole('button', { name: /overhead press/ }).first().click();
    await expect(p.getByText(/^2 sessions since/)).toBeVisible();
    await expect(p.getByRole('listitem').filter({ hasText: 'device copy' })).toHaveCount(1);
  };
  await check(page);

  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 } });
  await stubGoogle(ctx);
  const other = await ctx.newPage();
  await other.goto('/');
  await other.getByLabel('email').fill(email);
  await other.getByRole('button', { name: 'email me a code' }).click();
  await other.getByLabel('code from the email').fill('123456');
  await other.getByRole('button', { name: 'sign in' }).click();
  await check(other);
  await ctx.close();
});
