import { expect, test } from '@playwright/test';
import { join } from 'node:path';

const out = process.env.GUIDE_WEB_DIR;
if (!out && !process.env.GUIDE_SMOKE) throw new Error('Set GUIDE_WEB_DIR to a fresh directory');

for (const mode of ['dark', 'light'] as const) {
  for (const state of ['typical', 'long']) {
    const name = state === 'typical' ? 'goblet squat' : 'single-arm plate-loaded lateral raise';
    test(state + ' ' + mode, async ({ page, baseURL }) => {
      const media: string[] = [];
      await page.route('**/*', route => {
        const url = route.request().url();
        if (/\.(mp4|glb|track)(\?|$)/.test(url)) media.push(url);
        return url.startsWith(baseURL + '/') ? route.continue() : route.abort();
      });
      await page.emulateMedia({ colorScheme: mode });
      await page.clock.setFixedTime(1800000000000);
      await page.goto('/');
      const theme = mode === 'dark' ? 'midnight' : 'paper';
      await page.evaluate(async theme => {
        const load = (path: string) => import(path);
        const { updateAccountSettings } = await load('/src/db/account.ts');
        const { startOneOff } = await load('/src/db/oneOff.ts');
        await updateAccountSettings({ unit: 'kg', theme });
        await startOneOff({ name: 'One-off workout' });
      }, theme);
      await expect(page.locator('html')).toHaveAttribute('data-theme', theme);
      await page.getByRole('button', { name: '+ add exercise' }).click();
      const editor = page.getByRole('dialog', { name: 'add exercise' });
      await editor.getByLabel('name', { exact: true }).fill(name);
      await editor.getByRole('button', { name: 'how to ›' }).click();
      const guide = page.getByRole('dialog', { name: 'how to · ' + name });
      await expect(guide.getByText('set up', { exact: true })).toBeVisible();
      await expect(guide.getByRole('link', { name: /search for a demo/ })).toBeVisible();
      // The demo index resolves independently of the written instructions.
      if (state === 'typical') {
        await expect(guide.getByRole('button', { name: /play demo/i })).toBeVisible();
      }
      for (const size of ['default', 'large']) {
        if (size === 'large') await page.addStyleTag({ content: 'html { font-size: 165% !important }' });
        await page.evaluate(async () => { await document.fonts.ready; });
        for (const anchor of ['top', 'end']) {
          await guide.locator('.sheet-max').evaluate((el, edge) => {
            el.scrollTop = edge === 'top' ? 0 : el.scrollHeight;
          }, anchor);
          const file = ['guide', state, mode, size, anchor].join('-') + '.png';
          if (out) await page.screenshot({ path: join(out, file), animations: 'disabled' });
        }
      }
      expect(media).toEqual([]);
    });
  }
}
