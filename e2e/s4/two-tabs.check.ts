import { test, expect } from '@playwright/test';
import { resolve } from 'node:path';

let script: string;
test.beforeAll(async () => {
  const { build } = await import('vite');
  const output = await build({
    define: { 'process.env.NODE_ENV': JSON.stringify('production') }, configFile: false, envFile: false, logLevel: 'error',
    build: {
      write: false, minify: false,
      lib: { entry: resolve('e2e/s4/harness.ts'), formats: ['iife'], name: 'Harness' },
    },
  });
  const bundle = Array.isArray(output) ? output[0] : output;
  if (!bundle || !('output' in bundle)) throw Error('missing harness bundle');
  script = bundle.output[0].code;
});

const tabs = test.extend<{ other: import('@playwright/test').Page }>({
  other: async ({ context, page }, use) => {
    await context.route('**/*', route => route.request().url() === 'https://s4.test/'
      ? route.fulfill({ contentType: 'text/html', body: '<!doctype html><title>S4</title>' })
      : route.abort());
    const other = await context.newPage();
    for (const tab of [page, other]) {
      tab.on('pageerror', error => console.error(error.message));
      await tab.goto('https://s4.test/');
      await tab.addScriptTag({ content: script });
    }
    await use(other);
  },
});

const cleared = { shown: null, loading: null, A: null, B: null, programs: [], plans: [], staged: 0, sent: [] };

tabs('control: normal first load is visible in the other tab', async ({ page, other }) => {
  await page.evaluate(() => window.s4.start('B'));
  await page.evaluate(() => window.s4.resume());
  expect(await other.evaluate(() => window.s4.state())).toEqual({ ...cleared, shown: 'B', B: 1, programs: ['shared'] });
});

for (const action of ['deleteShown', 'leave', 'forget'] as const) {
  tabs(action + ' discards a late first page before personal sync', async ({ page, other }) => {
    await page.evaluate(action => window.s4.start('B', action === 'leave' ? 'client' : 'trainer'), action);
    expect(await other.evaluate(() => window.s4.state())).toEqual({ ...cleared, shown: 'B', loading: 'B' });
    await other.evaluate(action => window.s4.clear(action), action);
    expect(await page.evaluate(() => window.s4.state())).toEqual(cleared);
    await page.evaluate(() => window.s4.resume());
    expect.soft(await page.evaluate(() => window.s4.state()), 'after late reply').toEqual(cleared);
    await other.evaluate(() => window.s4.retry());
    expect(await other.evaluate(() => window.s4.state()), 'after personal sync').toEqual({ ...cleared, shown: 'A', A: 0 });
  });
}

tabs('a set logged in the other tab while a client leaves is refused, not lost', async ({ page, other }) => {
  await page.evaluate(() => window.s4.holdLeave());
  expect(await other.evaluate(() => window.s4.log('late'))).toBe('SpaceLoadingError');
  await page.evaluate(() => window.s4.resume());
  expect(await other.evaluate(() => window.s4.state())).toEqual(cleared);
});

tabs('a set logged in the other tab just before a client leaves stops the leave', async ({ page, other }) => {
  await page.evaluate(() => window.s4.load('B', 'client'));
  expect(await other.evaluate(() => window.s4.log('early'))).toBe('early');
  expect(await page.evaluate(() => window.s4.clear('leave').catch((e: Error) => e.message))).toMatch(/haven't synced yet/);
  expect(await page.evaluate(() => window.s4.state())).toMatchObject({ shown: 'B', loading: null, programs: ['shared'] });
  expect(await page.evaluate(() => window.s4.logs())).toEqual(['early']);
});

tabs('control: B generates and sends its own missing plan after loading', async ({ page, other }) => {
  await other.evaluate(() => window.s4.start('B', 'trainer', 'structure'));
  await expect.poll(() => page.evaluate(() => window.s4.state())).toEqual({
    ...cleared, shown: 'B', loading: 'B', B: 3, programs: ['shared'],
  });
  await other.evaluate(() => window.s4.resume());
  expect(await other.evaluate(() => window.s4.state())).toEqual({
    ...cleared, shown: 'B', B: 3, programs: ['shared'], plans: ['lift:w1:s1'], sent: ['B/setPlans/lift:w1:s1'],
  });
});

tabs('old personal sync cannot settle or upload a partial shared load', async ({ page, other }) => {
  await page.evaluate(() => window.s4.start('A'));
  await other.evaluate(() => window.s4.start('B', 'trainer', 'structure'));
  const partial = { ...cleared, shown: 'B', loading: 'B', B: 3, programs: ['shared'] };
  await expect.poll(() => other.evaluate(() => window.s4.state())).toEqual(partial);
  await page.evaluate(() => window.s4.resume());
  expect.soft(await page.evaluate(() => window.s4.state()), 'while B is paused').toEqual(partial);
  await other.evaluate(() => window.s4.resume());
  expect(await other.evaluate(() => window.s4.state()), 'only B may send its generated plan').toEqual({
    ...partial, loading: null, plans: ['lift:w1:s1'], sent: ['B/setPlans/lift:w1:s1'],
  });
});

tabs('re-entering B invalidates its previous in-flight page', async ({ page, other }) => {
  await page.evaluate(() => window.s4.start('B'));
  await other.evaluate(() => window.s4.load('A'));
  await other.evaluate(() => window.s4.start('B'));
  await page.evaluate(() => window.s4.resume());
  expect(await page.evaluate(() => window.s4.state())).toEqual({ ...cleared, shown: 'B', loading: 'B' });
  await other.evaluate(() => window.s4.resume());
  expect(await other.evaluate(() => window.s4.state())).toEqual({ ...cleared, shown: 'B', B: 1, programs: ['shared'] });
});

tabs('a late winner cannot settle an identical edit after forget', async ({ page, other }) => {
  await page.evaluate(() => window.s4.holdPush());
  await other.evaluate(() => window.s4.clear('forget'));
  await other.evaluate(() => window.s4.load('A'));
  await other.evaluate(() => window.s4.edit());
  await page.evaluate(() => window.s4.resume());
  expect(await other.evaluate(() => window.s4.pendingRow())).toMatchObject({ updatedAt: 1, dirty: 1 });
  expect(await page.evaluate(() => window.s4.state())).toEqual({
    ...cleared, shown: 'A', A: 0, programs: ['pending'], sent: ['B/programs/pending'],
  });
});

tabs('control: restore undo still works in the original space after sync', async ({ page, other }) => {
  await page.evaluate(() => window.s4.restoreExisting());
  expect(await other.evaluate(() => window.s4.restoredName())).toBe('restored');
  await page.evaluate(() => window.s4.undo());
  expect(await other.evaluate(() => window.s4.restoredName())).toBe('secret');
});

tabs('restore undo cannot put a personal program into B', async ({ page, other }) => {
  await page.evaluate(() => window.s4.restoreExisting());
  expect((await page.evaluate(() => window.s4.state())).sent).toEqual(['A/programs/secret']);
  await other.evaluate(() => window.s4.load('B'));
  await page.evaluate(() => window.s4.undo());
  await other.evaluate(() => window.s4.load('B'));
  expect(await other.evaluate(() => window.s4.state())).toEqual({ ...cleared, shown: 'B', B: 1, programs: ['shared'] });
});

tabs('personal restore preview expires when another tab loads B', async ({ page, other }) => {
  expect(await page.evaluate(() => window.s4.preview())).toBe(1);
  await other.evaluate(() => window.s4.start('B', 'trainer', 'end'));
  await expect.poll(() => page.evaluate(() => window.s4.state())).toEqual({
    ...cleared, shown: 'B', loading: 'B', B: 1, programs: ['shared'],
  });
  await other.evaluate(() => window.s4.resume());
  const loaded = { ...cleared, shown: 'B', B: 1, programs: ['shared'] };
  expect(await page.evaluate(() => window.s4.state())).toEqual(loaded);
  await page.evaluate(() => window.s4.confirm());
  expect.soft(await page.evaluate(() => window.s4.state()), 'after confirmation').toEqual(loaded);
  await other.evaluate(() => window.s4.load('B'));
  expect(await other.evaluate(() => window.s4.state()), 'after B sync').toEqual(loaded);
});
