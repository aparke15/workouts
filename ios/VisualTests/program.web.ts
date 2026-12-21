import { expect, test } from '@playwright/test';
import { join } from 'node:path';

const out = process.env.PROGRAM_EDIT_WEB_DIR;
if (!out && !process.env.PROGRAM_EDIT_SMOKE) throw new Error('Set PROGRAM_EDIT_WEB_DIR to a fresh directory');

for (const mode of ['dark', 'light'] as const) {
  for (const state of ['current', 'weeks', 'future', 'long', 'editor', 'day']) {
    test(state + ' ' + mode, async ({ page, baseURL }) => {
      await page.route('**/*', route => route.request().url().startsWith(baseURL + '/') ? route.continue() : route.abort());
      await page.emulateMedia({ colorScheme: mode });
      await page.clock.setFixedTime(1800000000000);
      await page.goto('/');
      const theme = mode === 'dark' ? 'midnight' : 'paper';
      const name = state === 'long' ? 'Two years' : 'strength + cardio, 5 days';
      await page.evaluate(async ({ name, state, theme }) => {
        const load = (path: string) => import(path);
        const { updateAccountSettings } = await load('/src/db/account.ts');
        const { createProgram, finishDraft } = await load('/src/db/repo.ts');
        const { BUILTIN_TEMPLATES, createFromTemplate } = await load('/src/db/templates.ts');
        const { db } = await load('/src/db/db.ts');
        const { go } = await load('/src/ui/router.ts');
        await updateAccountSettings({ unit: 'kg', theme });
        const programId = state === 'long'
          ? await createProgram({ name, weeks: 104, isTemplate: false, draft: true })
          : await createFromTemplate(BUILTIN_TEMPLATES.find((item: { name: string }) => item.name === name),
              name, { draft: true, unit: 'kg' });
        await finishDraft(programId, true);
        if (state === 'editor') go({ name: 'edit', programId });
        if (state === 'day') {
          const day = await db.days.where('programId').equals(programId).filter((d: { name: string }) => d.name === 'strength a').first();
          go({ name: 'editDay', programId, dayId: day.id });
        }
      }, { name, state, theme });
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      if (state === 'editor' || state === 'day') {
        await expect(page.locator('main input').first()).toHaveValue(state === 'day' ? 'strength a' : name);
        if (state === 'editor') await expect(page.getByRole('button', { name: 'add week', exact: true })).toBeVisible();
        else await expect(page.getByText('dumbbell back squat', { exact: true })).toBeVisible();
      } else {
        const week = page.getByRole('button', { name: 'week 1 (this week)', exact: true });
        await expect(week).toBeVisible();
        if (state !== 'current') {
          await week.click();
          const sheet = page.getByRole('dialog');
          await expect(sheet.getByRole('button', { name: state === 'long' ? 'week 104' : 'week 6', exact: true })).toBeAttached();
          if (state === 'future') {
            await sheet.getByRole('button', { name: 'week 3', exact: true }).click();
            await expect(page.getByRole('list', { name: 'week 3 workouts' })).toBeVisible();
            await expect(page.getByText('on week 1 of 6', { exact: true })).toBeVisible();
          }
        }
      }
      for (const size of ['default', 'large']) {
        if (size === 'large') await page.addStyleTag({ content: 'html { font-size: 165% !important }' });
        await page.evaluate(async () => {
          window.scrollTo(0, 0);
          await document.fonts.ready;
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        });
        if (out) await page.screenshot({ path: join(out, ['program', state, mode, size].join('-') + '.png'), animations: 'disabled' });
      }
    });
  }
}
