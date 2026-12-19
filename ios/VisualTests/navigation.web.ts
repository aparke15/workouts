import { expect, test } from '@playwright/test';
import { join } from 'node:path';

const squat = process.env.MUSCLE_MAP === '1';
const name = squat ? 'dumbbell back squat' : 'Press';
const out = process.env.NAVIGATION_WEB_DIR;
if (!out && !process.env.NAVIGATION_SMOKE) throw new Error('Set NAVIGATION_WEB_DIR to a fresh directory');

for (const mode of ['dark', 'light'] as const) {
  for (const tab of ['workout', 'progress', 'calendar', 'account', 'timers']) {
    if (squat && tab !== 'progress') continue;
    test(tab + ' ' + mode, async ({ page, baseURL }) => {
      await page.route('**/*', route => route.request().url().startsWith(baseURL + '/') ? route.continue() : route.abort());
      await page.emulateMedia({ colorScheme: mode });
      await page.clock.setFixedTime(1800000000000);
      await page.goto('/');
      const theme = mode === 'dark' ? 'midnight' : 'paper';
      await page.evaluate(async ({ theme, tab, name }) => {
        const load = (path: string) => import(path);
        const { updateAccountSettings } = await load('/src/db/account.ts');
        await updateAccountSettings({ unit: 'kg', theme });
        if (tab !== 'progress' && tab !== 'calendar') return;
        const { startOneOff } = await load('/src/db/oneOff.ts');
        const { addExercise, logSet } = await load('/src/db/repo.ts');
        const { db } = await load('/src/db/db.ts');
        const { finishWorkout } = await load('/src/db/workout.ts');
        const day = await startOneOff({ name: 'One-off workout' });
        const exercise = await addExercise(day, {
          name, metric: 'weight_reps', startWeight: 20, defaultSets: 3,
          repRange: '8-12', restSeconds: 90,
          progression: { type: 'double_progression', increment: 2.5, unit: 'kg' },
        });
        const plans = await db.setPlans.where('exerciseId').equals(exercise).sortBy('setNumber');
        if (plans.length !== 3) throw new Error('Expected three sets');
        for (const plan of plans) await logSet(plan.id, { weight: 20, reps: 12 });
        if (!await finishWorkout()) throw new Error('Failed to finish fixture');
      }, { theme, tab, name });
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      if (tab === 'timers') await page.getByRole('button', { name: /timers/ }).first().click();
      else await page.locator('nav').getByRole('button', { name: tab, exact: true }).click();
      await expect(page.getByRole('heading', { name: tab, exact: true }).first()).toBeVisible();
      if (tab === 'calendar') await expect(page.getByText('1 workout this month')).toBeVisible();
      if (tab === 'progress') await expect(page.getByText(name, { exact: true }).first()).toBeVisible();
      if (tab === 'workout') await expect(page.getByText('no programs yet')).toBeVisible();
      for (const size of ['default', 'large']) {
        if (size === 'large') await page.addStyleTag({ content: 'html { font-size: 165% !important }' });
        await page.evaluate(async () => { window.scrollTo(0, 0); await document.fonts.ready; });
        if (tab === 'progress') {
          const muscles = page.getByRole('region', { name: 'sets per muscle' });
          if (squat) await expect(muscles.getByText('most: glutes, quads · 3 sets')).toBeVisible();
          await muscles.evaluate(el => {
            const inset = (document.querySelector('header')?.getBoundingClientRect().bottom ?? 0) + 12;
            el.scrollIntoView({ block: 'start', behavior: 'instant' });
            window.scrollBy({ top: -inset, behavior: 'instant' });
          });
        }
        if (out) await page.screenshot({ path: join(out, ['navigation', tab, mode, size].join('-') + '.png'), animations: 'disabled' });
      }
    });
  }
}
