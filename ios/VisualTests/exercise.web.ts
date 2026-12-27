import { expect, test } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import { join } from 'node:path';
import type { Exercise } from '../../src/domain/types';

const out = process.env.EXERCISE_WEB_DIR;
if (!out && !process.env.EXERCISE_SMOKE) throw new Error('Set EXERCISE_WEB_DIR to a fresh directory');
const seeds: Record<string, { exercises: Exercise[] }> =
  JSON.parse(execFileSync(process.platform === 'win32' ? 'python' : 'python3',
    ['-B', 'ios/VisualTests/exercise_history.py', '--seed'], { encoding: 'utf8' }));

for (const mode of ['dark', 'light'] as const) {
  for (const state of ['list', 'squat', 'volume', 'hold', 'rounds', 'long', 'warm']) {
    test(state + ' ' + mode, async ({ page, baseURL }) => {
      await page.route('**/*', route => route.request().url().startsWith(baseURL + '/') ? route.continue() : route.abort());
      await page.emulateMedia({ colorScheme: mode });
      await page.clock.setFixedTime(1800000000000);
      await page.goto('/');
      const theme = mode === 'dark' ? 'midnight' : 'paper';
      const fixture = seeds[state === 'volume' ? 'squat' : state]!;
      const ex = fixture.exercises[0]!;
      const detail = state !== 'list';
      await page.evaluate(async ({ detail, fixture, theme }) => {
        const load = (path: string) => import(path);
        const { updateAccountSettings } = await load('/src/db/account.ts');
        const { db } = await load('/src/db/db.ts');
        const { go } = await load('/src/ui/router.ts');
        const { historyKey } = await load('/src/domain/library.ts');
        await updateAccountSettings({ unit: 'kg', theme });
        for (const [kind, rows] of Object.entries(fixture)) await db[kind].bulkPut(rows);
        const first = fixture.exercises[0]!;
        go(detail ? { name: 'exercise', key: historyKey(first.name, first.metric) } : { name: 'progress' });
      }, { detail, fixture, theme });
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      if (detail) {
        await expect(page.getByRole('heading', { name: ex.name, exact: true })).toBeVisible();
        await expect(page.getByRole('heading', { name: 'sessions', exact: true })).toBeAttached();
        if (state === 'volume') await page.getByText('volume', { exact: true }).first().click();
        if (state === 'warm') await expect(page.getByText('personal records', { exact: true })).toHaveCount(0);
        else {
          const series = { volume: 'volume', hold: 'longest', rounds: 'rounds', long: 'most reps', squat: 'est. 1RM' }[state];
          await expect(page.getByRole('img', { name: ex.name + ': ' + series + ' per session' })).toBeVisible();
        }
      } else {
        await expect(page.getByRole('heading', { name: 'exercises', exact: true })).toBeAttached();
        await expect(page.getByText('Back squat', { exact: true }).last()).toBeAttached();
      }
      for (const size of ['default', 'large']) {
        if (size === 'large') await page.addStyleTag({ content: 'html { font-size: 165% !important }' });
        await page.evaluate(async list => {
          await document.fonts.ready;
          if (list) [...document.querySelectorAll('h2')].find(h => h.textContent === 'exercises')?.scrollIntoView();
          else window.scrollTo(0, 0);
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        }, !detail);
        if (out) await page.screenshot({ path: join(out, ['exercise', state, mode, size].join('-') + '.png'), animations: 'disabled' });
      }
    });
  }
}
