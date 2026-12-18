import { expect, test } from '@playwright/test';
import { join } from 'node:path';

const out = process.env.CONTROLS_WEB_DIR;
if (!out) throw new Error('Set CONTROLS_WEB_DIR to a fresh output directory');

for (const mode of ['dark', 'light'] as const) {
  for (const state of ['empty', 'typical', 'long']) {
    test(state + ' ' + mode, async ({ page, baseURL }) => {
      await page.route('**/*', route => route.request().url().startsWith(baseURL + '/') ? route.continue() : route.abort());
      await page.emulateMedia({ colorScheme: mode });
      await page.clock.setFixedTime(1800000000000);
      await page.goto('/');
      const title = state === 'long' ? 'Slow tempo glute bridge with controlled lowering and overhead reach' : 'Press';
      const theme = mode === 'dark' ? 'midnight' : 'paper';
      await page.evaluate(async ({ title, theme, state }) => {
        const load = (path: string) => import(path);
        const { updateAccountSettings } = await load('/src/db/account.ts');
        const { startOneOff } = await load('/src/db/oneOff.ts');
        const { addExercise } = await load('/src/db/repo.ts');
        await updateAccountSettings({ unit: 'kg', theme });
        const day = await startOneOff({ name: 'One-off workout' });
        await addExercise(day, {
          name: title, metric: state === 'long' ? 'reps_only' : 'weight_reps',
          ...(state === 'long' ? {} : { startWeight: 20 }),
          defaultSets: 3, repRange: state === 'long' ? '8-15' : '8-12', restSeconds: 90,
          progression: { type: 'double_progression', increment: 2.5, unit: 'kg' },
        });
      }, { title, theme, state });
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      await page.getByRole('button', { name: new RegExp(title, 'i') }).first().click();
      const reps = page.getByLabel('reps', { exact: true });
      await expect(reps).toHaveValue(state === 'long' ? '15' : '12');
      if (state === 'typical') await page.getByLabel('weight', { exact: true }).fill('42.5');
      if (state !== 'empty') await reps.fill(state === 'long' ? '1234.5' : '8');
      await reps.blur();
      await expect(reps).toHaveValue(state === 'empty' ? '12' : state === 'long' ? '1234.5' : '8');
      if (state !== 'long') await expect(page.getByLabel('weight', { exact: true })).toHaveValue(state === 'empty' ? '20' : '42.5');
      for (const size of ['default', 'large']) {
        // Approximate AX1 on web by scaling rem units. Dynamic Type remains native.
        if (size === 'large') await page.addStyleTag({ content: 'html { font-size: 165% !important }' });
        await page.evaluate(() => { window.scrollTo(0, 0); return document.fonts.ready.then(() => true); });
        const name = 'controls-' + state + '-' + mode + '-' + size;
        const save = (suffix: string) => page.screenshot({ path: join(out, name + suffix + '.png'), animations: 'disabled' });
        await save('');
        if (size === 'large') {
          await page.getByRole('button', { name: /set complete/ }).evaluate(el => el.scrollIntoView({ block: 'center' }));
          await save('-actions');
        }
      }
    });
  }
}
