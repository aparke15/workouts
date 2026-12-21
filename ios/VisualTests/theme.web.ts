import { expect, test } from '@playwright/test';
import { join } from 'node:path';

// Web references for ThemeVisualTests (#123): the same synthetic settings,
// with each state's theme choosing the appearance.
const out = process.env.THEME_WEB_DIR;
if (!out && !process.env.THEME_SMOKE) throw new Error('Set THEME_WEB_DIR to a fresh directory');
const custom = { base: '#0b1220', ink: '#e8eefc', accent: '#ffaa00' };
const states = {
  list: { theme: 'midnight', label: 'midnight' },
  light: { theme: 'paper', label: 'paper' },
  system: { theme: 'system', label: 'system' },
  editor: { theme: 'custom', label: 'custom' },
  warning: { theme: 'midnight', label: 'midnight' },
  account: { theme: 'custom', label: 'custom' },
} as const;

for (const [state, { theme, label }] of Object.entries(states)) {
  test(state, async ({ page, baseURL }) => {
    await page.route('**/*', route => route.request().url().startsWith(baseURL + '/') ? route.continue() : route.abort());
    await page.emulateMedia({ colorScheme: 'light' });
    await page.clock.setFixedTime(1800000000000);
    await page.goto('/');
    await page.evaluate(async ({ theme, custom }) => {
      const load = (path: string) => import(path);
      const { updateAccountSettings } = await load('/src/db/account.ts');
      const { go } = await load('/src/ui/router.ts');
      await updateAccountSettings(theme === 'custom' ? { theme, customTheme: custom } : { theme });
      go({ name: 'account' });
    }, { theme, custom });
    await expect(page.locator('html')).toHaveAttribute('data-theme', theme === 'system' ? 'paper' : theme);
    const settings = page.getByRole('region', { name: 'settings' });
    const entry = settings.getByRole('button', { name: `theme: ${label}. change it` });
    await expect(entry).toBeVisible();
    // Frame the setting under the sticky header before opening the picker.
    const showSettings = () => settings.evaluate(node => {
      window.scrollBy(0, node.getBoundingClientRect().top - document.querySelector('header')!.getBoundingClientRect().bottom - 12);
    });
    await showSettings();
    if (state === 'editor' || state === 'warning') {
      await settings.getByRole('button', { name: state === 'editor' ? 'edit your own theme' : 'make your own theme' }).click();
      const editor = page.getByRole('region', { name: 'your own theme' });
      if (state === 'warning') {
        await editor.getByLabel('background', { exact: true }).fill('#777777');
        await editor.getByLabel('text', { exact: true }).fill('#888888');
        await expect(editor.getByText(/text is hard to read/)).toBeVisible();
      } else {
        await expect(editor.getByText(/^readable:/)).toBeVisible();
      }
    } else if (state !== 'account') {
      await entry.click();
      await expect(page.getByRole('dialog', { name: 'theme' })).toBeVisible();
    }
    for (const size of ['default', 'large']) {
      if (size === 'large') await page.addStyleTag({ content: 'html { font-size: 165% !important }' });
      if (state === 'account') await showSettings();
      if (state === 'editor' || state === 'warning') {
        const check = settings.getByText(/readable:|hard to read/);
        await check.evaluate(node => node.scrollIntoView({ block: 'center' }));
        await expect(check).toBeInViewport();
      }
      await page.evaluate(async () => {
        await document.fonts.ready;
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      });
      if (out) await page.screenshot({ path: join(out, ['theme', state, size].join('-') + '.png'), animations: 'disabled' });
    }
  });
}
