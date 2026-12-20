import { expect, test } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const rows = JSON.parse(readFileSync('ios/VisualTests/body.json', 'utf8'));
const out = process.env.NAVIGATION_WEB_DIR;
if (!out) throw new Error('Set NAVIGATION_WEB_DIR to a fresh directory');

for (const mode of ['dark', 'light'] as const) {
  for (const state of ['empty', 'populated']) {
    test(state + ' ' + mode, async ({ page, baseURL }) => {
      await page.route('**/*', route => route.request().url().startsWith(baseURL + '/') ? route.continue() : route.abort());
      await page.emulateMedia({ colorScheme: mode });
      await page.clock.setFixedTime(1800000000000);
      await page.goto('/');
      const theme = mode === 'dark' ? 'midnight' : 'paper';
      await page.evaluate(async ({ theme, entries }) => {
        const load = (path: string) => import(path);
        const { updateAccountSettings, logBody } = await load('/src/db/account.ts');
        await updateAccountSettings({ unit: 'lb', theme });
        for (const row of entries) await logBody(row);
      }, { theme, entries: state === 'empty' ? [] : rows });
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      await page.locator('nav').getByRole('button', { name: 'progress', exact: true }).click();
      const section = page.getByRole('region', { name: 'body weight' });
      await expect(section.getByText(state === 'empty' ? /log your weight/ : '168 lb', { exact: true }).first()).toBeVisible();
      for (const size of ['default', 'large']) {
        if (size === 'large') await page.addStyleTag({ content: 'html { font-size: 165% !important }' });
        await section.evaluate(async el => {
          await document.fonts.ready;
          const inset = (document.querySelector('header')?.getBoundingClientRect().bottom ?? 0) + 12;
          el.scrollIntoView({ block: 'start', behavior: 'instant' });
          window.scrollBy({ top: -inset, behavior: 'instant' });
        });
        await page.screenshot({ path: join(out, ['body', state, mode, size].join('-') + '.png'), animations: 'disabled' });
      }
    });
  }
}
